// Saving words from the dictionary and reviewing them in My Words.
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:novel_to_epub/library/words_screen.dart';
import 'package:novel_to_epub/reader/definition_view.dart';
import 'package:novel_to_epub/reader/dictionary.dart';
import 'package:novel_to_epub/reader/word_list.dart';
import 'package:novel_to_epub/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Dictionary _dictionary() => Dictionary(
  wordNet: () async => throw StateError('none'),
  client: MockClient(
    (request) async => http.Response(
      '{"en":[{"partOfSpeech":"Noun","definitions":'
      '[{"definition":"Meaning of ${request.url.pathSegments.last}."}]}]}',
      200,
    ),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('saved words are kept between launches', () async {
    final words = WordList.forTest();
    await words.add('Lantern', book: 'A Book');
    await words.add('lantern');
    await words.add('ferry');
    expect(words.words.map((w) => w.word), ['ferry', 'Lantern']);
    await words.reviewed('ferry', knew: true);
    await words.reviewed('lantern', knew: false);

    final again = WordList.forTest();
    await again.load();
    expect(again.learning.single.word, 'Lantern');
    expect(again.learning.single.book, 'A Book');
    expect(again.learning.single.reviews, 1);
    expect(again.known.single.word, 'ferry');
    await again.remove('LANTERN');
    expect(again.contains('lantern'), isFalse);
  });

  testWidgets('saves a word from its definition', (tester) async {
    final words = WordList.instance = WordList.forTest();
    await tester.pumpWidget(
      MaterialApp(
        theme: novelTheme(Brightness.light),
        home: Scaffold(
          body: DefinitionSheet(
            text: 'lantern',
            language: 'en',
            dictionary: _dictionary(),
            book: 'A Book',
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
    // My Words has its own icon; the bookmark means "bookmark this page".
    Finder icon(IconData data) => find.descendant(
      of: find.byKey(const Key('definition-sheet-save')),
      matching: find.byIcon(data),
    );
    expect(icon(CupertinoIcons.rectangle_stack_badge_plus), findsOneWidget);
    expect(icon(CupertinoIcons.bookmark), findsNothing);
    await tester.tap(find.byKey(const Key('definition-sheet-save')));
    await tester.pumpAndSettle();
    expect(words.find('lantern')?.book, 'A Book');
    expect(icon(CupertinoIcons.rectangle_stack_fill), findsOneWidget);
    await tester.tap(find.byKey(const Key('definition-sheet-save')));
    await tester.pumpAndSettle();
    expect(words.contains('lantern'), isFalse);
  });

  testWidgets('reviews words being learned', (tester) async {
    final words = WordList.forTest();
    await words.add('lantern');
    await words.add('ferry');
    final dictionary = _dictionary();
    await tester.pumpWidget(
      MaterialApp(
        theme: novelTheme(Brightness.light),
        home: WordsScreen(words: words, dictionary: dictionary),
      ),
    );
    Future<void> settle() async {
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }

    await settle();
    expect(find.text('Learning (2)'), findsOneWidget);
    expect(find.text('Meaning of lantern.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('words-review')));
    await settle();
    // Both have been reviewed 0 times; the newest is first.
    expect(find.text('ferry'), findsOneWidget);
    expect(find.text('Meaning of ferry.'), findsNothing);
    await tester.tap(find.byKey(const Key('review-show')));
    await settle();
    expect(find.text('Meaning of ferry.'), findsOneWidget);
    await tester.tap(find.byKey(const Key('review-knew')));
    await settle();
    await tester.tap(find.byKey(const Key('review-show')));
    await settle();
    await tester.tap(find.byKey(const Key('review-again')));
    await settle();
    expect(
      find.text('You knew 1 of 2. Words you knew moved to Learned.'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('review-done')));
    await settle();
    expect(find.text('Learning (1)'), findsOneWidget);
    expect(find.text('Learned (1)'), findsOneWidget);
    expect(words.known.single.word, 'ferry');
  });
}
