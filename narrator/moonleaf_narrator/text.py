"""Insert highlight targets into XHTML while retaining text and semantic markup."""

from dataclasses import dataclass, field
from functools import lru_cache
from itertools import groupby

import pysbd
import regex
from lxml import etree as ET
from pysbd.lang.english import English

X = "{http://www.w3.org/1999/xhtml}"
BLOCK = {
    "address",
    "article",
    "aside",
    "blockquote",
    "br",
    "caption",
    "dd",
    "div",
    "dl",
    "dt",
    "figcaption",
    "figure",
    "footer",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "header",
    "hgroup",
    "hr",
    "li",
    "main",
    "ol",
    "p",
    "pre",
    "section",
    "table",
    "tbody",
    "td",
    "th",
    "tr",
    "ul",
}
SKIP = {"script", "style", "nav", "rt", "rp", "audio", "video"}
LANG = "{http://www.w3.org/XML/1998/namespace}lang"


@dataclass
class Sentence:
    text: str
    italic: list
    targets: list = field(default_factory=list)  # (id, end code point)


@dataclass
class Slot:
    node: ET._Element
    attr: str
    value: str
    italic: bool


class FictionEnglish(English):
    class Abbreviation(English.Abbreviation):
        # In prose "me. I ..." ends a sentence. The stock list also handles
        # addresses and treats "me" as an abbreviation for Maine.
        ABBREVIATIONS = tuple(
            word for word in English.Abbreviation.ABBREVIATIONS if word != "me"
        )


@lru_cache
def segmenter(lang):
    result = pysbd.Segmenter(language=lang, clean=False, char_span=True)
    if lang == "en":
        result.language_module = FictionEnglish
    return result


def annotate(root):
    body = root.find(X + "body")
    original = "".join(body.itertext())
    ids = set(root.xpath("//@id"))
    count = 0
    created = []
    sentences = []
    slots = []

    def next_id():
        nonlocal count
        while True:
            count += 1
            name = f"ml-s{count}"
            if name not in ids:
                ids.add(name)
                return name

    def flush(lang):
        text = "".join(s.value for s in slots)
        if not text.strip():
            slots.clear()
            return
        intervals = []
        boundaries = {m.end() for m in regex.finditer(r"\X", text)} | {0}
        for span in segmenter(lang).segment(text):
            start, end = span.start, span.end
            while start < end and text[start].isspace():
                start += 1
            while end > start and text[end - 1].isspace():
                end -= 1
            if start == end:
                continue
            if start not in boundaries or end not in boundaries:
                raise ValueError("Sentence boundary divides a grapheme")
            line = Sentence(text[start:end], [])
            intervals.append((start, end, line))
            sentences.append(line)
        offset = 0
        fragments = []
        for slot in slots:
            limit = offset + len(slot.value)
            node = slot.node
            attr = slot.attr
            parent = node if attr == "text" else node.getparent()
            index = 0 if attr == "text" else parent.index(node) + 1
            pos = offset
            for start, end, line in intervals:
                lo, hi = max(offset, start), min(limit, end)
                if hi <= lo:
                    continue
                setattr(node, attr, slot.value[pos - offset : lo - offset])
                el = ET.Element(X + "span")
                el.text = slot.value[lo - offset : hi - offset]
                parent.insert(index, el)
                index += 1
                fragments.append((line, el, hi - start))
                if slot.italic:
                    line.italic.append((lo - start, hi - start))
                node, attr, pos = el, "tail", hi
            setattr(node, attr, slot.value[pos - offset :])
            offset = limit
        # Lift complete inline elements, then wrap adjacent siblings as one target.
        for _, group in groupby(fragments, key=lambda f: id(f[0])):
            items = []
            ends = {}
            for line, el, end in group:
                owner = el
                parent = owner.getparent()
                while (
                    parent.tag.startswith(X)
                    and parent.tag[len(X) :] not in BLOCK
                    and len(parent) == 1
                    and not parent.text
                    and not owner.tail
                    and parent.tag != X + "body"
                ):
                    owner, parent = parent, parent.getparent()
                if (
                    items
                    and items[-1][-1].getnext() is owner
                    and not items[-1][-1].tail
                ):
                    items[-1].append(owner)
                else:
                    items.append([owner])
                ends[owner] = end
            for nodes in items:
                end = ends[nodes[-1]]
                first = nodes[0]
                if len(nodes) == 1 and first.tag == X + "span" and not first.attrib:
                    target = first
                else:
                    target = ET.Element(X + "span")
                    parent = first.getparent()
                    parent.insert(parent.index(first), target)
                    target.tail, nodes[-1].tail = nodes[-1].tail, None
                    target.extend(nodes)
                target.set("id", next_id())
                created.append(target)
                line.targets.append((target.get("id"), end))
        # Discard temporary text wrappers after building each final range.
        # Elements such as <time> with no datetime only permit text children.
        for _, el, _ in fragments:
            if "id" in el.attrib:
                continue
            parent = el.getparent()
            previous = el.getprevious()
            text = (el.text or "") + (el.tail or "")
            if previous is None:
                parent.text = (parent.text or "") + text
            else:
                previous.tail = (previous.tail or "") + text
            parent.remove(el)
        slots.clear()

    def visit(el, italic, lang):
        italic = (
            italic
            or el.tag in (X + "em", X + "i")
            or "font-style:italic" in el.get("style", "").replace(" ", "")
        )
        if el.text:
            slots.append(Slot(el, "text", el.text, italic))
        for child in list(el):
            tag = (
                child.tag[len(X) :]
                if isinstance(child.tag, str) and child.tag.startswith(X)
                else None
            )
            skip = (
                not tag
                or tag in SKIP
                or "hidden" in child.attrib
                or "display:none" in child.get("style", "").replace(" ", "")
            )
            child_lang = child.get(LANG, child.get("lang", lang)).split("-")[0]
            boundary = tag in BLOCK or skip or child_lang != lang
            if boundary:
                flush(lang)
            if not skip:
                visit(child, italic, child_lang)
            if boundary:
                flush(child_lang)
            if child.tail:
                slots.append(Slot(child, "tail", child.tail, italic))

    lang = root.get(LANG, root.get("lang", "en")).split("-")[0]
    visit(body, False, lang)
    flush(lang)
    # A sentence can fill a publisher span padded with line breaks. Target the
    # whole span so its anchor precedes the leading break trimmed by Moonleaf.
    for target in created:
        parent = target.getparent()
        if (
            parent.tag == X + "span"
            and "id" not in parent.attrib
            and not parent.text
            and parent[0].tag == X + "br"
            and all((n is target or n.tag == X + "br") and not n.tail for n in parent)
        ):
            parent.set("id", target.attrib.pop("id"))
    if "".join(body.itertext()) != original:
        raise ValueError("Annotation changed chapter text")
    return sentences
