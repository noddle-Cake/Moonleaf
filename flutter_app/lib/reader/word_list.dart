import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A word saved from the dictionary to learn.
class SavedWord {
  SavedWord({
    required this.word,
    this.language = 'en',
    this.book,
    DateTime? added,
    this.known = false,
    this.reviews = 0,
  }) : added = added ?? DateTime.now();

  factory SavedWord.fromJson(Map<String, dynamic> d) => SavedWord(
    word: d['word'] as String,
    language: d['language'] as String? ?? 'en',
    book: d['book'] as String?,
    added: DateTime.tryParse(d['added'] as String? ?? ''),
    known: d['known'] as bool? ?? false,
    reviews: d['reviews'] as int? ?? 0,
  );

  final String word, language;

  /// The book it was looked up in.
  final String? book;
  final DateTime added;

  /// Marked as learned; kept, but out of the review.
  bool known;

  /// Times reviewed.
  int reviews;

  Map<String, dynamic> toJson() => {
    'word': word,
    'language': language,
    if (book != null) 'book': book,
    'added': added.toIso8601String(),
    'known': known,
    'reviews': reviews,
  };
}

/// The words the reader has saved to learn, newest first.
class WordList extends ChangeNotifier {
  WordList._();

  static WordList instance = WordList._();

  /// A fresh, empty list for tests.
  @visibleForTesting
  factory WordList.forTest() => WordList._();

  static const _key = 'moonleaf_saved_words';

  final _words = <SavedWord>[];
  Future<void>? _loaded;

  List<SavedWord> get words => List.unmodifiable(_words);
  List<SavedWord> get learning => _words.where((w) => !w.known).toList();
  List<SavedWord> get known => _words.where((w) => w.known).toList();

  static String _id(String word) => word.trim().toLowerCase();

  Future<void> load() => _loaded ??= () async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null) {
        _words
          ..clear()
          ..addAll([
            for (final w in jsonDecode(raw) as List)
              SavedWord.fromJson(Map<String, dynamic>.from(w as Map)),
          ]);
      }
    } catch (_) {
      // Unreadable: start empty rather than fail the dictionary.
    }
    notifyListeners();
  }();

  SavedWord? find(String word) {
    final id = _id(word);
    for (final w in _words) {
      if (_id(w.word) == id) return w;
    }
    return null;
  }

  bool contains(String word) => find(word) != null;

  Future<void> add(String word, {String language = 'en', String? book}) async {
    await load();
    if (contains(word)) return;
    _words.insert(0, SavedWord(word: word, language: language, book: book));
    await _save();
  }

  Future<void> remove(String word) async {
    await load();
    final id = _id(word);
    _words.removeWhere((w) => _id(w.word) == id);
    await _save();
  }

  /// Marks [word] as learned, or puts it back in the review.
  Future<void> setKnown(String word, bool known) async {
    await load();
    final w = find(word);
    if (w == null) return;
    w.known = known;
    await _save();
  }

  /// Records a review: [knew] moves the word to the known list.
  Future<void> reviewed(String word, {required bool knew}) async {
    await load();
    final w = find(word);
    if (w == null) return;
    w.reviews++;
    if (knew) w.known = true;
    await _save();
  }

  Future<void> _save() async {
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode([for (final w in _words) w.toJson()]),
      );
    } catch (_) {}
  }
}
