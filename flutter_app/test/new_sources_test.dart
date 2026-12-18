// Novellunar (through the in-app browser) and Thunderscans (free chapters;
// coin-locked ones end the download). Fixtures follow each site's layout
// with sample content.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:novel_to_epub/data/local_novel_service.dart';
import 'package:novel_to_epub/data/novel_service.dart';
import 'package:novel_to_epub/data/page_loader.dart';
import 'package:novel_to_epub/data/site_extractors.dart';
import 'package:novel_to_epub/reader/epub_document.dart';

String fixture(String site, String name) =>
    File('../tests/fixtures/$site/$name.html').readAsStringSync();

class FakeBrowser implements PageLoader {
  FakeBrowser(this.pages);
  final Map<String, String> pages;
  final loaded = <String>[];
  @override
  Future<String> load(Uri url) async {
    loaded.add(url.toString());
    return pages[url.toString()] ?? (throw ApiException('No fixture for $url'));
  }
}

Future<ExtractionJob> finish(LocalNovelService service, String id) async {
  for (var i = 0; i < 500; i++) {
    final job = await service.job(id);
    if (!job.active) return job;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  throw StateError('Job did not finish');
}

Future<(ExtractionJob, EpubDocument?)> extract(
  LocalNovelService service,
  BookMetadata metadata,
) async {
  final id = await service.extract(
    url: metadata.url,
    title: metadata.title,
    author: metadata.author,
    chapterUrl: metadata.firstChapter,
  );
  final job = await finish(service, id);
  return (
    job,
    job.status == 'complete'
        ? EpubDocument.parse(await service.download(id))
        : null,
  );
}

List<String> paragraphs(String content) =>
    html.parse(content).querySelectorAll('p').map((p) => p.text).toList();

void main() {
  group('Novellunar', () {
    const root = 'https://novellunar.com';
    const book = '$root/novel/the-quiet-orbit';
    String ch(int n) => '$book/chapter/$n';
    String page(String name) => fixture('novellunar', name);
    const parser = NovellunarExtractor();

    test('metadata, chapter text and the chapter counter', () {
      expect(extractorFor(Uri.parse(book)), isA<NovellunarExtractor>());
      expect(parser.needsBrowser, isTrue);
      final metadata = parser.book(page('book'), Uri.parse(book));
      expect(metadata.title, 'The Quiet Orbit');
      expect(metadata.author, 'Ada Reyes');
      expect(metadata.firstChapter, ch(1));
      expect(
        metadata.coverUrl,
        'https://img.novellunar.com/the-quiet-orbit.webp',
      );
      expect(
        metadata.description,
        'A courier in orbit. A message nobody sent.',
      );
      expect(parser.isChapter(Uri.parse(ch(2))), isTrue);
      expect(parser.isChapter(Uri.parse(book)), isFalse);
      expect(parser.novelFromPath(Uri.parse(ch(2))).toString(), book);

      final chapter = parser.chapter(page('chapter'), Uri.parse(ch(1)), 1);
      expect(chapter.title, 'Chapter 1');
      expect(chapter.next.toString(), ch(2));
      expect(paragraphs(chapter.content), [
        'First sentence. Still the first paragraph.',
        'Second paragraph & more.',
        'Third paragraph.',
      ]);
      expect(chapter.content, contains('<em>first</em>'));
      expect(chapter.content, isNot(contains('ads.example')));
      expect(chapter.content, isNot(contains('Trending')));
      expect(parser.chapter(page('final'), Uri.parse(ch(3)), 3).next, isNull);
      for (final source in ['', '<h1>404</h1>', '<article></article>']) {
        expect(
          () => parser.chapter(source, Uri.parse(ch(1)), 1),
          throwsA(isA<ApiException>()),
        );
      }
      expect(sameNovel(Uri.parse(ch(1)), Uri.parse(ch(2))), isTrue);
      expect(
        sameNovel(Uri.parse(ch(1)), Uri.parse('$root/novel/other/chapter/2')),
        isFalse,
      );
    });

    test('a chapter link downloads the book through the browser', () async {
      final browser = FakeBrowser({
        book: page('book'),
        ch(1): page('chapter'),
        ch(2): page('chapter')
            .replaceAll('1<!-- -->/', '2<!-- -->/')
            .replaceAll('Chapter 1<', 'Chapter 2<'),
        ch(3): page('final'),
      });
      final service = LocalNovelService(
        browser: browser,
        politeDelay: Duration.zero,
      );
      addTearDown(service.close);
      final metadata = await service.detect(ch(2));
      expect(metadata.url, book);
      final (job, epub) = await extract(service, metadata);
      expect(job.error, isNull);
      expect(job.chapters, 3);
      expect(browser.loaded, [book, ch(1), ch(2), ch(3)]);
      expect(epub!.toc.map((t) => t.title), [
        "Chapter 1",
        "Chapter 2",
        "Chapter 3",
      ]);
    });
  });

  group('Thunderscans', () {
    const root = 'https://en-thunderscans.com';
    const book = '$root/comics/harbor-lights-novel/';
    String ch(int n) => '$root/harbor-lights-novel-chapter-$n/';
    String page(String name) => fixture('thunderscans', name);
    const parser = ThunderscansExtractor();

    test('metadata starts at the first free chapter', () {
      expect(extractorFor(Uri.parse(book)), isA<ThunderscansExtractor>());
      final metadata = parser.book(page('book'), Uri.parse(book));
      expect(metadata.title, 'Harbor Lights');
      expect(metadata.author, 'Mira Song');
      expect(metadata.firstChapter, ch(1));
      expect(metadata.coverUrl, '$root/wp-content/uploads/harbor.webp');
      expect(metadata.description, 'A lighthouse keeper. A storm at sea.');
      expect(
        () => parser.book(
          page('book').replaceFirst('<i>Novel</i>', '<i>Manhwa</i>'),
          Uri.parse(book),
        ),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            contains('manhwa, not a novel'),
          ),
        ),
      );
      expect(parser.isChapter(Uri.parse('$root/x-chapter-24-1/')), isTrue);
      expect(parser.isChapter(Uri.parse(book)), isFalse);
    });

    test('chapter text, title, next link and locked chapters', () {
      final chapter = parser.chapter(page('chapter'), Uri.parse(ch(1)), 1);
      expect(chapter.title, 'Chapter 1');
      expect(chapter.next.toString(), ch(2));
      expect(paragraphs(chapter.content), [
        'First paragraph.',
        'Second paragraph.',
        'Third paragraph.',
      ]);
      expect(chapter.content, isNot(contains('advertisement')));
      expect(
        () => parser.chapter(page('locked'), Uri.parse(ch(3)), 3),
        throwsA(isA<LockedChapterException>()),
      );
      expect(
        () => parser.chapter(
          page('chapter').replaceFirst(
            'harbor-lights-novel-chapter-2',
            'other-novel-chapter-2',
          ),
          Uri.parse(ch(1)),
          1,
        ),
        throwsA(isA<ApiException>()),
      );
      expect(sameNovel(Uri.parse(ch(1)), Uri.parse(ch(2))), isTrue);
      expect(
        sameNovel(Uri.parse(ch(1)), Uri.parse('$root/other-chapter-2/')),
        isFalse,
      );
    });

    test('a download keeps the free chapters before a locked one', () async {
      final pages = {
        book: page('book'),
        ch(1): page('chapter'),
        ch(2): page('final'),
        ch(3): page('locked'),
      };
      final calls = <String>[];
      final service = LocalNovelService(
        client: MockClient((request) async {
          calls.add(request.url.toString());
          return http.Response(pages[request.url.toString()]!, 200);
        }),
      );
      addTearDown(service.close);
      final metadata = await service.detect(ch(2));
      expect(metadata.url, book);
      final (job, epub) = await extract(service, metadata);
      expect(job.error, isNull);
      expect(job.chapters, 2);
      expect(calls.sublist(calls.length - 3), [ch(1), ch(2), ch(3)]);
      expect(epub!.toc.map((t) => t.title), ["Chapter 1", "Chapter 2"]);
    });
  });
}
