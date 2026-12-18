import 'dart:async';
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:novel_to_epub/data/epub_writer.dart';
import 'package:novel_to_epub/data/site_extractors.dart';
import 'package:novel_to_epub/reader/dictionary.dart';
import 'package:novel_to_epub/reader/epub_document.dart';
import 'package:novel_to_epub/reader/reader_screen.dart';
import 'package:novel_to_epub/reader/reader_device.dart';
import 'package:novel_to_epub/reader/reader_settings.dart';
import 'package:novel_to_epub/reader/reader_snapshot.dart';
import 'package:novel_to_epub/reader/typesetter.dart';
import 'package:novel_to_epub/theme.dart';
import 'package:novel_to_epub/speech/speech.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'read_aloud_test.dart' show FakeVoice;

/// Original filler prose for tests and previews (no real books).
String paragraphs(int chapter, int count) => [
  for (var i = 0; i < count; i++)
    '<p>Lantern ${i + 1} of chapter $chapter flickered over the quiet harbor '
        'while the tide counted its slow breaths against the stones. '
        '<em>Somewhere</em> a bell answered, and the keeper wrote the hour '
        'into a book that nobody else would read.</p>',
].join();

Uint8List sampleBook({int chapters = 3, int paras = 30}) => buildEpub(
  EpubBook('The Lantern Keeper', 'A. Writer', [
    for (var c = 1; c <= chapters; c++)
      NovelChapter(
        'Chapter $c',
        paragraphs(c, paras) +
            (c == 1
                ? '<p>See the note<a href="#n1">1</a>.</p><hr/>'
                      '<blockquote><p>A quoted line.</p></blockquote>'
                      '<ul><li><p>First item</p></li><li>Second item</li></ul>'
                      '<p id="n1">Note one: tides are patient.</p>'
                : ''),
        Uri.parse('https://example.com/ch$c'),
        null,
      ),
  ], null),
);

Typesetter typesetter(EpubDocument doc, {double font = 18}) => Typesetter(
  doc,
  ReaderSettings({'fontSize': font}),
  readerPalettes['paper']!,
  const Size(340, 600),
);

