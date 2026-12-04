# Moonleaf audiobook format v1 (proposed)

An audiobook is an EPUB 3 publication containing the original reading order, sentence targets in the chapter XHTML, and a timed recording for each narrated chapter. A reader such as Thorium can play it using the package document and SMIL alone. Moonleaf also stores cast and attribution records so a reader can correct a performance later. The first decision that needs approval is the on-disk format described here.

## Package layout

Resolve the package document from `META-INF/container.xml`. Keep its location, publication identifier, original chapter paths, spine item IDs, navigation targets, styles, images and other resources. In particular, keep the URL-derived chapter filenames from Moonleaf's Dart writer and the numbered filenames from its Python writer. A chapter is one spine XHTML document. Cover images, navigation and chapters without spoken text can stay without overlays. Keep existing publisher overlays intact. An input requiring EPUB 3 conversion must also meet the text and navigation checks below before replacement.

For a package at `EPUB/content.opf`, a narrated chapter can have these entries. Allocate the first free directory from `moonleaf-audio`, `moonleaf-audio-2`, … beside the OPF and keep it for the life of the book. Allocate each chapter key once from a book-local increasing counter (`c1`, `c2`, …). Inserting a chapter between two others never renumbers either one.

| ZIP entry in the example | Contents |
| --- | --- |
| EPUB/chapter-00001.xhtml | Original chapter with inline sentence targets and a link to the highlight stylesheet |
| EPUB/moonleaf-audio/c1.smil | Ordered text and audio pairs |
| EPUB/moonleaf-audio/c1.m4a | One AAC-LC mono track in an MP4 container |
| EPUB/moonleaf-audio/active.css | Style for the currently playing target |
| EPUB/moonleaf-audio/cast.json | Book identity, revision, speaker assignments and chapter index |
| EPUB/moonleaf-audio/c1.json | Attribution and sentence boundaries for this chapter |

All EPUB resource URLs are relative to the document containing the reference and URI-escaped as needed. The following OPF excerpts show a book with one recorded sentence. Use fresh XML IDs for added items when an example ID is already in use.

```xml
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
  <!-- existing publication metadata -->
  <meta property="media:duration">0:00:02.480</meta>
  <meta property="media:duration" refines="#mo-c1">0:00:02.480</meta>
  <meta property="media:active-class">moonleaf-speaking</meta>
  <link rel="record" href="moonleaf-audio/cast.json" media-type="application/json"/>
  <link rel="record" refines="#ch1" href="moonleaf-audio/c1.json" media-type="application/json"/>
</metadata>
<manifest>
  <item id="ch1" href="chapter-00001.xhtml" media-type="application/xhtml+xml" media-overlay="mo-c1"/>
  <item id="mo-c1" href="moonleaf-audio/c1.smil" media-type="application/smil+xml"/>
  <item id="aac-c1" href="moonleaf-audio/c1.m4a" media-type="audio/mp4"/>
  <item id="mo-css" href="moonleaf-audio/active.css" media-type="text/css"/>
  <!-- remaining publication resources -->
</manifest>
```

Only the XHTML enters the spine. The JSON files are OPF-linked metadata records. Discover the cast record by its format discriminator below. Link the CSS from the narrated XHTML head. Reuse any existing package active class, otherwise choose an unused class name. Use a foreground and background color pair that remains legible on light and dark pages. Preserve one package-wide duration (sum of all overlay durations including publisher overlays) and one refined duration per SMIL item. Update the package's UTC `dcterms:modified` on each committed change. [EPUB 3.3 media overlays](https://www.w3.org/TR/epub-33/#sec-media-overlays) and [linked metadata](https://www.w3.org/TR/epub-33/#sec-link-elem).

## Sentence targets and the playback clock

Segment visible text in reading order within each block, including headings and the last sentence without terminal punctuation. Determine sentence breaks across inline markup using the language of the text. Keep closing punctuation with its sentence. Only split between grapheme clusters. Whitespace between sentences can remain outside the targets. Give each sentence a chapter-local identifier in order (`ml-s1`, `ml-s2`, …), skipping existing IDs. Record the actual IDs and reuse them for every correction. The durable line address is the tuple of book UUID, chapter key and sentence ID. Two occurrences of the same words have different addresses.

For example, the annotated body can contain `<p><span id="ml-s1">I <em>remember</em>.</span></p>`. Wrap complete inline descendants together. When a sentence starts or ends inside emphasis, split the formatting wrapper at the boundary, preserving formatting and keeping any existing ID on the fragment at its original start. Preserve the text nodes' combined Unicode content exactly, including spacing, nonbreaking spaces and punctuation. Never insert pretty-print whitespace in mixed content. For a link or another semantic element that cannot safely be split, keep it intact. If a single wrapper would break the markup, use consecutive fragment spans inside the existing elements. Record their IDs in sentence order and emit timed subclips for those fragments. Moonleaf groups the fragments into one sentence selection and correction.

```xml
<smil xmlns="http://www.w3.org/ns/SMIL"
      xmlns:epub="http://www.idpf.org/2007/ops" version="3.0">
  <body>
    <seq epub:textref="../chapter-00001.xhtml">
      <par id="p1">
        <text src="../chapter-00001.xhtml#ml-s1"/>
        <audio src="c1.m4a" clipBegin="0.000s" clipEnd="2.480s"/>
      </par>
    </seq>
  </body>
</smil>
```

