import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// The full dictionary can be downloaded where there's a file system.
const fullDictionarySupported = true;

/// Built by tools/build_wiktionary_dictionary.py and attached to the
/// repository's "dictionary-v1" release.
const fullDictionaryFile = 'moonleaf-en-dictionary-v1.mldict';
const fullDictionaryUrl =
    'https://github.com/noddle-Cake/Moonleaf/releases/download/dictionary-v1/'
    '$fullDictionaryFile';

/// The download, in MB, as shown before downloading.
const fullDictionarySize = 41;

/// One line of the full dictionary: an entry's word as written, its part of
/// speech, one meaning, an example (or ''), and the word it's a form of
/// (or '').
typedef DictionaryRow = ({
  String word,
  String pos,
  String gloss,
  String example,
  String lemma,
});

enum DictionaryStatus { missing, downloading, ready, failed }

/// Downloads, opens and removes the full (Wiktionary) dictionary.
class FullDictionaryStore extends ChangeNotifier {
  FullDictionaryStore({
    http.Client? client,
    Future<Directory> Function()? root,
    this.url = fullDictionaryUrl,
  }) : _client = client ?? http.Client(),
       _root = root ?? getApplicationSupportDirectory;

  static FullDictionaryStore instance = FullDictionaryStore();

  final http.Client _client;
  final Future<Directory> Function() _root;
  final String url;
  DictionaryStatus status = DictionaryStatus.missing;

  /// Whether this device has somewhere to keep the dictionary (false in
  /// tests without app storage).
  bool available = false;

  /// Download progress from 0 to 1.
  double progress = 0;
  String? error;
  bool _cancelled = false;
  Future<void>? _checked;
  Future<_MlDict?>? _open;

  Future<File> get _file async =>
      File('${(await _root()).path}/dictionary/$fullDictionaryFile');

  /// Finds out whether the dictionary is installed.
  Future<void> check() => _checked ??= () async {
    try {
      final file = await _file;
      available = true;
      if (file.existsSync() && status == DictionaryStatus.missing) {
        _set(DictionaryStatus.ready);
      }
    } catch (_) {
      // No app storage: the dictionary can't be downloaded here.
    }
    notifyListeners();
  }();

  void _set(DictionaryStatus s, {String? message}) {
    status = s;
    error = message;
    notifyListeners();
  }

  Future<void> download() async {
    if (status == DictionaryStatus.downloading) return;
    _cancelled = false;
    progress = 0;
    _set(DictionaryStatus.downloading);
    File? part;
    try {
      final file = await _file;
      await file.parent.create(recursive: true);
      part = File('${file.path}.part');
      final response = await _client.send(http.Request('GET', Uri.parse(url)));
      if (response.statusCode != 200) {
        throw HttpException('Download failed (${response.statusCode})');
      }
      final total =
          response.contentLength ?? math.max(fullDictionarySize, 1) * 1048576;
      final sink = part.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.stream) {
          if (_cancelled) throw const _Cancelled();
          sink.add(chunk);
          received += chunk.length;
          final p = (received / total).clamp(0.0, 1.0);
          if (p - progress >= .005) {
            progress = p;
            notifyListeners();
          }
        }
      } finally {
        await sink.close();
      }
      // A cut-off download fails here rather than at the first lookup.
      await (await _MlDict.open(part.path)).close();
      await _close();
      await part.rename(file.path);
      _set(DictionaryStatus.ready);
    } on _Cancelled {
      _set(DictionaryStatus.missing);
    } catch (e) {
      _set(
        DictionaryStatus.failed,
        message: e is SocketException || e is http.ClientException
            ? 'Couldn’t download the dictionary. Check your internet '
                  'connection.'
            : 'Couldn’t download the dictionary. Please try again.',
      );
    } finally {
      if (part != null && part.existsSync()) await part.delete();
    }
  }

  void cancel() => _cancelled = true;

  Future<void> remove() async {
    await _close();
    final file = await _file;
    if (file.existsSync()) await file.delete();
    _set(DictionaryStatus.missing);
  }

  Future<void> _close() async {
    final open = _open;
    _open = null;
    try {
      await (await open)?.close();
    } catch (_) {}
  }

  /// Everything the dictionary has under [key] (a lowercase word), or null
  /// if it isn't installed.
  Future<List<DictionaryRow>?> lookup(String key) async {
    await check();
    if (status != DictionaryStatus.ready) return null;
    try {
      final dict = await (_open ??= _openFile());
      return await dict?.lookup(key);
    } catch (_) {
      _open = null;
      return null;
    }
  }

  Future<_MlDict?> _openFile() async {
    try {
      return await _MlDict.open((await _file).path);
    } catch (_) {
      // Damaged: offer the download again.
      _open = null;
      _set(DictionaryStatus.missing);
      return null;
    }
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}