void main() {
  test('parses metadata, chapters, contents and anchors', () {
    final doc = EpubDocument.parse(sampleBook());
    expect(doc.title, 'The Lantern Keeper');
    expect(doc.author, 'A. Writer');
    // Title page plus three chapters.
    expect(doc.chapters, hasLength(4));
    expect(doc.toc.map((t) => t.title), [
      'Chapter 1',
      'Chapter 2',
      'Chapter 3',
    ]);
    final ch1 = doc.chapters[doc.toc.first.chapter];
    expect(ch1.title, 'Chapter 1');
    final first = ch1.blocks.first as TextBlock;
    expect(first.kind, BlockKind.heading);
    expect(ch1.blocks.whereType<RuleBlock>(), hasLength(1));
    final quote = ch1.blocks.whereType<TextBlock>().firstWhere(
      (b) => b.kind == BlockKind.quote,
    );
    expect(quote.text, 'A quoted line.');
    final items = ch1.blocks
        .whereType<TextBlock>()
        .where((b) => b.kind == BlockKind.listItem)
        .map((b) => b.text)
        .toList();
    expect(items, ['• First item', '• Second item']);
    // Plain-text offsets line up with block positions.
    for (final b in ch1.blocks) {
      expect(
        ch1.plainText.substring(b.charStart, b.charStart + b.length),
        b.text,
      );
    }
    final italic = (ch1.blocks[1] as TextBlock).runs.where((r) => r.italic);
    expect(italic.single.text, 'Somewhere');
    final (c, o) = doc.locate(.5);
    expect(doc.progressOf(c, o), closeTo(.5, .01));
  });

  Uint8List frontMatterBook({bool landmarks = true}) {
    final archive = Archive();
    void add(String name, String text) {
      final data = utf8.encode(text);
      archive.addFile(ArchiveFile(name, data.length, data));
    }

    String page(String text) =>
        '<?xml version="1.0"?><html><head><title>Classic</title></head>'
        '<body>$text</body></html>';
    add(
      'META-INF/container.xml',
      '<container><rootfiles><rootfile full-path="OEBPS/book.opf"/></rootfiles></container>',
    );
    add(
      'OEBPS/book.opf',
      '<package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata>'
          '<dc:title>Classic</dc:title></metadata><manifest>'
          '<item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>'
          '<item id="t" href="title.xhtml" media-type="application/xhtml+xml"/>'
          '<item id="i" href="imprint.xhtml" media-type="application/xhtml+xml"/>'
          '<item id="c" href="chapter-1.xhtml" media-type="application/xhtml+xml"/>'
          '</manifest><spine><itemref idref="t"/><itemref idref="i"/>'
          '<itemref idref="c"/></spine></package>',
    );
    add(
      'OEBPS/nav.xhtml',
      page(
        '<nav epub:type="toc"><ol><li><a href="title.xhtml">Titlepage</a></li>'
        '<li><a href="imprint.xhtml">Imprint</a></li>'
        '<li><a href="chapter-1.xhtml">I</a></li></ol></nav>'
        '${landmarks ? '<nav epub:type="landmarks"><ol>'
                  '<li><a href="title.xhtml" epub:type="frontmatter">Front</a></li>'
                  '<li><a href="chapter-1.xhtml" epub:type="bodymatter">Classic</a></li>'
                  '</ol></nav>' : ''}',
      ),
    );
    add('OEBPS/title.xhtml', page('<h1>Classic</h1>'));
    add('OEBPS/imprint.xhtml', page('<p>An imprint.</p>'));
    add(
      'OEBPS/chapter-1.xhtml',
      page(
        '<hgroup><h3>I</h3><p>The Eve of the War</p></hgroup>'
        '<p>No one would have believed.</p>',
      ),
    );
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  test('a heading group\'s subtitle is part of the heading', () {
    final doc = EpubDocument.parse(frontMatterBook());
    final blocks = doc.chapters.last.blocks.whereType<TextBlock>().toList();
    final subtitle = blocks.firstWhere((b) => b.text == 'The Eve of the War');
    expect(subtitle.kind, BlockKind.heading);
    expect(subtitle.level, 4);
    final body = blocks.firstWhere((b) => b.text.startsWith('No one'));
    expect(body.kind, BlockKind.paragraph);
    expect(doc.chapters.last.title, isNot('The Eve of the War'));
  });

  test('finds where the text begins after the front matter', () {
    expect(EpubDocument.parse(frontMatterBook()).bodyStart, 2);
    expect(EpubDocument.parse(frontMatterBook(landmarks: false)).bodyStart, 0);
  });

  test('reads EPUB 2 packages with an NCX table of contents', () {
    final archive = Archive();
    void add(String name, String text) {
      final data = utf8.encode(text);
      archive.addFile(ArchiveFile(name, data.length, data));
    }

    add(
      'META-INF/container.xml',
      '<container><rootfiles><rootfile full-path="OEBPS/book.opf"/></rootfiles></container>',
    );
    add(
      'OEBPS/book.opf',
      '<package xmlns:dc="http://purl.org/dc/elements/1.1/"><metadata>'
          '<dc:title>Old Format</dc:title><dc:creator>Someone</dc:creator>'
          '</metadata><manifest>'
          '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>'
          '<item id="a" href="text/a.html" media-type="application/xhtml+xml"/>'
          '</manifest><spine toc="ncx"><itemref idref="a"/></spine></package>',
    );
    add(
      'OEBPS/toc.ncx',
      '<ncx><navMap><navPoint><navLabel><text>Start</text></navLabel>'
          '<content src="text/a.html"/><navPoint><navLabel><text>Middle</text>'
          '</navLabel><content src="text/a.html#mid"/></navPoint></navPoint>'
          '</navMap></ncx>',
    );
    add(
      'OEBPS/text/a.html',
      '<?xml version="1.0"?><html><head><title/></head><body><a id="top"/><p>Begin<a href="#n1">1</a>.</p><div><span id="mid"></span>Middle text '
          '<b>bold</b><br/>next line</div><table><tr><th>A</th><td>B</td></tr>'
          '</table><p id="n1">Note one.</p></body></html>',
    );
    final doc = EpubDocument.parse(
      Uint8List.fromList(ZipEncoder().encode(archive)),
    );
    expect(doc.title, 'Old Format');
    expect(doc.toc.map((t) => (t.title, t.depth)), [
      ('Start', 0),
      ('Middle', 1),
    ]);
    final text = doc.chapters.single.plainText;
    expect(
      text.substring(doc.toc[1].offset),
      startsWith('Middle text bold\nnext'),
    );
    expect(text, contains('A | B'));
    final chapter = doc.chapters.single;
    final note = chapter.anchors['n1']!;
    expect(text.substring(note), 'Note one.');
    expect(doc.resolve(chapter.path, '#n1'), (0, note));
    final link = (chapter.blocks.first as TextBlock).runs.firstWhere(
      (r) => r.href != null,
    );
    expect((link.text, link.href), ('1', '#n1'));
  });

  test('word joiners before dashes are zero-width glue, not spaces', () async {
    final doc = EpubDocument.parse(
      buildEpub(
        EpubBook('Dashes', 'A. Writer', [
          NovelChapter(
            'One',
            '<p>the star of war﻿—but failed, and joined⁠—so on.</p>',
            Uri.parse('https://example.com/1'),
            null,
          ),
        ], null),
      ),
    );
    final text = doc.chapters.last.plainText;
    expect(text, contains('war⁠—but'));
    expect(text, contains('joined⁠—so'));
    expect(text, isNot(contains('war —')));
    // The line never breaks between a word and the dash joined to it:
    // "aa war" fits the width, but the dash has to go with "war".
    String secondLine(String text) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: const TextStyle(fontSize: 10)),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 65);
      final line = painter.computeLineMetrics()[1];
      final start = painter
          .getLineBoundary(
            painter.getPositionForOffset(Offset(1, line.baseline - 2)),
          )
          .start;
      painter.dispose();
      return text.substring(start);
    }

    expect(secondLine('aa war —but'), startsWith('—'));
    expect(secondLine('aa war⁠—but'), startsWith('war'));
  });

  test('parses on a background isolate', () async {
    final doc = await parseEpub(sampleBook(chapters: 20));
    expect(doc.chapters, hasLength(21));
    expect(doc.resource(doc.chapters[1].path), isNotNull);
    await expectLater(parseEpub(Uint8List(4)), throwsFormatException);
  });

  test('rejects files that are not EPUBs', () {
    expect(
      () => EpubDocument.parse(Uint8List.fromList([1, 2, 3])),
      throwsFormatException,
    );
  });

  testWidgets('paginates chapters without losing or repeating text', (
    tester,
  ) async {
    final doc = EpubDocument.parse(sampleBook());
    final ch = doc.toc.first.chapter;
    final small = await tester.runAsync(
      () => typesetter(doc, font: 14).layout(ch),
    );
    final large = await tester.runAsync(
      () => typesetter(doc, font: 26).layout(ch),
    );
    expect(small!.pages.length, greaterThan(1));
    expect(large!.pages.length, greaterThan(small.pages.length));
    for (final layout in [small, large]) {
      var previous = -1;
      for (final page in layout.pages) {
        expect(page.start, greaterThan(previous));
        expect(page.end, greaterThanOrEqualTo(page.start));
        previous = page.start;
        var bottom = 0.0;
        for (final slice in page.slices) {
          expect(slice.y, greaterThanOrEqualTo(bottom - .01));
          bottom = slice.y + slice.bottom - slice.top;
        }
        expect(bottom, lessThanOrEqualTo(600.5));
      }
      expect(layout.pages.last.end, doc.chapters[ch].length);
      // Every block appears in full across the pages.
      for (var b = 0; b < layout.blocks.length; b++) {
        final covered = layout.pages
            .expand((p) => p.slices)
            .where((s) => s.block == b)
            .fold(0.0, (sum, s) => sum + s.bottom - s.top);
        expect(covered, closeTo(layout.blocks[b].height, .5));
      }
      // Positions map back to the page that shows them.
      final mid = layout.pages[layout.pages.length ~/ 2];
      expect(layout.pageOf(mid.start + 3), layout.pages.indexOf(mid));
      layout.dispose();
    }
  });

  test('keys and buttons map to page turns', () {
    final s = ReaderSettings();
    expect(s.actionFor(LogicalKeyboardKey.audioVolumeDown), KeyAction.next);
    expect(s.actionFor(LogicalKeyboardKey.audioVolumeUp), KeyAction.previous);
    expect(s.actionFor(LogicalKeyboardKey.pageDown), KeyAction.next);
    expect(
      s.actionFor(LogicalKeyboardKey.mediaTrackPrevious),
      KeyAction.previous,
    );
    expect(s.actionFor(LogicalKeyboardKey.keyQ), isNull);
    s.invertVolume = true;
    expect(s.actionFor(LogicalKeyboardKey.audioVolumeUp), KeyAction.next);
    s.volumeKeys = false;
    expect(s.actionFor(LogicalKeyboardKey.audioVolumeUp), isNull);
    s.keys = false;
    expect(s.actionFor(LogicalKeyboardKey.pageDown), isNull);
    // Assigned buttons work even with the built-in keys off, and replace
    // an earlier assignment of the same button.
    s.assignButton(LogicalKeyboardKey.pageDown, forward: false);
    s.assignButton(LogicalKeyboardKey.f13, forward: true);
    s.assignButton(LogicalKeyboardKey.f13, forward: false);
    expect(s.actionFor(LogicalKeyboardKey.pageDown), KeyAction.previous);
    expect(s.actionFor(LogicalKeyboardKey.f13), KeyAction.previous);
    expect(s.buttons, hasLength(2));
    final restored = ReaderSettings(s.toJson());
    expect(restored.actionFor(LogicalKeyboardKey.f13), KeyAction.previous);
    expect(restored.volumeKeys, isFalse);
    expect(restored.invertVolume, isTrue);
    s.dispose();
    restored.dispose();
  });

  group('reader screen', () {
    final looked = <String>[];
    late FakeVoice voice;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      looked.clear();
      voice = FakeVoice();
      Speech.instance = Speech(engineFor: (_) => voice);
      // Every word means the same thing, without the network.
      // Nothing on the device knows the words, so Wiktionary is asked.
      Dictionary.instance = Dictionary(
        wordNet: () async => throw StateError('no built-in dictionary'),
        client: MockClient((request) async {
          looked.add(Uri.decodeComponent(request.url.pathSegments.last));
          return http.Response(
            '{"en":[{"partOfSpeech":"Noun","definitions":'
            '[{"definition":"A test meaning.","examples":["An example."]}]}]}',
            200,
          );
        }),
      );
    });

    Future<ReaderSettings> open(
      WidgetTester tester, {
      Size size = const Size(390, 844),
      Map<String, Object?> extra = const {},
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final settings = ReaderSettings({
        'animation': 'none',
        'fullscreen': false,
        ...extra,
      });
      addTearDown(settings.dispose);
      final doc = EpubDocument.parse(sampleBook());
      await tester.pumpWidget(
        MaterialApp(
          theme: novelTheme(Brightness.light),
          home: ReaderScreen(
            bookId: 'test-book',
            document: doc,
            settings: settings,
          ),
        ),
      );
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      return settings;
    }

    // Only the page part of the footer: the rest has a clock, which can
    // tick over during a test.
    String pageLabel(WidgetTester tester) => tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? '')
        .firstWhere((t) => RegExp(r'^\d+ / \d+').hasMatch(t))
        .split('  ')
        .first;
    final pages = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is PagePainter,
    );

    testWidgets('pages follow a drag and turn when let go far enough', (
      tester,
    ) async {
      await open(tester, extra: {'animation': 'slide'});
      final first = pageLabel(tester);
      expect(pages, findsOneWidget);

      // Mid-drag the next page is drawn beside the current one.
      final gesture = await tester.startGesture(const Offset(300, 420));
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(-12, 0));
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(pages, findsNWidgets(2));
      // With a gutter between them: the pages sit more than a page apart.
      final [a, b] = [
        for (final e in pages.evaluate())
          tester.getTopLeft(find.byWidget(e.widget)).dx,
      ];
      final pageWidth = tester.getSize(pages.first).width;
      expect((a - b).abs(), greaterThanOrEqualTo(pageWidth + 24));
      // A short, slow drag springs back.
      await gesture.up();
      await tester.pumpAndSettle();
      expect(pageLabel(tester), first);
      expect(pages, findsOneWidget);

      // Pulled most of the way, the page turns.
      await tester.timedDragFrom(
        const Offset(360, 420),
        const Offset(-260, 0),
        const Duration(milliseconds: 700),
      );
      await tester.pumpAndSettle();
      expect(pageLabel(tester), isNot(first));
      expect(pages, findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('e-ink pages turn on release without following the finger', (
      tester,
    ) async {
      await open(tester, extra: {'animation': 'slide', 'eink': true});
      final first = pageLabel(tester);
      final gesture = await tester.startGesture(const Offset(340, 420));
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(-25, 0));
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(pages, findsOneWidget);
      await gesture.up();
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(pageLabel(tester), isNot(first));
    });

    testWidgets('holding text shows every action without scrolling', (
      tester,
    ) async {
      await open(tester);
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(const Offset(370, 420));
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }
      await tester.longPressAt(const Offset(120, 300));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      final screen = Offset.zero & const Size(390, 844);
      for (final label in [
        'Copy',
        'Highlight',
        'Note',
        'Look Up',
        'Translate',
        'Search',
        'Wikipedia',
      ]) {
        final text = find.text(label);
        expect(text, findsOneWidget, reason: label);
        expect(
          find.ancestor(of: text, matching: find.byType(Scrollable)),
          findsNothing,
          reason: label,
        );
        final box = tester.getRect(text);
        expect(screen.contains(box.topLeft), isTrue, reason: label);
        expect(screen.contains(box.bottomRight), isTrue, reason: label);
      }
    });

    testWidgets('a book shows a placeholder page while it opens', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final bytes = Completer<Uint8List?>();
      final book = sampleBook();
      await tester.pumpWidget(
        MaterialApp(
          theme: novelTheme(Brightness.light),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  openReader(context, bookId: 'slow-book', bytes: bytes.future),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReaderPlaceholder), findsOneWidget);
      expect(find.bySemanticsLabel('Opening the book'), findsOneWidget);
      expect(pages, findsNothing);

      bytes.complete(book);
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(pages, findsOneWidget);
      expect(find.byType(ReaderPlaceholder), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });

    testWidgets('a missing book closes the reader with a message', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: novelTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openReader(
                  context,
                  bookId: 'gone',
                  bytes: Future.value(null),
                  missing: 'Gone missing.',
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Gone missing.'), findsOneWidget);
      expect(find.byType(ReaderPlaceholder), findsNothing);
      expect(find.text('Open'), findsOneWidget);
    });

    testWidgets('turns pages, opens menus and remembers position', (
      tester,
    ) async {
      await open(tester);
      expect(find.byType(CustomPaint), findsWidgets);
      // Title page, then into chapter 1 via taps on the right edge.
      for (var i = 0; i < 3; i++) {
        await tester.tapAt(const Offset(370, 420));
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }
      final state = await BookState.load('test-book');
      // Saving is debounced; the menu also saves on close.
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      expect(find.text('The Lantern Keeper'), findsOneWidget);
      expect(find.byTooltip('Contents'), findsOneWidget);
      await tester.tap(find.byTooltip('Bookmark this page'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Remove bookmark'), findsOneWidget);
      await tester.tap(find.byTooltip('Contents'));
      await tester.pumpAndSettle();
      expect(find.text('Chapter 3'), findsOneWidget);
      await tester.tap(find.text('Chapter 3'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Back to where you were'), findsOneWidget);
      // Its X dismisses the pill (not "Delete").
      expect(find.byTooltip('Dismiss'), findsOneWidget);
      // Keyboard navigation.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      final saved = await BookState.load('test-book');
      expect(saved.chapter, 3);
      expect(saved.bookmarks, hasLength(1));
      expect(saved.progress, greaterThan(.6));
      expect(state.id, 'test-book');
    });

    testWidgets('typesetting sheet changes the layout live', (tester) async {
      final settings = await open(tester);
      await tester.tapAt(const Offset(195, 820));
      await tester.pumpAndSettle();
      expect(find.text('Themes & Settings'), findsOneWidget);
      await tester.tap(find.byTooltip('Increase font size'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(settings.fontSize, 20);
      // Themes sit in a horizontal row, like Apple Books.
      await tester.dragUntilVisible(
        find.text('Night'),
        find.text('Paper'),
        const Offset(-150, 0),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Night'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(settings.palette, 'night');
      await tester.tap(find.text('Scroll'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(settings.view, ReaderView.scroll);
      expect(tester.takeException(), isNull);
    });

    testWidgets('long-press selects text and creates a highlight', (
      tester,
    ) async {
      await open(tester);
      final settings = ReaderSettings();
      settings.dispose();
      // Move to chapter 1, which is full of text.
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(const Offset(370, 420));
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }
      await tester.longPressAt(const Offset(120, 300));
      await tester.pumpAndSettle();
      expect(find.text('Highlight'), findsOneWidget);
      await tester.tap(find.text('Highlight'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bookmarks & Highlights'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Highlights ('));
      await tester.pumpAndSettle();
      expect(find.text('Highlights (1)'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      final saved = await BookState.load('test-book');
      expect(saved.highlights.single.text, isNotEmpty);
    });

    testWidgets('holding a word shows its definition', (tester) async {
      final settings = await open(tester);
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(const Offset(370, 420));
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }
      await tester.longPressAt(const Offset(120, 300));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('definition-preview')), findsOneWidget);
      expect(find.text('A test meaning.'), findsOneWidget);
      expect(find.text('Highlight'), findsOneWidget);
      expect(looked, hasLength(1));

      // The speaker reads the word and its definition.
      await tester.tap(find.byKey(const Key('definition-speak')));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(voice.spoken.single, endsWith('. A test meaning.'));
      voice.complete();

      // Tapping the card opens the full definition.
      await tester.tap(find.byKey(const Key('definition-preview')));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
      expect(find.text('An example.'), findsOneWidget);
      expect(find.text('Open in Wiktionary'), findsOneWidget);
      expect(find.text('Highlight'), findsNothing);
      await tester.tapAt(const Offset(195, 20));
      await tester.pumpAndSettle();

      // Turned off, holding a word only shows the menu.
      settings.update((s) => s.holdToDefine = false);
      await tester.longPressAt(const Offset(120, 300));
      await tester.pumpAndSettle();
      expect(find.text('Highlight'), findsOneWidget);
      expect(find.byKey(const Key('definition-preview')), findsNothing);
    });

    testWidgets(
      'reading aloud turns the page mid-sentence, and leaves the volume buttons',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        ReaderDevice.reset();
        final calls = <(String, Object?)>[];
        const channel = MethodChannel('moonleaf/reader');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            calls.add((call.method, call.arguments));
            return null;
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          );
          ReaderDevice.reset();
        });
        Object? last(String method) =>
            calls.lastWhere((c) => c.$1 == method).$2;
        // One sentence several pages long.
        final words = List.filled(900, 'lantern').join(' ');
        final doc = EpubDocument.parse(
          buildEpub(
            EpubBook('Long', 'A. Writer', [
              NovelChapter(
                'Chapter 1',
                '<p>$words.</p>',
                Uri.parse('https://example.com/1'),
                null,
              ),
            ], null),
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: novelTheme(Brightness.light),
            home: ReaderScreen(
              bookId: 'long',
              document: doc,
              initialChapter: doc.chapters.length - 1,
              settings: ReaderSettings({
                'animation': 'none',
                'fullscreen': false,
              }),
            ),
          ),
        );
        Future<void> settle() async {
          await tester.runAsync(
            () => Future.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pumpAndSettle();
        }

        await settle();
        expect(last('volumePages'), isTrue);
        await tester.tapAt(const Offset(195, 40));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Read aloud'));
        await settle();
        expect(last('volumePages'), isFalse);
        while (!voice.spoken.last.startsWith('lantern')) {
          voice.complete();
          await settle();
        }
        expect(pageLabel(tester), startsWith('1 / '));
        // A piece of text that starts on this page and ends on the next:
        // the page turns when the voice gets past its end, before the piece
        // is finished.
        var turned = false;
        for (var i = 0; i < 20 && !turned; i++) {
          final piece = voice.spoken.length;
          voice.onSpoken!(0);
          await settle();
          expect(pageLabel(tester), startsWith('1 / '));
          voice.onSpoken!(voice.spoken.last.length - 3);
          await settle();
          turned = !pageLabel(tester).startsWith('1 / ');
          if (turned) {
            expect(voice.spoken.length, piece);
            expect(pageLabel(tester), startsWith('2 / '));
          } else {
            voice.complete();
            await settle();
          }
        }
        expect(turned, isTrue);

        await tester.tap(find.byTooltip('Stop reading aloud'));
        await settle();
        expect(last('volumePages'), isTrue);
      },
    );

    testWidgets('reads aloud, turning pages as it goes', (tester) async {
      await open(tester);
      String page() => tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? '')
          .firstWhere((t) => RegExp(r'^\d+ / \d+').hasMatch(t));
      Future<void> settle() async {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pumpAndSettle();
      }

      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Read aloud'));
      await settle();
      expect(voice.spoken, hasLength(1));
      expect(find.byKey(const Key('read-aloud-play')), findsOneWidget);
      expect(find.byTooltip('Pause'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byTooltip('Voice'),
          matching: find.byIcon(CupertinoIcons.waveform),
        ),
        findsOneWidget,
      );

      // Sentence after sentence: from the title page into chapter 1, then
      // onto its next page.
      String pageNumber() => page().split(' ').first;
      for (final next in ['2', '3']) {
        for (var i = 0; i < 60 && pageNumber() != next; i++) {
          voice.complete();
          await settle();
        }
        expect(pageNumber(), next);
      }
      expect(voice.spoken.take(3), [
        'The Lantern Keeper',
        'A. Writer',
        'Chapter 1',
      ]);
      expect(voice.spoken.length, greaterThan(6));
      // Nothing is read twice in a row.
      for (var i = 1; i < voice.spoken.length; i++) {
        expect(voice.spoken[i], isNot(voice.spoken[i - 1]));
      }

      // The speed button steps up from normal speed.
      await tester.tap(find.byKey(const Key('read-aloud-speed')));
      await settle();
      expect(Speech.instance.rate, 1.25);

      await tester.tap(find.byTooltip('Pause'));
      await settle();
      expect(voice.stops, greaterThan(0));
      expect(find.byTooltip('Play'), findsOneWidget);

      await tester.tap(find.byTooltip('Stop reading aloud'));
      await settle();
      expect(find.byKey(const Key('read-aloud-play')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the menu\'s close button closes the book', (tester) async {
      await open(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: novelTheme(Brightness.light),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ReaderScreen(
                    bookId: 'test-book',
                    document: EpubDocument.parse(sampleBook()),
                    settings: ReaderSettings({
                      'animation': 'none',
                      'fullscreen': false,
                    }),
                  ),
                ),
              ),
              child: const Text('Shelf'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Shelf'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Close book'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReaderScreen), findsNothing);
      expect(find.text('Shelf'), findsOneWidget);
    });

    testWidgets('Back closes the menu and read aloud before the book', (
      tester,
    ) async {
      // Sizes the view; the reader then opens above another route.
      await open(tester);
      await tester.pumpWidget(
        MaterialApp(
          theme: novelTheme(Brightness.light),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ReaderScreen(
                    bookId: 'test-book',
                    document: EpubDocument.parse(sampleBook()),
                    settings: ReaderSettings({
                      'animation': 'none',
                      'fullscreen': false,
                    }),
                  ),
                ),
              ),
              child: const Text('Shelf'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Shelf'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pumpAndSettle();
      }

      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Contents'), findsOneWidget);
      await back();
      expect(find.byTooltip('Contents'), findsNothing);
      expect(find.byType(ReaderScreen), findsOneWidget);

      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Read aloud'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('read-aloud-play')), findsOneWidget);
      await back();
      expect(find.byKey(const Key('read-aloud-play')), findsNothing);
      expect(find.byType(ReaderScreen), findsOneWidget);

      await back();
      expect(find.byType(ReaderScreen), findsNothing);
      expect(find.text('Shelf'), findsOneWidget);
    });

    testWidgets('opening at a chapter keeps a way back to the saved place', (
      tester,
    ) async {
      final saved = await BookState.load('test-book')
        ..chapter = 2
        ..offset = 40;
      await tester.runAsync(() async => saved.save());
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: novelTheme(Brightness.light),
          home: ReaderScreen(
            bookId: 'test-book',
            document: EpubDocument.parse(sampleBook()),
            settings: ReaderSettings({
              'animation': 'none',
              'fullscreen': false,
            }),
            initialChapter: 4,
          ),
        ),
      );
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Back to where you were'), findsOneWidget);
      await tester.tap(find.text('Back to where you were'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect((await BookState.load('test-book')).chapter, 2);
    });

    testWidgets('Go To lands on the page typed with the keyboard up', (
      tester,
    ) async {
      await open(
        tester,
        extra: {
          'footerItems': ['pageInBook'],
        },
      );
      Future<void> settle() async {
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
      }

      await settle();
      String page() => pageLabel(tester);
      final total = page().split(' / ').last;
      expect(int.parse(total), greaterThan(8));
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Go to Page or %'));
      await tester.pumpAndSettle();
      // The keyboard covers a third of the screen while the number is typed.
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await settle();
      await tester.enterText(find.byKey(const Key('go-to-field')), '7');
      await tester.tap(find.text('Go'));
      await settle();
      tester.view.resetViewInsets();
      await settle();
      expect(page(), '7 / $total');
    });

    testWidgets('the status bar shows the chapter page, or the book page', (
      tester,
    ) async {
      final settings = await open(tester);
      expect(pageLabel(tester), startsWith('1 / '));
      // Turn to the next chapter: the chapter page starts again at 1.
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next Chapter'));
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(pageLabel(tester), startsWith('1 / '));
      settings.update((s) {
        s.footerItems
          ..remove(FooterItem.pageInChapter)
          ..add(FooterItem.pageInBook);
      });
      await tester.pumpAndSettle();
      expect(pageLabel(tester), isNot(startsWith('1 / ')));
    });

    testWidgets('theme swatches are buttons for screen readers', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final settings = await open(tester);
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Themes & Settings'));
      await tester.pumpAndSettle();
      final sepia = find.bySemanticsLabel('Sepia theme');
      expect(
        tester.getSemantics(sepia),
        isSemantics(isButton: true, hasTapAction: true),
      );
      tester.semantics.tap(find.semantics.byLabel('Sepia theme'));
      await tester.pumpAndSettle();
      expect(settings.palette, 'sepia');
      semantics.dispose();
    });

    testWidgets('a new book opens where its text begins', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: novelTheme(Brightness.light),
          home: ReaderScreen(
            bookId: 'classic',
            document: EpubDocument.parse(frontMatterBook()),
            settings: ReaderSettings({
              'animation': 'none',
              'fullscreen': false,
              'footerItems': ['pageInBook'],
            }),
          ),
        ),
      );
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(pageLabel(tester), '3 / 3');
    });

    testWidgets('scrubbing names the place in the bar, not a bubble', (
      tester,
    ) async {
      await open(tester);
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      final slider = find.byType(Slider).last;
      final from = tester.getCenter(slider);
      final gesture = await tester.startGesture(
        from - Offset(tester.getSize(slider).width / 2 - 20, 0),
      );
      await gesture.moveBy(const Offset(60, 0));
      await tester.pump();
      final scrubbing = find.textContaining(RegExp(r'^\d+% · '));
      expect(scrubbing, findsOneWidget);
      expect(find.textContaining(RegExp(r'^Page \d+ of')), findsNothing);
      await gesture.up();
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(scrubbing, findsNothing);
    });

    testWidgets('search finds text across chapters', (tester) async {
      await open(tester);
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Search in book'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Lantern 7 of chapter 2');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('1 matches'), findsOneWidget);
      await tester.tap(find.textContaining('flickered').first);
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Back to where you were'), findsOneWidget);
    });

    for (final eink in [true, false]) {
      testWidgets('menu in e-ink screen mode ${eink ? 'on' : 'off'}', (
        tester,
      ) async {
        final modes = <Object?>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
              modes.add(call.arguments);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        await open(tester, extra: {'fullscreen': true, 'eink': eink});
        final before = modes.length;
        await tester.tapAt(const Offset(195, 40));
        await tester.pump();
        expect(find.byTooltip('Contents'), findsOneWidget);
        expect(find.byType(BackdropFilter), eink ? findsNothing : findsWidgets);
        // Opening the menu shows the system bars only outside e-ink mode.
        expect(modes.length - before, eink ? 0 : 1);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      });
    }

    testWidgets('volume and assigned buttons turn pages', (tester) async {
      final settings = await open(tester);
      // The footer shows "page / pages" once the book is counted.
      String page() => tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? '')
          .firstWhere((t) => RegExp(r'^\d+ / \d+').hasMatch(t));
      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }

      final start = page();
      await press(LogicalKeyboardKey.audioVolumeDown);
      final second = page();
      expect(second, isNot(start));
      await press(LogicalKeyboardKey.audioVolumeUp);
      expect(page(), start);
      // Still works after the reader loses focus, as it does when the app
      // steps aside for a permission prompt or the share sheet.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await press(LogicalKeyboardKey.audioVolumeDown);
      expect(page(), second);
      await press(LogicalKeyboardKey.audioVolumeUp);
      expect(page(), start);
      settings.update((s) => s.volumeKeys = false);
      await press(LogicalKeyboardKey.audioVolumeDown);
      expect(page(), start);

      // Assign another button: Themes & Settings → Customize → Controls.
      await tester.tapAt(const Offset(195, 820));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Customize…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Controls'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Button for next page'),
        200,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('reader-controls')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(find.text('Button for next page'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Button for next page'));
      await tester.pumpAndSettle();
      expect(
        find.text('Press the button you want to use now.'),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await tester.pumpAndSettle();
      expect(
        settings.buttons.single.id,
        LogicalKeyboardKey.mediaPlayPause.keyId,
      );
      expect(settings.buttons.single.forward, isTrue);
      Navigator.of(tester.element(find.text('Controls'))).pop();
      await tester.pumpAndSettle();
      await press(LogicalKeyboardKey.mediaPlayPause);
      expect(page(), second);
    });

    testWidgets('Android volume buttons and screen-on follow the reader', (
      tester,
    ) async {
      ReaderDevice.reset();
      final calls = <(String, Object?)>[];
      const channel = MethodChannel('moonleaf/reader');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add((call.method, call.arguments));
        return null;
      });
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
        ReaderDevice.reset();
      });
      Object? last(String method) => calls.lastWhere((c) => c.$1 == method).$2;
      await open(tester);
      expect(last('volumePages'), isTrue);
      expect(last('keepScreenOn'), isTrue);
      String page() => tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? '')
          .firstWhere((t) => RegExp(r'^\d+ / \d+').hasMatch(t));
      Future<void> press({required bool up}) async {
        await ReaderDevice.pressVolume(up: up);
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }

      final start = page();
      await press(up: false);
      expect(page(), isNot(start));
      await press(up: true);
      expect(page(), start);
      // Coming back from the background claims the buttons again, even if
      // Android forgot them.
      calls.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(last('volumePages'), isTrue);
      expect(last('keepScreenOn'), isTrue);
      // A screen over the reader gets the buttons back.
      Navigator.of(tester.element(find.byType(ReaderScreen)))
          .push(MaterialPageRoute<void>(builder: (_) => const Text('Over')));
      await tester.pumpAndSettle();
      expect(last('volumePages'), isFalse);
      Navigator.of(tester.element(find.text('Over'))).pop();
      await tester.pumpAndSettle();
      expect(last('volumePages'), isTrue);
      // Closing the reader returns the buttons and lets the screen sleep.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(last('volumePages'), isFalse);
      expect(last('keepScreenOn'), isFalse);
    });

    for (final size in const [Size(320, 568), Size(360, 640)]) {
      testWidgets('fits a ${size.width.round()}-pt phone with large text', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await open(tester, size: size);
        // Menu bars.
        await tester.tapAt(Offset(size.width / 2, 30));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tapAt(Offset(size.width / 2, size.height / 2));
        await tester.pumpAndSettle();
        // Themes & Settings, then every detailed settings tab.
        await tester.tapAt(Offset(size.width / 2, size.height - 20));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Themes & Settings');
        await tester.ensureVisible(find.text('Customize…'));
        await tester.tap(find.text('Customize…'));
        await tester.pumpAndSettle();
        for (final tab in ['Layout', 'Theme', 'Controls', 'Status', 'Text']) {
          await tester.tap(find.text(tab).last);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: tab);
        }
      });
    }

    testWidgets('screen readers can read the page', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      // The title page, then chapter text after turning the page.
      expect(find.bySemanticsLabel(RegExp('The Lantern Keeper')), findsWidgets);
      for (var i = 0; i < 1; i++) {
        await tester.tapAt(const Offset(370, 420));
        await tester.runAsync(
          () => Future.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pumpAndSettle();
      }
      expect(
        find.bySemanticsLabel(RegExp('Lantern 1 of chapter 1 flickered')),
        findsOneWidget,
      );
      semantics.dispose();
    });
  });
}
