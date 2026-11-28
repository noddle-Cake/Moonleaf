import 'package:flutter/foundation.dart';

/// The web app has only the built-in dictionary.
const fullDictionarySupported = false;
const fullDictionarySize = 0;
const fullDictionaryFile = '';

typedef DictionaryRow = ({
  String word,
  String pos,
  String gloss,
  String example,
  String lemma,
});

enum DictionaryStatus { missing, downloading, ready, failed }

class FullDictionaryStore extends ChangeNotifier {
  // Same parameters as the native version, which tests use.
  FullDictionaryStore({Object? client, Object? root, String url = ''});
  static FullDictionaryStore instance = FullDictionaryStore();
  DictionaryStatus status = DictionaryStatus.missing;
  bool available = false;
  double progress = 0;
  String? error;
  Future<void> check() async {}
  Future<void> download() async {}
  void cancel() {}
  Future<void> remove() async {}
  Future<List<DictionaryRow>?> lookup(String key) async => null;
}
