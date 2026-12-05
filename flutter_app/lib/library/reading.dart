import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/epub_writer.dart';
import '../data/novel_service.dart';
import '../reader/book_files.dart';
import '../reader/epub_document.dart';
import '../reader/reader_screen.dart';
import '../reader/reader_settings.dart';
import '../reader/reader_snapshot.dart';
import 'book_fingerprint.dart';
import 'chapter_store.dart';
import 'downloads.dart';
import 'library_store.dart';

export 'book_fingerprint.dart' show bookFingerprint;

bool ereaderAppearance(LibraryStore store) =>
    store.appearance == AppAppearance.ereaderLight ||
    store.appearance == AppAppearance.ereaderDark;

void _say(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// The book open in the reader, kept until the reader is closed, so the app
/// can reopen it if it was closed mid-read.
const _readingKey = 'moonleaf_reading_now';

/// The book the app is about to reopen. Until the reader is on screen, the
/// app shows that book's last page over everything (see [ReaderPlaceholder]),
/// so a relaunch goes straight from the splash screen to the page.
final reopening = ValueNotifier<String?>(null);

/// Run before the first frame: finds the book that was open when the app
/// closed and loads its last page, so the first frame can show it.
Future<void> prepareResume() async {
  if (!persistentBooks) return;
  try {
    final id = (await SharedPreferences.getInstance()).getString(_readingKey);
    if (id == null) return;
    await ReaderPlaceholder.prepare(id);
    reopening.value = id;
  } catch (_) {}
}

/// Reopens the book that was open in the reader when the app last closed.
Future<void> resumeReading(
  BuildContext context,
  LibraryStore store, {
  DownloadManager? downloads,
  @visibleForTesting Future<void> Function(LibraryNovel novel)? open,
}) async {
  void shown() => reopening.value = null;
  // Books don't outlive the browser tab on the web.
  if (!persistentBooks) return shown();
  final String? id;
  try {
    id = (await SharedPreferences.getInstance()).getString(_readingKey);
  } catch (_) {
    return shown();
  }
  final novel = id == null ? null : store.find(id);
  if (novel?.epub == null || !context.mounted) return shown();
  if (open != null) {
    shown();
    return open(novel!);
  }
  try {
    await readNovel(
      context,
      store,
      novel!,
      downloads: downloads,
      instant: true,
      onShown: shown,
    );
  } finally {
    shown();
  }
}

@visibleForTesting
Future<void> setReadingNow(String? id) => _setReading(id);

Future<void> _setReading(String? id) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (id == null) {
      await prefs.remove(_readingKey);
    } else {
      await prefs.setString(_readingKey, id);
    }
  } catch (_) {}
}

// The index and reader can request the same large document concurrently.
({String path, int size, DateTime modified})? _lastFile;
Future<EpubDocument>? _fileDocument;

Future<EpubDocument?> _readDocument(String bookId, String key) async {
  if (persistentBooks) {
    final location = await bookLocation(key);
    if (location == null) return null;
    if (location == _lastFile) return _fileDocument!;
    final parse = compute(EpubDocument.parseFile, location.path);
    _lastFile = location;
    _fileDocument = parse;
    try {
      return await parse;
    } catch (_) {
      if (_fileDocument == parse) {
        _lastFile = null;
        _fileDocument = null;
      }
      rethrow;
    }
  }
  final bytes = await readBook(key);
  return bytes == null ? null : await parseEpubCached(bookId, bytes);
}

/// Opens a library book in the reader and keeps its progress in the library.
Future<void> readNovel(
  BuildContext context,
  LibraryStore store,
  LibraryNovel novel, {
  int? chapter,
  int? offset,
  DownloadManager? downloads,
  bool instant = false,
  VoidCallback? onShown,
}) async {
  final key = novel.readingFile;
  if (key == null) return;
  // Saved while the book opens, rather than before.
  unawaited(store.opened(novel.url, reading: true).catchError((Object _) {}));
  // While the book downloads, the reader shows chapters as they arrive.
  final downloading = ValueNotifier(false);
  void sync() =>
      downloading.value = downloads?.statusOf(novel.url)?.active ?? false;
  sync();
  downloads?.addListener(sync);
  unawaited(_setReading(novel.url));
  try {
    await openReader(
      context,
      bookId: novel.url,
      loadDocument: () => _readDocument(novel.url, key),
      instant: instant,
      onShown: onShown,
      missing: persistentBooks
          ? 'This book is missing from the device. Create the EPUB again to read it.'
          : 'Books are kept only until the browser tab closes. Create the EPUB again to read it.',
      ereaderApp: ereaderAppearance(store),
      chapter: chapter,
      offset: offset,
      documentUpdates: bookSaved.stream
          .where((saved) => saved == novel.epub)
          .map(
            (_) =>
                () => _readDocument(
                  novel.url,
                  store.find(novel.url)?.readingFile ?? key,
                ),
          ),
      downloading: downloading,
      onProgress: (p) {
        if ((p - (store.find(novel.url)?.progress ?? -1)).abs() > .0005) {
          store.setProgress(novel.url, p).catchError((Object _) {});
        }
      },
    );
  } finally {
    // Closed on purpose: the next launch starts in the library.
    await _setReading(null);
    downloads?.removeListener(sync);
    downloading.dispose();
  }
}

/// Books saved while the app runs, by storage key, so an open reader can
/// show chapters as they download.
final bookSaved = StreamController<String>.broadcast();

