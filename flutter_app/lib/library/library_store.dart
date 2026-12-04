import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/novel_service.dart';
import '../data/site_extractors.dart';

enum AppAppearance { system, light, dark, ereaderLight, ereaderDark }

const shelves = ['Plan to read', 'Reading', 'Completed'];

class LibraryNovel {
  const LibraryNovel({
    required this.url,
    required this.title,
    required this.author,
    required this.firstChapter,
    required this.addedAt,
    this.coverUrl,
    this.description,
    this.shelf = 'Plan to read',
    this.shelfByHand = false,
    this.openedAt,
    this.epub,
    this.audioFile,
    this.recordedChapters,
    this.coverFile,
    this.progress,
    this.chapterCount,
    this.newChapters = 0,
    this.updatedAt,
  });
  final String url, title, author, firstChapter, shelf;

  /// Whether the reader chose [shelf]. Otherwise the shelf follows reading:
  /// see [autoShelf].
  final bool shelfByHand;
  final String? coverUrl, description;
  final DateTime addedAt;
  final DateTime? openedAt;

  /// Key of the EPUB stored in the app for the in-app reader.
  final String? epub;
  final String? audioFile;
  final int? recordedChapters;
  bool get recordingOutdated =>
      audioFile != null &&
      recordedChapters != null &&
      chapterCount != recordedChapters;
  String? get readingFile => recordingOutdated ? epub : audioFile ?? epub;

  /// Key of a cover image stored in the app (imported EPUBs).
  final String? coverFile;

  /// Reading progress from 0 to 1, once the book has been opened.
  final double? progress;

  /// Chapters in the kept book, and how many the last update added.
  final int? chapterCount;
  final int newChapters;

  /// When the kept book was last downloaded or updated.
  final DateTime? updatedAt;

  /// Imported EPUB files use `epub:` identifiers instead of web addresses.
  bool get isLocal => url.startsWith('epub:');
  String get source {
    if (isLocal) return 'EPUB file';
    try {
      return extractorFor(Uri.parse(url)).name;
    } catch (_) {
      return Uri.tryParse(url)?.host ?? 'Web';
    }
  }

  BookMetadata get metadata => BookMetadata(
    title: title,
    author: author,
    firstChapter: firstChapter,
    coverUrl: coverUrl,
    description: description,
  );

  /// The shelf reading puts a book on: Plan to read until it is opened in
  /// the reader (which gives it a [progress]), Reading after that, and
  /// Completed once it is read to the end.
  String get autoShelf {
    final read = progress;
    if (read == null) return 'Plan to read';
    return read >= .999 ? 'Completed' : 'Reading';
  }

  /// This book on the shelf reading puts it on, unless it was set by hand.
  LibraryNovel get shelved =>
      shelfByHand || shelf == autoShelf ? this : copyWith(shelf: autoShelf);