/// A dictionary file in the format written by
/// tools/build_wiktionary_dictionary.py.
class _MlDict {
  _MlDict(this._file, this._data, this._keys, this._offsets, this._lengths);

  final RandomAccessFile _file;

  /// Where the first block starts.
  final int _data;

  /// Each block's first key, in order.
  final List<String> _keys;
  final List<int> _offsets, _lengths;
  final _blocks = <int, Future<String>>{};

  static const _magic = 'MLDICT1\n';

  static Future<_MlDict> open(String path) async {
    final file = await File(path).open();
    try {
      final head = await file.read(20);
      if (head.length < 20 || ascii.decode(head.sublist(0, 8)) != _magic) {
        throw const FormatException('Not a Moonleaf dictionary');
      }
      final view = ByteData.sublistView(head);
      final total = view.getUint64(8, Endian.little);
      final indexLength = view.getUint32(16, Endian.little);
      if (await file.length() != total) {
        throw const FormatException('The dictionary is incomplete');
      }
      final index = utf8.decode(gzip.decode(await file.read(indexLength)));
      final keys = <String>[];
      final offsets = <int>[], lengths = <int>[];
      for (final line in const LineSplitter().convert(index)) {
        final parts = line.split('\t');
        if (parts.length != 3) continue;
        keys.add(parts[0]);
        offsets.add(int.parse(parts[1]));
        lengths.add(int.parse(parts[2]));
      }
      if (keys.isEmpty) throw const FormatException('Empty dictionary');
      return _MlDict(file, 20 + indexLength, keys, offsets, lengths);
    } catch (_) {
      await file.close();
      rethrow;
    }
  }

  Future<List<DictionaryRow>> lookup(String key) async {
    // The last block starting at or before the key.
    var lo = 0, hi = _keys.length - 1, at = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (_keys[mid].compareTo(key) <= 0) {
        at = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (at < 0) return const [];
    final text = await _block(at);
    final rows = <DictionaryRow>[];
    final prefix = '$key\t';
    // Lines are sorted, so the key's lines are together.
    var start = text.startsWith(prefix) ? 0 : text.indexOf('\n$prefix');
    if (start < 0) return const [];
    if (start > 0) start++;
    while (start < text.length && text.startsWith(prefix, start)) {
      var end = text.indexOf('\n', start);
      if (end < 0) end = text.length;
      final p = text.substring(start, end).split('\t');
      if (p.length >= 6) {
        rows.add((
          word: p[1],
          pos: p[2],
          gloss: p[3],
          example: p[4],
          lemma: p[5],
        ));
      }
      start = end + 1;
    }
    return rows;
  }

  /// A block's text; the last few are kept, as lookups tend to repeat.
  Future<String> _block(int i) {
    final cached = _blocks.remove(i);
    if (cached != null) return _blocks[i] = cached;
    if (_blocks.length >= 6) _blocks.remove(_blocks.keys.first);
    return _blocks[i] = _read(i);
  }

  // Reads are queued: a RandomAccessFile does one thing at a time.
  Future<void> _queue = Future.value();

  Future<String> _read(int i) {
    final done = _queue.then((_) async {
      await _file.setPosition(_data + _offsets[i]);
      final bytes = await _file.read(_lengths[i]);
      return utf8.decode(gzip.decode(bytes));
    });
    _queue = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  Future<void> close() async {
    await _queue;
    await _file.close();
  }
}
