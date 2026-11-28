import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:novel_to_epub/reader/dictionary.dart';
import 'package:novel_to_epub/reader/full_dictionary.dart';

Future<ByteData> _wordNet() async {
  final bytes = await File(Dictionary.wordNetAsset).readAsBytes();
  return ByteData.sublistView(bytes);
}

/// A dictionary file as tools/build_wiktionary_dictionary.py writes it,
/// [perBlock] words to a block. Each line is "word\tpos\tgloss\texample\tlemma".
Uint8List mldict(Map<String, List<String>> words, {int perBlock = 2}) {
  final keys = words.keys.toList()..sort();
  final blocks = <(String, List<int>)>[];
  for (var i = 0; i < keys.length; i += perBlock) {
    final text = StringBuffer();
    for (final k in keys.skip(i).take(perBlock)) {
      for (final line in words[k]!) {
        text.write('$k\t$line\n');
      }
    }
    blocks.add((keys[i], gzip.encode(utf8.encode(text.toString()))));
  }
  final index = StringBuffer();
  var offset = 0;
  for (final (first, data) in blocks) {
    index.write('$first\t$offset\t${data.length}\n');
    offset += data.length;
  }
  final gzIndex = gzip.encode(utf8.encode(index.toString()));
  final head = ByteData(20);
  final total = 20 + gzIndex.length + offset;
  head.setUint64(8, total, Endian.little);
  head.setUint32(16, gzIndex.length, Endian.little);
  final out = BytesBuilder()
    ..add(head.buffer.asUint8List())
    ..add(gzIndex);
  for (final (_, data) in blocks) {
    out.add(data);
  }
  final bytes = out.toBytes();
  bytes.setRange(0, 8, ascii.encode('MLDICT1\n'));
  return bytes;
}

final sample = mldict({
  'ran': [
    'ran\tverb\tsimple past of run\t\trun',
    'RAN\tname\tInitialism of Royal Australian Navy\t\tRoyal Australian Navy',
  ],
  'run': [
    'run\tverb\tTo move swiftly on foot.\tHe ran to the store.\t',
    'run\tnoun\tAct or instance of running.\t\t',
  ],
  'polish': [
    'Polish\tadj\tOf or from Poland.\t\t',
    'polish\tverb\tTo make shiny by rubbing.\t\t',
  ],
  'lantern': ['lantern\tnoun\tA case for a light.\t\t'],
  'zany': ['zany\tadj\tSilly.\t\t'],
});