/// Saves a freshly created EPUB with its novel so it can be read in the app.
///
/// [since] is the chapter count before this download, so partial saves of a
/// downloading book aren't counted as new chapters. With [startAt], a book
/// that hasn't been opened yet starts at that chapter's link, as if the
/// chapters before it were read.
Future<LibraryNovel?> keepEpub(
  LibraryStore store,
  String url,
  BookMetadata metadata,
  List<int> bytes, {
  int? chapters,
  int? since,
  String? startAt,
}) async {
  final canonical = LibraryStore.canonical(url);
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final key = await saveBook(
    'web-${bookFingerprint(canonical.codeUnits)}',
    data,
  );
  _chapters.remove(key);
  // Before the library tells pages about the new version.
  await followChapters(canonical, data, startAt);
  await store.attachEpub(
    canonical,
    key,
    metadata,
    chapters: chapters,
    since: since,
  );
  bookSaved.add(key);
  return store.find(canonical);
}

/// Keeps the saved place, bookmarks and highlights on the same chapters
/// when chapters were added before them.
@visibleForTesting
Future<void> followChapters(String id, Uint8List bytes, String? startAt) async {
  try {
    final doc = await parseEpub(bytes);
    final paths = [for (final c in doc.chapters) c.path];
    final state = await BookState.load(id);
    final fresh = state.untouched && state.spine.isEmpty;
    var changed = state.follow(paths);
    if (fresh && startAt != null) {
      final file = '${chapterFileId(Uri.parse(startAt))}.xhtml';
      final at = paths.indexWhere((p) => p.endsWith(file));
      if (at >= 0) {
        state
          ..chapter = at
          ..offset = 0;
        changed = true;
      }
    }
    if (changed) await state.save();
  } catch (_) {}
}

/// Lets the reader pick any EPUB on the device, adds it to the library and
/// opens it.
Future<void> importEpub(BuildContext context, LibraryStore store) async {
  final PlatformFile? file;
  try {
    file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['epub'],
    );
    if (file == null) return;
  } catch (_) {
    if (context.mounted) _say(context, 'That file could not be opened.');
    return;
  }
  final path = persistentBooks ? file.path : null;
  Uint8List? bytes;
  final EpubDocument doc;
  final String fingerprint;
  try {
    if (path != null) {
      fingerprint = await compute(fileFingerprint, path);
      doc = await compute(EpubDocument.parseFile, path);
    } else {
      bytes = await file.readAsBytes();
      fingerprint = bookFingerprint(bytes);
      doc = await parseEpub(bytes);
    }
  } catch (error) {
    if (context.mounted) {
      _say(
        context,
        error is FormatException
            ? error.message
            : 'This EPUB could not be read.',
      );
    }
    return;
  }
  final id = 'epub:$fingerprint';
  try {
    final existing = store.find(id);
    if (existing == null) {
      final key = path == null
          ? await saveBook(id, bytes!)
          : await copyBook(id, path);
      String? cover;
      final art = doc.cover;
      if (art != null && art.length < 12 << 20) {
        cover = await saveBook(id, art, ext: 'cover');
      }
      await store.addLocal(
        LibraryNovel(
          url: id,
          title: doc.title,
          author: doc.author,
          firstChapter: '',
          addedAt: DateTime.now(),
          shelf: 'Reading',
          epub: key,
          coverFile: cover,
        ),
      );
    }
  } catch (_) {
    if (context.mounted) {
      _say(context, 'Could not save this book on your device.');
    }
    return;
  }
  final novel = store.find(id);
  if (novel != null && context.mounted) await readNovel(context, store, novel);
}

final _chapters = <String, Future<List<TocEntry>>>{};

/// The contents of a novel's kept EPUB, parsed once and cached.
Future<List<TocEntry>> loadChapters(LibraryNovel novel) {
  final key = novel.readingFile;
  if (key == null) return Future.value(const []);
  return _chapters.putIfAbsent(key, () async {
    try {
      final document = await _readDocument(novel.url, key);
      if (document == null) throw StateError('Book is missing');
      return document.toc;
    } catch (_) {
      // Don't cache failures, so the next visit tries again.
      _chapters.remove(key);
      rethrow;
    }
  });
}

/// Saves the kept EPUB where the person chooses, for other reading apps.
Future<void> exportEpub(BuildContext context, LibraryNovel novel) async {
  final key = novel.readingFile;
  final location = key == null ? null : await bookLocation(key);
  final bytes = key == null || location != null ? null : await readBook(key);
  if (!context.mounted) return;
  if (bytes == null && location == null) {
    _say(context, 'Download the book first.');
    return;
  }
  try {
    final path = await FileSaver.instance.saveAs(
      name: novel.title.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_'),
      bytes: bytes,
      filePath: location?.path,
      fileExtension: 'epub',
      mimeType: MimeType.custom,
      customMimeType: 'application/epub+zip',
    );
    if (path != null && context.mounted) _say(context, 'EPUB saved.');
  } catch (_) {
    if (context.mounted) _say(context, 'Could not save the EPUB file.');
  }
}

/// Deletes the app's copy of a book and its reading state.
Future<void> forgetBook(LibraryNovel novel) async {
  try {
    if (novel.epub != null) {
      _chapters.remove(novel.epub);
      await deleteBook(novel.epub!);
    }
    if (novel.audioFile != null) await deleteBook(novel.audioFile!);
    if (novel.coverFile != null) await deleteBook(novel.coverFile!);
    await deleteData(chapterFolder(novel.url));
    await BookState.forget(novel.url);
  } catch (_) {}
}