Use half-open intervals on the decoded presentation timeline, starting at zero. Measure actual rendered sample counts including pauses and effect tails. Concatenate the chapter's clips, then encode once, accounting for AAC priming and end padding. Round each cumulative boundary once to the nearest millisecond and reuse it as the next start. Every playable clip has positive duration. The last end equals the chapter duration. Multiple speakers in a sentence share its highlight while their voices play in order. A page break inside a sentence can use elapsed clip time to estimate a text position. Exact word timing is outside v1.

## Cast and line records

Use UTF-8 JSON. Both record types carry integer version 1. Unknown optional fields can be preserved on rewrite. A newer major format requires a compatible writer. Example records for the package above:

```json
{
  "format": "moonleaf.cast", "version": 1,
  "book": "12f73112-2a4e-44fe-af96-f7731f0c96a7", "revision": 1,
  "speakers": [
    {"id":"narrator","name":"Narrator","voice":{"engine":"kokoro","preset":"af_heart"}},
    {"id":"sp1","name":"Alice","voice":{"engine":"kokoro","preset":"bf_emma"}}
  ],
  "chapters": [
    {"key":"c1","href":"chapter-00001.xhtml","record":"moonleaf-audio/c1.json"}
  ]
}
```

```json
{
  "format": "moonleaf.lines", "version": 1, "chapter": "c1",
  "sentences": [
    {"id":"ml-s1","targets":["ml-s1"],"parts":[
      {"start":0,"end":11,"kind":"thought","speaker":"sp1"}
    ]}
  ]
}
```

Cast index URLs resolve against the OPF. Mint the book UUID on first render and retain it alongside Moonleaf's existing library identity. Speaker IDs stay stable across name changes and aliases. Allocate narrator and main-character voices automatically and retain those assignments as the book grows. Minor characters have distinct speaker IDs even when sharing a voice from the same age and gender pool.

A sentence's first target supplies its ID. Additional target IDs follow the same collision check. Part offsets are half-open UTF-16 code-unit ranges into the concatenated XHTML target text in document order, before whitespace normalization. For “I remember.” the end is 11. Ranges cover that string in order without gaps or overlap. Each part has kind `narration`, `speech` or `thought`, a speaker ID and an optional `voice` override with the same shape as a cast voice. Keep italics as evidence during attribution. Render thoughts in the assigned speaker's voice with lower gain and a subtle close reverb. Keep model/build identifiers, effect settings and lossless part audio in the render cache under `~/.local/share/narrator/`, keyed by book and render inputs. The EPUB contains everything needed for playback offline.

## Corrections, serials and restoration

1. **Correct a performance.** Submit book UUID, base revision, sentence ID with chapter key, and the selected part and change. A speaker correction changes that part's speaker. A line voice override changes only the selected performance. Changing a cast voice affects every part inheriting it. Reuse unchanged lossless parts and synthesize only the affected parts. Reassemble each touched chapter's M4A, rebuild its SMIL boundaries and duration, and update attribution, cast revision and OPF. The patch may replace a whole chapter recording even for a one-line correction. If required unchanged clips have been evicted, report the missing cache before accepting a selective job.
2. **Add chapters.** Match existing chapters by their source XHTML paths. The phone retains the current plain EPUB and stages its normal updated plain edition. Submit only the new chapter resources, new dependencies, insertion positions and changed package/navigation data with the base revision. The server keeps its existing cast and chapter index, allocates keys for additions and returns annotated XHTML, SMIL, AAC and line records for those chapters, plus changed cast, OPF, navigation/NCX and new dependencies as needed. Preserve old chapter targets, bytes and voices. An existing path with changed source bytes is a source edit and requires reconciliation before applying an append. This also handles a discovered chapter inserted earlier in reading order.
3. **Apply a delta.** Transfer a ZIP containing `patch.json` and changed EPUB entries under `files/`. The descriptor has `version` (1), `book`, integer `baseRevision`, `revision` (base + 1) and `entries`, an array of objects with `path` (ZIP-root-relative), `before` (null for an addition) and `after` (SHA-256 of uncompressed bytes, lowercase hex for both hashes). The payload for each row is at `files/<path>`. v1 needs additions and replacements only. Validate identity, revision, old and new hashes, unique safe paths and referenced files before committing. Serialize changes per book. A retried matching result is already applied. Reject a stale base and request current deltas. No serial retry requires downloading the entire EPUB.
4. **Commit and restore.** Assemble a temporary EPUB locally, with the uncompressed `mimetype` entry first. Publish a new library generation only after the ZIP, OPF and references validate. Commit the active and matching plain file pointers together, retaining the prior generation through a crash or cancellation. On first render retain the exact imported/downloaded file. With each serial update advance the plain copy too. **Remove audio** selects that current plain edition under the same library record, including chapters downloaded since the first render.

## Acceptance for the renderer and app

- Run EPUBCheck on the completed War of the Worlds and Moonleaf web-novel outputs and again on a patched EPUB. In Thorium verify sentence highlighting, seek, chapter transition and offline playback with only the exported EPUB available.
- Compare plain and annotated chapters with Moonleaf's actual document parser. Require the same chapter paths and order, block text, UTF-16 offsets and original fragment destinations. Check sentence anchors at block starts and across emphasis, links, nonbreaking spaces and supplementary characters. A failed comparison leaves the original edition active.
- Exercise a mixed narration/dialogue sentence, a thought, a repeated sentence, a line correction that changes duration and an earlier chapter insertion. Check unchanged recordings by hash, saved positions and highlights in an existing chapter, duplicate patch delivery, interrupted installation and restoration of the latest plain edition.