/// A dictionary that can't reach Wiktionary, so WordNet answers.
Dictionary _offline() => Dictionary(
  client: MockClient((_) async => throw const SocketException('offline')),
  wordNet: _wordNet,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('picks the word out of a selection', () {
    expect(Dictionary.lookupText('“Hello,”'), 'Hello');
    expect(Dictionary.lookupText(' wizard’s '), "wizard's");
    expect(Dictionary.lookupText('give up', words: 1), isNull);
    expect(Dictionary.lookupText('give up'), 'give up');
    expect(Dictionary.lookupText('chapter 7'), isNull);
    expect(Dictionary.lookupText('...'), isNull);
    expect(Dictionary.lookupText('Ångström'), 'Ångström');
  });

  test('reads Wiktionary definitions without sub-senses or markup', () {
    final body = File('test/fixtures/wiktionary_running.json')
        .readAsStringSync();
    final d = Dictionary.parseWiktionary('running', body, 'en')!;
    expect(d.offline, isFalse);
    expect(d.meanings.map((m) => m.partOfSpeech), contains('adjective'));
    final adjective = d.meanings.firstWhere(
      (m) => m.partOfSpeech == 'adjective',
    );
    expect(adjective.senses.first.definition, 'Moving or advancing at a run.');
    for (final m in d.meanings) {
      for (final s in m.senses) {
        expect(s.definition, isNot(contains('<')));
        expect(s.definition, isNotEmpty);
      }
    }
    expect(Dictionary.parseWiktionary('running', body, 'fr'), isNull);
  });

  test('asks Wiktionary, lowercase first', () async {
    final asked = <String>[];
    final dictionary = Dictionary(
      client: MockClient((request) async {
        asked.add(request.url.path.split('/').last);
        if (request.url.path.endsWith('/lantern')) {
          return http.Response(
            '{"en":[{"partOfSpeech":"Noun","definitions":'
            '[{"definition":"A case for a <b>light</b>."}]}]}',
            200,
          );
        }
        return http.Response('{}', 404);
      }),
      // Nothing on the device knows it.
      wordNet: () async => throw StateError('none'),
    );
    final d = (await dictionary.define('Lantern'))!;
    expect(asked, ['lantern']);
    expect(d.meanings.single.partOfSpeech, 'noun');
    expect(d.meanings.single.senses.single.definition, 'A case for a light.');
  });

  group('offline (WordNet)', () {
    test('defines a word with examples', () async {
      final d = (await _offline().define('lantern'))!;
      expect(d.offline, isTrue);
      expect(d.meanings.first.partOfSpeech, 'noun');
      expect(d.meanings.first.senses.first.definition, contains('light'));
    });

    test('finds dictionary forms of inflected words', () async {
      final dictionary = _offline();
      Future<String?> lemma(String word, String pos) async {
        final d = await dictionary.define(word);
        final m = d?.meanings.where((m) => m.partOfSpeech == pos);
        return m == null || m.isEmpty ? null : (m.first.lemma ?? word);
      }

      expect(await lemma('ran', 'verb'), 'run');
      expect(await lemma('running', 'verb'), 'run');
      expect(await lemma('cities', 'noun'), 'city');
      expect(await lemma('stopped', 'verb'), 'stop');
      expect(await lemma('redder', 'adjective'), 'red');
      expect(await lemma('Swords', 'noun'), 'sword');
    });

    test('knows nothing of made-up words or other languages', () async {
      final dictionary = _offline();
      expect(await dictionary.define('qzxvbnm'), isNull);
      expect(await dictionary.define('lantern', language: 'fr'), isNull);
    });
  });

  test('asks no one online for a word the device knows', () async {
    var asked = 0;
    final dictionary = Dictionary(
      client: MockClient((_) async {
        asked++;
        return http.Response('{}', 404);
      }),
      wordNet: _wordNet,
    );
    final d = (await dictionary.define('lantern'))!;
    expect(d.source, DictionarySource.builtIn);
    expect(asked, 0);
    // Words it doesn't know are still looked up online.
    expect(await dictionary.define('qzxvbnm'), isNull);
    expect(asked, greaterThan(0));
  });

  group('full dictionary', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('moonleaf-dict'));
    tearDown(() => root.deleteSync(recursive: true));

    FullDictionaryStore installed() {
      File('${root.path}/dictionary/$fullDictionaryFile')
        ..createSync(recursive: true)
        ..writeAsBytesSync(sample);
      return FullDictionaryStore(root: () async => root);
    }

    Dictionary using(FullDictionaryStore full) => Dictionary(
      client: MockClient((_) async => throw const SocketException('offline')),
      wordNet: _wordNet,
      full: full,
    );

    test('finds words in any block', () async {
      final store = installed();
      await store.check();
      expect(store.status, DictionaryStatus.ready);
      for (final w in ['lantern', 'polish', 'ran', 'run', 'zany']) {
        expect(await store.lookup(w), isNotEmpty, reason: w);
      }
      expect(await store.lookup('aardvark'), isEmpty);
      expect(await store.lookup('rum'), isEmpty);
      expect(await store.lookup('zzz'), isEmpty);
    });

    test('is used before WordNet, with the meanings of forms', () async {
      final d = (await using(installed()).define('ran'))!;
      expect(d.source, DictionarySource.full);
      expect(d.meanings.first.senses.single.definition, 'simple past of run');
      final run = d.meanings.where((m) => m.lemma == 'run');
      // Right after the word's own meaning, before RAN.
      expect(d.meanings[1].lemma, 'run');
      expect(run.map((m) => m.partOfSpeech), ['verb', 'noun']);
      expect(run.first.senses.single.example, 'He ran to the store.');
      expect(d.meanings.map((m) => m.partOfSpeech), contains('proper noun'));
      expect(d.meanings.any((m) => m.lemma == 'Royal Australian Navy'), false);
    });

    test('puts the word as written first', () async {
      final dictionary = using(installed());
      final lower = (await dictionary.define('polish'))!;
      expect(lower.meanings.first.partOfSpeech, 'verb');
      expect(lower.meanings.last.lemma, 'Polish');
      final upper = (await dictionary.define('Polish'))!;
      expect(upper.meanings.first.partOfSpeech, 'adjective');
    });

    test('falls back to WordNet for words it lacks', () async {
      final d = (await using(installed()).define('cities'))!;
      expect(d.source, DictionarySource.builtIn);
    });

    test('downloads, and refuses a cut-off download', () async {
      var body = sample.sublist(0, sample.length - 10);
      final store = FullDictionaryStore(
        root: () async => root,
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(Stream.value(body), 200),
        ),
      );
      await store.check();
      expect(store.available, isTrue);
      expect(store.status, DictionaryStatus.missing);
      await store.download();
      expect(store.status, DictionaryStatus.failed);
      expect(root.listSync(recursive: true).whereType<File>(), isEmpty);

      body = sample;
      await store.download();
      expect(store.status, DictionaryStatus.ready);
      expect((await store.lookup('zany'))!.single.gloss, 'Silly.');

      await store.remove();
      expect(store.status, DictionaryStatus.missing);
      expect(await store.lookup('zany'), isNull);
    });
  });
}
