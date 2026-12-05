"""Render an EPUB without changing its library or chapter identities."""

import argparse
import fcntl
import hashlib
import json
import posixpath as pp
import re
import subprocess
import uuid
import wave
from contextlib import ExitStack
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path
from tempfile import TemporaryDirectory
from time import monotonic
from urllib.parse import quote, unquote, urlsplit
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

from lxml import etree as ET

from .casting import attribute, cast
from .text import X, annotate
from .voice import RATE, KokoroVoice, XttsVoice, cached_clip, wait_for_gpu

OP = "{http://www.idpf.org/2007/opf}"
SM = "{http://www.w3.org/ns/SMIL}"
OPS = "http://www.idpf.org/2007/ops"
DATA = Path.home() / ".local/share/narrator"


def xml(data):
    return ET.fromstring(
        data, parser=ET.XMLParser(resolve_entities=False, no_network=True)
    )


def dump(root):
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


def resolve(base, href):
    url = urlsplit(href)
    path = pp.normpath(pp.join(pp.dirname(base), unquote(url.path)))
    if url.scheme or url.netloc or path.startswith(("/", "../")) or path == "..":
        raise ValueError(f"Expected a publication resource: {href}")
    return path


def relative(base, target):
    return quote(pp.relpath(target, pp.dirname(base) or "."))


def unique(initial, used):
    name = initial
    n = 1
    while name in used:
        n += 1
        name = f"{initial}-{n}"
    used.add(name)
    return name


def milliseconds(clock):
    units = {"ms": 1, "s": 1000, "min": 60000, "h": 3600000}
    for suffix, scale in units.items():
        if clock.endswith(suffix):
            return round(float(clock[: -len(suffix)]) * scale)
    value = 0
    for field in clock.split(":"):
        value = value * 60 + float(field)
    return round(value * 1000)


def duration(ms):
    seconds, milli = divmod(ms, 1000)
    minutes, sec = divmod(seconds, 60)
    hour, minute = divmod(minutes, 60)
    return f"{hour}:{minute:02}:{sec:02}.{milli:03}"


@dataclass
class Chapter:
    path: str
    item: object
    root: object
    lines: list
    attribution: list


def make_audio(work, key, chapter, smil, speakers, voice, cache):
    samples = 0
    records = []
    recipe = {}
    wav = work / "chapter.wav"
    with wave.open(str(wav), "wb") as stream:
        stream.setparams((1, 2, RATE, 0, "NONE", ""))
        for line, parts in zip(chapter.lines, chapter.attribution, strict=True):
            targets = []
            offsets = []
            clips = []
            for start, end, kind, name in parts:
                speaker = speakers[name]
                offsets.append(
                    {
                        "start": len(line.text[:start].encode("utf-16-le")) // 2,
                        "end": len(line.text[:end].encode("utf-16-le")) // 2,
                        "kind": kind,
                        "speaker": speaker["id"],
                    }
                )
            target_start = 0
            for target, end in line.targets:
                begin_ms = round(samples * 1000 / RATE)
                for start, stop, kind, name in parts:
                    lo, hi = max(start, target_start), min(stop, end)
                    if lo >= hi:
                        continue
                    voice_id = speakers[name]["voice"]["preset"]
                    clip, pcm = cached_clip(
                        cache, voice, line.text[lo:hi], voice_id, kind
                    )
                    stream.writeframes(pcm.astype("<i2", copy=False).tobytes())
                    samples += len(pcm)
                    clips.append(clip)
                if end == len(line.text):
                    pause = RATE // 5
                    stream.writeframes(bytes(pause * 2))
                    samples += pause
                target_start = end
                end_ms = round(samples * 1000 / RATE)
                if end_ms <= begin_ms:
                    raise ValueError("Empty SMIL clip")
                par = ET.SubElement(smil, SM + "par")
                ET.SubElement(
                    par,
                    SM + "text",
                    src=smil.get("{" + OPS + "}textref") + "#" + target,
                )
                ET.SubElement(
                    par,
                    SM + "audio",
                    src=key + ".m4a",
                    clipBegin=f"{begin_ms / 1000:.3f}s",
                    clipEnd=f"{end_ms / 1000:.3f}s",
                )
                targets.append(target)
            records.append({"id": targets[0], "targets": targets, "parts": offsets})
            recipe[targets[0]] = clips
    audio = work / (key + ".m4a")
    subprocess.run(
        [
            "ffmpeg",
            "-y",
            "-nostdin",
            "-loglevel",
            "error",
            "-i",
            str(wav),
            "-c:a",
            "aac",
            "-b:a",
            "64k",
            "-movflags",
            "+faststart",
            str(audio),
        ],
        check=True,
    )
    return records, recipe, round(samples * 1000 / RATE), audio


