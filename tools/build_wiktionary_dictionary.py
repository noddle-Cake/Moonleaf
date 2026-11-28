#!/usr/bin/env python3
"""Builds Moonleaf's downloadable English dictionary from Wiktionary.

The input is Wiktextract's English extract from kaikki.org:

    curl -LO https://kaikki.org/dictionary/English/kaikki.org-dictionary-English.jsonl.gz
    python3 tools/build_wiktionary_dictionary.py kaikki.org-dictionary-English.jsonl.gz \
        moonleaf-en-dictionary-v1.mldict

The app reads the output with lib/reader/full_dictionary_io.dart. The format
keeps the file compressed on the phone and needs only one small read per
lookup:

    "MLDICT1\\n"               8 bytes
    file length                u64, little-endian
    index length               u32, little-endian
    index                      gzip of "first key\\toffset\\tlength\\n" per block
    blocks                     each a gzip of "key\\tword\\tpos\\tgloss\\texample\\tlemma\\n"
                               lines, sorted by key

Keys are lowercase words, sorted by UTF-16 code unit (Dart's String order).
Every line for one key is in the same block. Offsets are from the end of
the index (the first block is at offset 0). Wiktionary text is CC BY-SA 4.0;
credit it with the download.
"""

from __future__ import annotations

import gzip
import json
import re
import struct
import sys
from collections import defaultdict

MAGIC = b"MLDICT1\n"
BLOCK_BYTES = 48 * 1024
# Parts of speech no one looks up while reading.
SKIP_POS = {"character", "symbol", "punct", "romanization"}
MAX_EXAMPLE = 160
# Wiktextract keeps related-word lists such as "Near-synonyms: grower" with
# the examples.
NOT_EXAMPLE = re.compile(
    r"^(near-)?(synonyms?|antonyms?|hypernyms?|hyponyms?|meronyms?|holonyms?|"
    r"troponyms?|coordinate terms?|see also)\b.*:",
    re.IGNORECASE,
)


def clean(text: str) -> str:
    return " ".join(text.replace("\t", " ").split())


def example_of(sense: dict) -> str:
    for ex in sense.get("examples") or ():
        if ex.get("type") == "quotation" or ex.get("ref"):
            continue
        text = clean(ex.get("text") or "")
        if text and len(text) <= MAX_EXAMPLE and not NOT_EXAMPLE.match(text):
            return text
    return ""


def lemma_of(sense: dict) -> str:
    for field in ("form_of", "alt_of"):
        for target in sense.get(field) or ():
            word = clean(target.get("word") or "")
            if word:
                return word
    return ""


def lines_of(entry: dict):
    word = clean(entry.get("word") or "")
    pos = clean(entry.get("pos") or "")
    if not word or pos in SKIP_POS or entry.get("lang_code") != "en":
        return
    for sense in entry.get("senses") or ():
        tags = sense.get("tags") or ()
        if "no-gloss" in tags:
            continue
        glosses = sense.get("glosses") or ()
        if not glosses:
            continue
        gloss = clean(glosses[-1])
        if not gloss:
            continue
        yield word, pos, gloss, example_of(sense), lemma_of(sense)


def utf16_key(key: str) -> bytes:
    return key.encode("utf-16-be")


def build(source: str, out: str) -> None:
    entries: dict[str, list[str]] = defaultdict(list)
    seen: set[tuple] = set()
    opener = gzip.open if source.endswith(".gz") else open
    with opener(source, "rt", encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            entry = json.loads(raw)
            for word, pos, gloss, example, lemma in lines_of(entry):
                key = word.lower()
                if (key, word, pos, gloss) in seen:
                    continue
                seen.add((key, word, pos, gloss))
                entries[key].append(
                    "\t".join((key, word, pos, gloss, example, lemma))
                )
            if n % 200000 == 0:
                print(f"read {n} entries, {len(entries)} words", file=sys.stderr)
    seen.clear()

    keys = sorted(entries, key=utf16_key)
    blocks: list[tuple[str, bytes]] = []
    chunk: list[str] = []
    size = 0
    first = None
    for key in keys:
        text = "".join(line + "\n" for line in entries[key])
        if chunk and size + len(text) > BLOCK_BYTES:
            blocks.append((first, gzip.compress("".join(chunk).encode(), 9, mtime=0)))
            chunk, size = [], 0
        if not chunk:
            first = key
        chunk.append(text)
        size += len(text)
    if chunk:
        blocks.append((first, gzip.compress("".join(chunk).encode(), 9, mtime=0)))

    rows = []
    offset = 0
    for first, data in blocks:
        rows.append(f"{first}\t{offset}\t{len(data)}\n")
        offset += len(data)
    index = gzip.compress("".join(rows).encode(), 9, mtime=0)

    total = len(MAGIC) + 12 + len(index) + sum(len(d) for _, d in blocks)
    with open(out, "wb") as f:
        f.write(MAGIC)
        f.write(struct.pack("<QI", total, len(index)))
        f.write(index)
        for _, data in blocks:
            f.write(data)
    print(
        f"{len(keys)} words, {sum(len(v) for v in entries.values())} senses, "
        f"{len(blocks)} blocks, {total / 1048576:.1f} MB -> {out}",
        file=sys.stderr,
    )


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    build(sys.argv[1], sys.argv[2])
