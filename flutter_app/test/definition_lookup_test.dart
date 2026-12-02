// Looking up words inside a definition, and reopening the book that was
// open when the app closed.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:novel_to_epub/data/novel_service.dart';
import 'package:novel_to_epub/library/library_store.dart';
import 'package:novel_to_epub/library/reading.dart';
import 'package:novel_to_epub/reader/definition_view.dart';
import 'package:novel_to_epub/reader/dictionary.dart';
import 'package:novel_to_epub/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _meanings = {
  'lantern': 'A case for a flame.',
  'flame': 'The glowing gas of a fire.',
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('tapping a word in a definition looks it up', (tester) async {
    final dictionary = Dictionary(
      wordNet: () async => throw StateError('none'),
      client: MockClient((request) async {
        final word = request.url.pathSegments.last;
        final meaning = _meanings[word];
        if (meaning == null) return http.Response('{}', 404);
        return http.Response(
          '{"en":[{"partOfSpeech":"Noun","definitions":'
          '[{"definition":"$meaning"}]}]}',
          200,
        );
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: novelTheme(Brightness.light),
        home: Scaffold(
          body: DefinitionSheet(
            text: 'lantern',
            language: 'en',
            dictionary: dictionary,
          ),
        ),
      ),
    );
    Future<void> settle() async {
      await tester.runAsync(
        () => Future.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }

    await settle();
    expect(find.text('A case for a flame.'), findsOneWidget);
    expect(find.byKey(const Key('definition-back')), findsNothing);

    // Tap "flame" in the definition.
    final text = find.text('A case for a flame.');
    final box = tester.getRect(text);
    await tester.tapAt(Offset(box.right - 20, box.center.dy));
    await settle();
    expect(find.text('flame'), findsOneWidget);
    expect(find.text('The glowing gas of a fire.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('definition-back')));
    await settle();
    expect(find.text('A case for a flame.'), findsOneWidget);
    expect(find.byKey(const Key('definition-back')), findsNothing);
  });

  testWidgets('reopens the book that was open when the app closed', (
    tester,
  ) async {
    final store = await LibraryStore.load();
    addTearDown(store.dispose);
    await store.attachEpub(
      'https://www.royalroad.com/fiction/1/sample/',
      'web-sample.epub',
      const BookMetadata(title: 'Kept Novel', author: 'Someone'),
    );
    final url = store.novels.single.url;
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const Scaffold();
          },
        ),
      ),
    );
    final opened = <String>[];
    Future<void> resume() =>
        resumeReading(context, store, open: (n) async => opened.add(n.url));

    // Closed from the reader: nothing to reopen.
    await resume();
    expect(opened, isEmpty);

    await setReadingNow(url);
    await resume();
    expect(opened, [url]);

    // A book since removed from the library isn't opened.
    await setReadingNow('https://example.com/gone');
    await resume();
    expect(opened, [url]);

    // The page shown over the app while reopening is always taken down.
    await setReadingNow(url);
    await tester.runAsync(prepareResume);
    expect(reopening.value, url);
    await resume();
    expect(reopening.value, isNull);
    await setReadingNow('https://example.com/gone');
    await tester.runAsync(prepareResume);
    expect(reopening.value, 'https://example.com/gone');
    await resume();
    expect(reopening.value, isNull);
  });
}
