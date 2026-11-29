import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:novel_to_epub/data/local_novel_service.dart';
import 'package:novel_to_epub/data/novel_service.dart';
import 'package:novel_to_epub/data/site_extractors.dart';
import 'package:novel_to_epub/reader/epub_document.dart';

const root = 'https://novelsworld.org';
const book = '$root/novel/lantern-keeper';
const first = '$book/chapter-1-the-bell';
const second = '$book/chapter-2-fog';
String fixture(String name) =>
    File('../tests/fixtures/novelsworld/$name.html').readAsStringSync();

void main() {
  const parser = NovelsWorldExtractor();
  final firstUri = Uri.parse(first);

  test('Novels World metadata starts at Start Reading', () {
    expect(extractorFor(Uri.parse(book)), isA<NovelsWorldExtractor>());
    expect(
      extractorFor(Uri.parse(book.replaceFirst('://', '://www.'))),
      isA<NovelsWorldExtractor>(),
    );
    final metadata = parser.book(fixture('book'), Uri.parse(book));
    expect(metadata.title, 'The Lantern Keeper');
    expect(metadata.author, 'Lin Wei');
    expect(metadata.description, 'A keeper and a bell. A quiet harbor.');
    expect(metadata.firstChapter, first);
    expect(
      metadata.coverUrl,
      'https://assets.novelsworld.org/covers/lantern.jpg',
    );
    expect(parser.isChapter(Uri.parse(book)), isFalse);
    expect(parser.novelFromPath(Uri.parse('$second?x=1')).toString(), book);
    expect(
      () => parser.book('<h1>Not a story</h1>', Uri.parse(book)),
      throwsA(isA<ApiException>()),
    );
  });

  test('Novels World chapter keeps text and formatting only', () {
    final chapter = parser.chapter(fixture('chapter'), firstUri, 1);
    expect(chapter.title, 'Chapter 1: The Bell');
    expect(chapter.next.toString(), second);
    final paragraphs = html
        .parse(chapter.content)
        .querySelectorAll('p')
        .map((p) => p.text)
        .where((t) => t.isNotEmpty);
    expect(paragraphs, [
      'First paragraph.',
      'Second paragraph.',
      'Third paragraph.',
    ]);
    expect(chapter.content, contains('<em>paragraph</em>'));
    for (final unwanted in ['advertisement', 'Lantern Keeper', 'Log in']) {
      expect(chapter.content, isNot(contains(unwanted)));
    }
    expect(parser.chapter(fixture('final'), Uri.parse(second), 2).next, isNull);
    for (final source in [
      '',
      '<h1>404</h1>',
      '<article><div class="max-w-none"> <p></p></div></article>',
    ]) {
      expect(
        () => parser.chapter(source, firstUri, 1),
        throwsA(isA<ApiException>()),
      );
    }
  });

  test('Novels World navigation stays in this novel', () {
    expect(sameNovel(firstUri, Uri.parse(second)), isTrue);
    expect(
      sameNovel(firstUri, Uri.parse(second.replaceFirst('://', '://www.'))),
      isTrue,
    );
    for (final target in [
      'https://evil.test/novel/lantern-keeper/chapter-2-fog',
      '$root/novel/other/chapter-2',
      '$root/login',
      'https://novelsworld.org.evil.test/novel/lantern-keeper/chapter-2-fog',
    ]) {
      expect(sameNovel(firstUri, Uri.parse(target)), isFalse);
      expect(
        () => parser.chapter(
          fixture('chapter')
              .replaceFirst('/novel/lantern-keeper/chapter-2-fog', target),
          firstUri,
          1,
        ),
        throwsA(isA<ApiException>()),
      );
      expect(
        () => parser.book(
          fixture('book')
              .replaceFirst('/novel/lantern-keeper/chapter-1-the-bell', target),
          Uri.parse(book),
        ),
        throwsA(isA<ApiException>()),
      );
    }
  });

  test(
    'Novels World chapter link detects whole novel and builds EPUB',
    () async {
      final pages = {
        book: fixture('book'),
        first: fixture('chapter'),
        second: fixture('final'),
      };
      final calls = <String>[];
      final service = LocalNovelService(
        client: MockClient((request) async {
          calls.add(request.url.toString());
          return http.Response(pages[request.url.toString()]!, 200);
        }),
      );
      addTearDown(service.close);
      final metadata = await service.detect(second);
      expect(metadata.url, book);
      expect(metadata.firstChapter, first);
      final id = await service.extract(
        url: metadata.url,
        title: metadata.title,
        author: metadata.author,
        chapterUrl: metadata.firstChapter,
      );
      ExtractionJob? result;
      for (var i = 0; i < 500; i++) {
        result = await service.job(id);
        if (!result.active) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(result!.error, isNull);
      expect(result.status, 'complete');
      expect(result.chapters, 2);
      expect(calls, [book, first, second]);
      final epub = EpubDocument.parse(await service.download(id));
      final text = epub.chapters.map((c) => c.plainText).join();
      expect(text.indexOf('First'), lessThan(text.indexOf('Second')));
      expect(text.indexOf('Second'), lessThan(text.indexOf('Third')));
      expect(text, contains('The end.'));
    },
  );
}