  LibraryNovel copyWith({
    String? shelf,
    bool? shelfByHand,
    DateTime? openedAt,
    String? epub,
    String? audioFile,
    int? recordedChapters,
    bool clearAudio = false,
    double? progress,
    int? chapterCount,
    int? newChapters,
    DateTime? updatedAt,
  }) => LibraryNovel(
    url: url,
    title: title,
    author: author,
    firstChapter: firstChapter,
    addedAt: addedAt,
    coverUrl: coverUrl,
    description: description,
    shelf: shelf ?? this.shelf,
    shelfByHand: shelfByHand ?? this.shelfByHand,
    openedAt: openedAt ?? this.openedAt,
    epub: epub ?? this.epub,
    audioFile: clearAudio ? null : audioFile ?? this.audioFile,
    recordedChapters: clearAudio
        ? null
        : recordedChapters ?? this.recordedChapters,
    coverFile: coverFile,
    progress: progress ?? this.progress,
    chapterCount: chapterCount ?? this.chapterCount,
    newChapters: newChapters ?? this.newChapters,
    updatedAt: updatedAt ?? this.updatedAt,
  );
  Map<String, dynamic> toJson() => {
    'url': url,
    'title': title,
    'author': author,
    'firstChapter': firstChapter,
    'addedAt': addedAt.toIso8601String(),
    'coverUrl': coverUrl,
    'description': description,
    'shelf': shelf,
    if (shelfByHand) 'shelfByHand': true,
    'openedAt': openedAt?.toIso8601String(),
    'epub': epub,
    if (audioFile != null) 'audioFile': audioFile,
    if (recordedChapters != null) 'recordedChapters': recordedChapters,
    'coverFile': coverFile,
    'progress': progress,
    'chapterCount': chapterCount,
    'newChapters': newChapters,
    'updatedAt': updatedAt?.toIso8601String(),
  };
  factory LibraryNovel.fromJson(Map<String, dynamic> value) => LibraryNovel(
    url: value['url'] as String,
    title: value['title'] as String,
    author: value['author'] as String,
    firstChapter: value['firstChapter'] as String,
    addedAt: DateTime.parse(value['addedAt'] as String),
    coverUrl: value['coverUrl'] as String?,
    description: value['description'] as String?,
    shelf: value['shelf'] as String? ?? shelves.first,
    shelfByHand: value['shelfByHand'] as bool? ?? false,
    openedAt: value['openedAt'] == null
        ? null
        : DateTime.parse(value['openedAt'] as String),
    epub: value['epub'] as String?,
    audioFile: value['audioFile'] as String?,
    recordedChapters: value['recordedChapters'] as int?,
    coverFile: value['coverFile'] as String?,
    progress: (value['progress'] as num?)?.toDouble(),
    chapterCount: value['chapterCount'] as int?,
    newChapters: value['newChapters'] as int? ?? 0,
    updatedAt: DateTime.tryParse(value['updatedAt'] as String? ?? ''),
  );
}

/// Small local UI library. Chapter contents and reader state will be separate.
class LibraryStore extends ChangeNotifier {
  LibraryStore({
    List<LibraryNovel> novels = const [],
    this.appearance = AppAppearance.system,
    this.grid = true,
    this.sortByTitle = false,
  }) : _novels = List.of(novels);
  // Keep the existing private storage key so renaming the app preserves user data.
  static const storageKey = 'chapter_verse_library_v1';
  List<LibraryNovel> _novels;
  List<LibraryNovel> get novels => List.unmodifiable(_novels);
  AppAppearance appearance;
  bool grid, sortByTitle;
  SharedPreferences? _preferences;
  Future<void> _queue = Future.value();