def render(args, source, work, book, cache, recipes, resources):
    opf = (
        xml(source.read("META-INF/container.xml"))
        .find(".//{*}rootfile")
        .get("full-path")
    )
    package = xml(source.read(opf))
    if package.get("version") != "3.0":
        raise ValueError("Input requires EPUB 3 conversion")
    meta = package.find(OP + "metadata")
    manifest = package.find(OP + "manifest")
    items = {item.get("id"): item for item in manifest}
    entries = set(source.namelist())
    if len(entries) != len(source.infolist()):
        raise ValueError("Duplicate ZIP paths")
    folder = unique(
        pp.join(pp.dirname(opf), "moonleaf-audio"),
        {p[: m.start()] for p in entries for m in re.finditer("/", p)} | entries,
    )
    ids = set(package.xpath("//@id"))
    chapters = []
    names = {"Narrator": ("unknown", "adult")}

    def item(path, media, stem):
        node = ET.SubElement(
            manifest, OP + "item", id=unique(stem, ids), href=relative(opf, path)
        )
        node.set("media-type", media)
        return node.get("id")

    def record(path):
        node = ET.SubElement(meta, OP + "link", rel="record", href=relative(opf, path))
        node.set("media-type", "application/json")

    seen = set()
    for ref in package.find(OP + "spine").findall(OP + "itemref"):
        node = items[ref.get("idref")]
        if (
            node.get("media-type") != "application/xhtml+xml"
            or node.get("media-overlay")
            or "nav" in node.get("properties", "").split()
        ):
            continue
        path = resolve(opf, node.get("href"))
        if path in seen:
            continue
        seen.add(path)
        root = xml(source.read(path))
        lines = annotate(root)
        if lines:
            chapters.append(Chapter(path, node, root, lines, []))
    if not chapters:
        raise ValueError("No new narratable chapters")
    for index, chapter in enumerate(chapters, 1):
        wait_for_gpu()

        def report(section, total):
            print(
                f"Assigning speakers · chapter {index} of {len(chapters)}"
                f" · section {section} of {total}",
                flush=True,
            )

        chapter.attribution = attribute(
            chapter.lines,
            names,
            cache,
            args.attribution,
            args.model,
            args.key_file,
            on_batch=report,
        )
    speakers = cast(names, [c.attribution for c in chapters], args.voice_engine)
    cast_record = {
        "format": "moonleaf.cast",
        "version": 1,
        "book": book,
        "revision": 1,
        "speakers": list(speakers.values()),
        "chapters": [],
    }
    totals = [
        milliseconds(node.text.strip())
        for node in meta.findall(OP + "meta")
        if node.get("property") == "media:duration" and node.get("refines")
    ]
    active = meta.find(OP + "meta[@property='media:active-class']")
    if active is None:
        active = ET.SubElement(meta, OP + "meta", property="media:active-class")
        used = {
            name
            for c in chapters
            for attr in c.root.xpath("//@class")
            for name in attr.split()
        }
        active.text = unique("moonleaf-speaking", used)
    css = folder + "/active.css"
    escaped = "".join(
        ch if ch.isascii() and ch.isalpha() else f"\\{ord(ch):x} "
        for ch in active.text.strip()
    )
    item(css, "text/css", "mo-css")
    changes = {
        css: f".{escaped} {{ color: #151515; background-color: #ffe181; }}".encode()
    }
    record(folder + "/cast.json")
    wait_for_gpu()
    print("Loading voices", flush=True)
    if args.voice_engine == "xtts-v2":
        voice = XttsVoice(DATA, work)
        resources.callback(voice.close)
    else:
        voice = KokoroVoice(DATA / "models")
    (recipes / "render.json").write_text(
        json.dumps(
            {
                "voice": voice.identity,
                "attribution": args.attribution,
                "model": args.model,
                "sampleRate": RATE,
                "thought": {"gain": 0.68, "echoGain": 0.065, "delaySamples": 576},
            }
        )
    )
    for index, chapter in enumerate(chapters, 1):
        wait_for_gpu()
        key = f"c{index}"
        print(f"Recording {index}/{len(chapters)} {chapter.path}", flush=True)
        base = folder + "/" + key
        smil = ET.Element(
            SM + "smil", nsmap={None: SM[1:-1], "epub": OPS}, version="3.0"
        )
        seq = ET.SubElement(ET.SubElement(smil, SM + "body"), SM + "seq")
        seq.set("{" + OPS + "}textref", relative(base + ".smil", chapter.path))
        lines, recipe, ms, audio = make_audio(
            work, key, chapter, seq, speakers, voice, cache
        )
        (recipes / (key + ".json")).write_text(json.dumps(recipe))
        overlay = item(base + ".smil", "application/smil+xml", "mo-" + key)
        chapter.item.set("media-overlay", overlay)
        item(base + ".m4a", "audio/mp4", "aac-" + key)
        ET.SubElement(
            meta, OP + "meta", property="media:duration", refines="#" + overlay
        ).text = duration(ms)
        totals.append(ms)
        ET.SubElement(
            chapter.root.find(X + "head"),
            X + "link",
            rel="stylesheet",
            href=relative(chapter.path, css),
        )
        changes[chapter.path] = dump(chapter.root)
        changes[base + ".smil"] = dump(smil)
        changes[base + ".m4a"] = audio
        changes[base + ".json"] = json.dumps(
            {
                "format": "moonleaf.lines",
                "version": 1,
                "chapter": key,
                "sentences": lines,
            }
        ).encode()
        record(base + ".json")
        cast_record["chapters"].append(
            {
                "key": key,
                "href": relative(opf, chapter.path),
                "record": relative(opf, base + ".json"),
            }
        )
    for old in meta.findall(OP + "meta[@property='media:duration']"):
        if not old.get("refines"):
            meta.remove(old)
    ET.SubElement(meta, OP + "meta", property="media:duration").text = duration(
        sum(totals)
    )
    meta.find(OP + "meta[@property='dcterms:modified']").text = datetime.now(
        UTC
    ).strftime("%Y-%m-%dT%H:%M:%SZ")
    changes[opf] = dump(package)
    changes[folder + "/cast.json"] = json.dumps(
        cast_record, ensure_ascii=False
    ).encode()
    dest = work / "completed.epub"
    with ZipFile(dest, "w", compression=ZIP_DEFLATED) as output:
        output.writestr("mimetype", b"application/epub+zip", compress_type=ZIP_STORED)
        for entry in source.infolist():
            if entry.filename not in changes and entry.filename != "mimetype":
                output.writestr(entry, source.read(entry))
        for path, value in changes.items():
            if isinstance(value, Path):
                output.write(value, path, compress_type=ZIP_STORED)
            else:
                output.writestr(path, value)
    return dest


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(required=True)
    cmd = sub.add_parser("render")
    cmd.add_argument("input", type=Path)
    cmd.add_argument("output", type=Path)
    cmd.add_argument("--attribution", choices=["ollama", "haiku"], default="ollama")
    cmd.add_argument("--voice-engine", choices=["kokoro", "xtts-v2"], default="kokoro")
    cmd.add_argument("--model")
    cmd.add_argument("--key-file", default="~/.config/narrator/anthropic.key")
    cmd.add_argument(
        "--epubcheck",
        type=Path,
        default=DATA / "tools/epubcheck-5.3.0/epubcheck.jar",
        help="EPUBCheck JAR for final validation",
    )
    args = parser.parse_args()
    if not args.epubcheck.is_file():
        parser.error(f"Install EPUBCheck or pass --epubcheck PATH: {args.epubcheck}")
    if args.input.resolve() == args.output.resolve():
        parser.error("Choose a separate output for the listening copy")
    args.model = args.model or (
        "llama3:latest" if args.attribution == "ollama" else "claude-haiku-4-5"
    )
    DATA.mkdir(parents=True, exist_ok=True)
    start = monotonic()
    with (DATA / "render.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        with args.input.open("rb") as f:
            digest = hashlib.file_digest(f, "sha256").hexdigest()
        cache = DATA / "books" / digest
        cache.mkdir(parents=True, exist_ok=True)
        book = str(uuid.uuid4())
        with (
            ExitStack() as resources,
            ZipFile(args.input) as source,
            TemporaryDirectory(dir=args.output.parent) as tmp,
            TemporaryDirectory(dir=cache) as staging,
        ):
            recipes = Path(staging) / book
            recipes.mkdir()
            result = render(args, source, Path(tmp), book, cache, recipes, resources)
            subprocess.run(
                ["java", "-jar", str(args.epubcheck), str(result)], check=True
            )
            recipes.rename(cache / book)
            result.replace(args.output)
            if args.voice_engine == "xtts-v2":
                (DATA / "models/xtts-v2/verified").touch()
    print(
        f"Rendered {args.output} in {monotonic() - start:.1f}s, {args.output.stat().st_size} bytes",
        flush=True,
    )
