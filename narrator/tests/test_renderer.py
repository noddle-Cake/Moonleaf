from contextlib import ExitStack
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np
from lxml import etree as ET

from moonleaf_narrator.casting import attribute, cast
from moonleaf_narrator.render import OPS, SM, Chapter, make_audio
from moonleaf_narrator.text import X, annotate
from moonleaf_narrator.voice import RATE


def document(inner):
    return ET.fromstring(f'<html xmlns="{X[1:-1]}"><head/><body>{inner}</body></html>')


class SilentVoice:
    identity = "test"

    def speak(self, text, preset):
        return np.zeros(RATE // 10, dtype=np.float32)


class RendererTest(unittest.TestCase):
    def test_long_xtts_passages_fit_the_token_window(self):
        from types import SimpleNamespace
        from moonleaf_narrator.xtts_worker import text_chunks

        model = SimpleNamespace(
            tokenizer=SimpleNamespace(encode=lambda text, lang: list(text)),
            args=SimpleNamespace(gpt_max_text_tokens=42),
        )
        passage = "a" * 300 + " words follow"
        chunks = list(text_chunks(passage, model))
        self.assertTrue(all(0 < len(chunk) < 42 for chunk in chunks))
        self.assertEqual("".join(chunks).replace(" ", ""), passage.replace(" ", ""))

    def test_attribution_reports_each_batch_including_cached_work(self):
        lines = annotate(document("<p>Hello.</p>" * 20))

        def roles(provider, model, payload, keyfile):
            return {str(span["i"]): "narration" for span in payload["spans"]}

        with (
            tempfile.TemporaryDirectory() as tmp,
            patch(
                "moonleaf_narrator.casting.request_roles", side_effect=roles
            ) as provider,
        ):
            for _ in range(2):
                batches = []
                attribute(
                    lines,
                    {},
                    Path(tmp),
                    "ollama",
                    "local",
                    None,
                    on_batch=lambda i, n: batches.append((i, n)),
                )
                self.assertEqual(batches, [(1, 2), (2, 2)])
            self.assertEqual(provider.call_count, 2)

    def test_sentence_ending_with_me(self):
        lines = annotate(document("<p>Stay with me. I need help.</p>"))
        self.assertEqual(
            [line.text for line in lines], ["Stay with me.", "I need help."]
        )

    def test_targets_retain_ids_markup_and_unicode(self):
        root = document(
            '<p id="ml-s1">One <em>small</em> step. '
            '<a id="old" href="#old">Go! Again!</a> 🌙.</p>'
            '<p>In <time>1898</time>.</p><p hidden="">hidden</p>'
        )
        original = "".join(root.itertext())
        lines = annotate(root)
        self.assertEqual(original, "".join(root.itertext()))
        self.assertEqual(root.find(".//" + X + "time").text, "1898")
        self.assertEqual(len(root.find(".//" + X + "time")), 0)
        self.assertEqual(root.xpath('//*[@id="old"]')[0].get("href"), "#old")
        self.assertEqual(lines[0].text, "One small step.")
        self.assertEqual(lines[0].italic, [(4, 9)])
        self.assertNotIn("hidden", [line.text for line in lines])
        ids = root.xpath("//@id")
        self.assertEqual(len(set(ids)), len(ids))
        for line in lines:
            text = "".join(
                "".join(root.xpath("//*[@id=$k]", k=key)[0].itertext())
                for key, _ in line.targets
            )
            self.assertEqual(line.text, text)

    def test_target_starts_before_trimmed_leading_break(self):
        root = document("<p><span><br/>A sentence.<br/></span></p>")
        (line,) = annotate(root)
        (element,) = root.xpath("//*[@id=$key]", key=line.targets[0][0])
        self.assertEqual(element[0].tag, X + "br")
        self.assertEqual("".join(element.itertext()), line.text)

    def test_mixed_speaker_offsets_and_measured_clip_clock(self):
        root = document("<p>🌙 She thought <em>go now!</em></p>")
        lines = annotate(root)
        responses = {
            "0": "narration",
            "1": {
                "kind": "thought",
                "name": "Mira",
                "gender": "female",
                "age": "adult",
            },
        }
        names = {"Narrator": ("unknown", "adult")}
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            with patch(
                "moonleaf_narrator.casting.request_roles", return_value=responses
            ) as provider:
                roles = attribute(lines, names, path, "ollama", "local", None)
                self.assertEqual(provider.call_count, 1)
            speakers = cast(names, [roles])
            chapter = Chapter("c.xhtml", None, root, lines, roles)
            seq = ET.Element(SM + "seq", {"{" + OPS + "}textref": "../c.xhtml"})
            records, _, ms, audio = make_audio(
                path, "c1", chapter, seq, speakers, SilentVoice(), path
            )
            self.assertTrue(audio.stat().st_size)
            self.assertEqual(ms, 424)
            self.assertEqual(seq.find(".//" + SM + "audio").get("clipEnd"), "0.424s")
            parts = records[0]["parts"]
            self.assertEqual(
                parts[0]["end"], len("🌙 She thought ".encode("utf-16-le")) // 2
            )
            self.assertEqual(parts[1]["kind"], "thought")
            self.assertEqual(parts[1]["speaker"], speakers["Mira"]["id"])

    def test_package_links_and_publisher_overlay(self):
        from argparse import Namespace
        from zipfile import ZipFile

        from moonleaf_narrator.render import OP, render

        package = f"""<package xmlns="{OP[1:-1]}" version="3.0">
          <metadata><meta property="dcterms:modified">2000-01-01T00:00:00Z</meta>
          <meta property="media:duration" refines="#old-smil">0:00:01</meta>
          <meta property="media:duration">0:00:01</meta></metadata>
          <manifest>
          <item id="a" href="old.xhtml" media-type="application/xhtml+xml" media-overlay="old-smil"/>
          <item id="old-smil" href="old.smil" media-type="application/smil+xml"/>
          <item id="b" href="new%20chapter.xhtml" media-type="application/xhtml+xml"/>
          </manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp)
            with ZipFile(path / "in.epub", "w") as source:
                source.writestr(
                    "META-INF/container.xml",
                    '<container><rootfile full-path="OEBPS/book.opf"/></container>',
                )
                source.writestr("OEBPS/book.opf", package)
                source.writestr("OEBPS/old.xhtml", b"original chapter")
                source.writestr("OEBPS/old.smil", b"original recording instructions")
                source.writestr(
                    "OEBPS/new chapter.xhtml", ET.tostring(document("<p>Hello.</p>"))
                )
            args = Namespace(
                attribution="ollama",
                model="local",
                key_file=None,
                voice_engine="kokoro",
            )
            with (
                ExitStack() as resources,
                ZipFile(path / "in.epub") as source,
                patch("moonleaf_narrator.render.wait_for_gpu"),
                patch(
                    "moonleaf_narrator.render.KokoroVoice", return_value=SilentVoice()
                ),
                patch(
                    "moonleaf_narrator.casting.request_roles",
                    return_value={"0": "narration"},
                ),
            ):
                result = render(args, source, path, "book-id", path, path, resources)
            with ZipFile(result) as out:
                self.assertEqual(out.infolist()[0].filename, "mimetype")
                self.assertEqual(out.read("OEBPS/old.xhtml"), b"original chapter")
                opf = ET.fromstring(out.read("OEBPS/book.opf"))
                links = opf.findall(".//" + OP + "link[@rel='record']")
                self.assertEqual(len(links), 2)
                self.assertTrue(all("refines" not in link.attrib for link in links))
                total = [
                    m.text
                    for m in opf.findall(
                        ".//" + OP + "meta[@property='media:duration']"
                    )
                    if m.get("refines") is None
                ]
                self.assertEqual(total, ["0:00:01.300"])