  static Future<LibraryStore> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    final data = raw == null
        ? <String, dynamic>{}
        : jsonDecode(raw) as Map<String, dynamic>;
    final store = LibraryStore(
      novels: (data['novels'] as List? ?? [])
          .map(
            (v) => LibraryNovel.fromJson(Map<String, dynamic>.from(v as Map)),
          )
          .toList(),
      appearance:
          AppAppearance.values
              .where((m) => m.name == data['theme'])
              .firstOrNull ??
          AppAppearance.system,
      grid: data['grid'] as bool? ?? true,
      sortByTitle: data['sortByTitle'] as bool? ?? false,
    );
    store._preferences = prefs;
    // Books read before shelves followed reading move to their shelf once.
    if (store._novels.any((n) => !identical(n.shelved, n))) {
      await store._change(() {}).catchError((Object _) {});
    }
    return store;
  }

  Future<void> _change(void Function() update) {
    final next = _queue.then((_) async {
      final previous = (_novels, appearance, grid, sortByTitle);
      _novels = List.of(_novels);
      update();
      _novels = [for (final n in _novels) n.shelved];
      try {
        final saved = await _preferences?.setString(
          storageKey,
          jsonEncode({
            'novels': _novels.map((n) => n.toJson()).toList(),
            'theme': appearance.name,
            'grid': grid,
            'sortByTitle': sortByTitle,
          }),
        );
        if (saved == false) {
          throw StateError('Could not save your library on this device.');
        }
      } catch (_) {
        _novels = previous.$1;
        appearance = previous.$2;
        grid = previous.$3;
        sortByTitle = previous.$4;
        rethrow;
      }
      notifyListeners();
    });
    _queue = next.catchError((Object _) {});
    return next;
  }

  static String canonical(String url) => url.startsWith('epub:')
      ? url
      : Uri.parse(url)
            .removeFragment()
            .replace(query: '')
            .toString()
            .replaceFirst(RegExp(r'\?*$'), '')
            .replaceFirst(RegExp(r'/+$'), '');

  LibraryNovel? find(String url) {
    final key = canonical(url);
    return _novels.where((n) => n.url == key).firstOrNull;
  }

  Future<void> add(String url, BookMetadata metadata) => _change(() {
    final canonical = LibraryStore.canonical(url);
    if (_novels.any((n) => n.url == canonical)) return;
    _novels.add(
      LibraryNovel(
        url: canonical,
        title: metadata.title.isEmpty ? 'Untitled novel' : metadata.title,
        author: metadata.author,
        firstChapter: metadata.firstChapter,
        addedAt: DateTime.now(),
        coverUrl: metadata.coverUrl,
        description: metadata.description,
      ),
    );
  });

  /// Adds an imported EPUB file, or refreshes it if it is already here.
  Future<void> addLocal(LibraryNovel novel) => _change(() {
    final index = _novels.indexWhere((n) => n.url == novel.url);
    if (index < 0) {
      _novels.add(novel);
    } else {
      _novels[index] = _novels[index].copyWith(epub: novel.epub);
    }
  });

  /// Keeps an app copy of a web novel's EPUB for the reader, adding the novel
  /// to the library first if needed.
  Future<void> attachEpub(
    String url,
    String key,
    BookMetadata metadata, {
    int? chapters,
    int? since,
  }) => _change(() {
    final canonical = LibraryStore.canonical(url);
    final index = _novels.indexWhere((n) => n.url == canonical);
    if (index < 0) {
      _novels.add(
        LibraryNovel(
          url: canonical,
          title: metadata.title.isEmpty ? 'Untitled novel' : metadata.title,
          author: metadata.author,
          firstChapter: metadata.firstChapter,
          addedAt: DateTime.now(),
          coverUrl: metadata.coverUrl,
          description: metadata.description,
          epub: key,
          chapterCount: chapters,
          updatedAt: DateTime.now(),
        ),
      );
    } else {
      final old = _novels[index];
      // While a book downloads, its partial versions aren't updates: count
      // from [since], the chapters it had before this download.
      final before = since ?? (old.epub == null ? null : old.chapterCount);
      // Only an update of an existing book that brought chapters counts:
      // a check that found nothing keeps the last real update.
      final grew = before != null && chapters != null && chapters > before;
      _novels[index] = old.copyWith(
        epub: key,
        chapterCount: chapters,
        newChapters: grew ? chapters - before : null,
        updatedAt: grew || old.updatedAt == null ? DateTime.now() : null,
      );
    }
  });

  Future<void> setRecording(String url, String? file) => _change(() {
    final index = _novels.indexWhere((n) => n.url == url);
    if (index < 0) throw StateError('Book was removed');
    _novels[index] = _novels[index].copyWith(
      audioFile: file,
      recordedChapters: _novels[index].chapterCount,
      clearAudio: file == null,
    );
  });

  Future<void> setProgress(String url, double progress) => _change(
    () => _novels = _novels
        .map(
          (n) =>
              n.url == url ? n.copyWith(progress: progress.clamp(0.0, 1.0)) : n,
        )
        .toList(),
  );

  Future<void> remove(String url) =>
      _change(() => _novels.removeWhere((n) => n.url == url));
  Future<void> setShelf(String url, String shelf) => _change(() {
    if (!shelves.contains(shelf)) throw ArgumentError('Unknown shelf');
    _novels = _novels
        .map(
          (n) => n.url == url ? n.copyWith(shelf: shelf, shelfByHand: true) : n,
        )
        .toList();
  });

  /// Notes that the book was opened: its Details, or with [reading] the
  /// book itself, which starts its progress.
  Future<void> opened(String url, {bool reading = false}) => _change(
    () => _novels = _novels
        .map(
          (n) => n.url == url
              ? n.copyWith(
                  openedAt: DateTime.now(),
                  progress: reading ? n.progress ?? 0 : null,
                )
              : n,
        )
        .toList(),
  );
  Future<void> setAppearance({
    AppAppearance? theme,
    bool? grid,
    bool? sortByTitle,
  }) => _change(() {
    appearance = theme ?? appearance;
    this.grid = grid ?? this.grid;
    this.sortByTitle = sortByTitle ?? this.sortByTitle;
  });
}
