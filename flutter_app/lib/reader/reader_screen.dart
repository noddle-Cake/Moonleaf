import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../platform/device.dart';
import '../platform/read_aloud_notification.dart';
import '../speech/speech.dart';
import '../speech/recorded_speech.dart';
import '../theme.dart';
import '../ui/components.dart';
import '../ui/tokens.dart';
import 'book_files.dart';
import 'definition_view.dart';
import 'dictionary.dart';
import 'epub_document.dart';
import 'read_aloud.dart';
import 'read_aloud_view.dart';
import 'reader_device.dart';
import 'reader_settings.dart';
import 'reader_snapshot.dart';
import 'typesetter.dart';

part 'reader_panels.dart';

typedef DocumentLoader = Future<EpubDocument?> Function();

/// Opens a book in the reader. The reader appears at once, showing the last
/// page read (or a skeleton page) while the book is read and parsed.
/// Returns false if it could not be opened (an error message has been shown).
///
/// [bytes] may be a future, so reading the file overlaps the page opening.
/// With [instant] the reader appears without a transition, as when the app
/// reopens the book it was closed on. [missing] is shown when [bytes]
/// completes with null.
Future<bool> openReader(
  BuildContext context, {
  required String bookId,
  FutureOr<Uint8List?> bytes,
  DocumentLoader? loadDocument,
  bool ereaderApp = false,
  void Function(double progress)? onProgress,
  int? chapter,
  int? offset,
  Stream<Uint8List>? updates,
  Stream<DocumentLoader>? documentUpdates,
  ValueListenable<bool>? downloading,
  bool instant = false,
  String missing = 'This book could not be found.',
  VoidCallback? onShown,
}) async {
  var opened = true;
  final messenger = ScaffoldMessenger.maybeOf(context);
  await ReaderPlaceholder.prepare(bookId, snapshot: chapter == null);
  if (!context.mounted) return false;
  // Reopening the book the app was closed on: the page fills the screen
  // straight away, as it did when the app closed.
  final hideBars = instant && (PageSnapshot.lastSettings?.fullscreen ?? false);
  if (hideBars) {
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
  }
  Widget loader(BuildContext _) => _ReaderLoader(
    loadDocument:
        loadDocument ??
        () async {
          final data = await bytes;
          return data == null ? null : parseEpubCached(bookId, data);
        },
    missing: missing,
    onFailed: (message) {
      opened = false;
      if (hideBars) {
        unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      }
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    },
    builder: (document, placeholder) => ReaderScreen(
      bookId: bookId,
      document: document,
      ereaderApp: ereaderApp,
      onProgress: onProgress,
      initialChapter: chapter,
      initialOffset: offset,
      updates: updates,
      documentUpdates: documentUpdates,
      downloading: downloading,
      placeholder: placeholder,
    ),
    // Opened at a chosen chapter, the saved page isn't the one coming up.
    placeholder: ReaderPlaceholder(
      bookId: bookId,
      ereaderApp: ereaderApp,
      useSnapshot: chapter == null,
    ),
  );
  final closed = Navigator.push(
    context,
    instant
        ? PageRouteBuilder<void>(
            pageBuilder: (context, _, _) => loader(context),
            transitionDuration: Duration.zero,
            reverseTransitionDuration: const Duration(milliseconds: 200),
            transitionsBuilder: (_, animation, _, child) =>
                FadeTransition(opacity: animation, child: child),
          )
        : MaterialPageRoute<void>(builder: loader),
  );
  if (onShown != null) {
    WidgetsBinding.instance.addPostFrameCallback((_) => onShown());
  }
  await closed;
  return opened;
}

/// Reads and parses the book, showing [placeholder] until it's ready.
class _ReaderLoader extends StatefulWidget {
  const _ReaderLoader({
    required this.loadDocument,
    required this.missing,
    required this.onFailed,
    required this.builder,
    required this.placeholder,
  });
  final DocumentLoader loadDocument;
  final String missing;
  final void Function(String message) onFailed;
  final Widget Function(EpubDocument document, Widget placeholder) builder;
  final Widget placeholder;

  @override
  State<_ReaderLoader> createState() => _ReaderLoaderState();
}

class _ReaderLoaderState extends State<_ReaderLoader> {
  EpubDocument? _document;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    String? failure;
    try {
      final document = await widget.loadDocument();
      if (document == null) {
        failure = widget.missing;
      } else {
        if (mounted) setState(() => _document = document);
        return;
      }
    } on FormatException catch (error) {
      failure = error.message;
    } catch (_) {
      failure = 'This EPUB could not be opened.';
    }
    if (!mounted) return;
    widget.onFailed(failure);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final document = _document;
    if (document == null) {
      return Scaffold(body: SizedBox.expand(child: widget.placeholder));
    }
    return widget.builder(document, widget.placeholder);
  }
}

/// The most recently opened book, parsed, so closing and reopening it (or
/// opening it again from its page) skips parsing.
(String, int, int, EpubDocument)? _parsed;

/// Like [parseEpub], reusing the last book's parse when the file hasn't
/// changed.
Future<EpubDocument> parseEpubCached(String bookId, Uint8List bytes) async {
  final sum = _quickSum(bytes);
  if (_parsed case (final id, final length, final s, final doc)
      when id == bookId && length == bytes.length && s == sum) {
    return doc;
  }
  final doc = await parseEpub(bytes);
  _parsed = (bookId, bytes.length, sum, doc);
  return doc;
}

/// A cheap fingerprint of the file: a sample of its bytes.
int _quickSum(Uint8List bytes) {
  var hash = 0x811c9dc5;
  final step = math.max(1, bytes.length ~/ 4096);
  for (var i = 0; i < bytes.length; i += step) {
    hash = ((hash ^ bytes[i]) * 0x01000193) & 0xFFFFFFFF;
  }
  // The end of the archive changes whenever chapters are added.
  for (var i = math.max(0, bytes.length - 256); i < bytes.length; i++) {
    hash = ((hash ^ bytes[i]) * 0x01000193) & 0xFFFFFFFF;
  }
  return hash;
}

/// Parses off the UI thread where isolates are available (not on the web).
Future<EpubDocument> parseEpub(Uint8List bytes) async {
  if (kIsWeb) return EpubDocument.parse(bytes);
  try {
    return await compute(EpubDocument.parse, bytes);
  } on FormatException {
    rethrow;
  } catch (_) {
    return EpubDocument.parse(bytes);
  }
}

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.bookId,
    required this.document,
    this.settings,
    this.ereaderApp = false,
    this.onProgress,
    this.initialChapter,
    this.initialOffset,
    this.updates,
    this.documentUpdates,
    this.downloading,
    this.placeholder,
  });
  final String bookId;
  final EpubDocument document;

  /// Shown until the first page is laid out (see [ReaderPlaceholder]).
  final Widget? placeholder;

  /// Newer versions of the book while it downloads. The reader adds their
  /// chapters without losing the place.
  final Stream<Uint8List>? updates;
  final Stream<DocumentLoader>? documentUpdates;

  /// Whether more chapters are on their way.
  final ValueListenable<bool>? downloading;
  final ReaderSettings? settings;
  final bool ereaderApp;
  final void Function(double progress)? onProgress;
  final int? initialChapter, initialOffset;
  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

typedef _Mark = (int, int, Color, bool);

class _ReaderScreenState extends State<ReaderScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late EpubDocument _doc = widget.document;
  EpubDocument get doc => _doc;
  StreamSubscription<DocumentLoader>? _updates;
  DocumentLoader? _nextDocument;
  bool _parsing = false;

  /// More chapters are downloading.
  bool get _growing => widget.downloading?.value ?? false;
  ReaderSettings? _settings;
  BookState? _state;
  Typesetter? _ts;
  String _tsKey = '';
  int _gen = 0;

  /// Changes when pages are laid out again, to reset page transitions.
  int _view = 0;
  final _layouts = <int, ChapterLayout>{};
  final _pending = <int, Future<ChapterLayout?>>{};

  /// Pages per chapter, filled in the background for book page numbers.
  List<int?> _counts = [];
  int _chapter = 0, _offset = 0, _page = 0;
  bool _menu = false;

  /// Page turns. [_turn] is the shown page's offset in page widths
  /// (negative: moved left). While a turn animates or follows a finger,
  /// [_peer] is the neighboring page drawn beside it, on the right when
  /// [_peerSide] is 1 and on the left when it is -1.
  late final AnimationController _turn = AnimationController(
    vsync: this,
    lowerBound: -1,
    upperBound: 1,
    value: 0,
  );
  (int, int)? _peer;
  int _peerSide = 1;
  bool _dragging = false;

  /// Finishes a turn whose page is still settling into place.
  VoidCallback? _settle;

  /// What the last page snapshot showed, so the same page isn't captured
  /// twice.
  final _shot = GlobalKey();
  String? _shotTaken;

  /// Whether a page has been shown yet; until then the placeholder covers
  /// the reader.
  bool _laidOut = false;

  /// Selected chapter range and whether the user is still dragging.
  (int, int, int)? _selection;
  int? _anchor;
  bool _selecting = false;
  (int, int, int)? _searchHit;
  (int, int)? _returnTo;
  int _movesSinceJump = 0;
  DateTime _shownAt = DateTime.now();
  Timer? _clock, _saveTimer;
  ScrollController? _scroll;
  String _scrollKey = '';
  double? _pinchBase, _pinchSize;
  Offset _swipe = Offset.zero;
  int _pointers = 0;
  final _area = GlobalKey();

  /// Context below the reader theme, so menus, sheets and dialogs use it.
  final _themed = GlobalKey();
  BuildContext get _ctx => _themed.currentContext ?? context;
  Rect _content = Rect.zero;
  EdgeInsets? _pagePad;
  String? _searchQuery;
  bool _systemUiHidden = false;

  /// Reading the book aloud, while the player is shown.
  ReadAloud? _aloud;
  RecordedSpeech? _recording;
  ReadAloudNotification? _aloudNote;
  Spoken? _followed;

  ReaderSettings get s => _settings!;
  ChapterLayout? get _layout => _layouts[_chapter];
  bool get _scrollMode => s.view == ReaderView.scroll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Buttons are heard from the keyboard itself rather than through focus:
    // focus is lost whenever the app steps aside (a permission prompt, the
    // share sheet, the notification shade), and the volume buttons would
    // then change the volume instead of turning pages.
    HardwareKeyboard.instance.addHandler(_hardwareKey);
    _counts = List.filled(doc.chapters.length, null);
    final updates =
        widget.documentUpdates ??
        widget.updates?.map(
          (bytes) =>
              () => parseEpub(bytes),
        );
    _updates = updates?.listen((load) {
      _nextDocument = load;
      _takeUpdate();
    });
    widget.downloading?.addListener(_rebuild);
    _init();
  }

  /// Parses the newest version of the book, one at a time.
  Future<void> _takeUpdate() async {
    if (_parsing) return;
    _parsing = true;
    try {
      while (_nextDocument != null && mounted) {
        final load = _nextDocument!;
        _nextDocument = null;
        try {
          final next = await load();
          if (mounted && next != null) _replaceDocument(next);
        } catch (_) {}
      }
    } finally {
      _parsing = false;
    }
  }

  /// Switches to a newer version of the book. Chapters keep their pages
  /// (layouts are reused), so the open page doesn't change or redraw, and
  /// the place, bookmarks and highlights follow their chapters.
  void _replaceDocument(EpubDocument next) {
    final old = [for (final c in doc.chapters) c.path];
    final paths = [for (final c in next.chapters) c.path];
    final index = {for (var i = 0; i < paths.length; i++) paths[i]: i};
    int? map(int c) => c >= 0 && c < old.length ? index[old[c]] : null;
    final layouts = <int, ChapterLayout>{};
    for (final entry in _layouts.entries) {
      final moved = map(entry.key);
      if (moved == null) {
        entry.value.dispose();
      } else {
        layouts[moved] = entry.value;
      }
    }
    final counts = List<int?>.filled(paths.length, null);
    for (var c = 0; c < _counts.length; c++) {
      if (map(c) case final moved?) counts[moved] = _counts[c];
    }
    final state = _state;
    if (state != null) {
      state
        ..chapter = _chapter
        ..offset = _offset;
      if (state.spine.isEmpty) state.spine = old;
      state.follow(paths);
    }
    final ts = _ts;
    setState(() {
      // Layouts being made for the old version are dropped.
      _gen++;
      _pending.clear();
      _layouts
        ..clear()
        ..addAll(layouts);
      _counts = counts;
      _doc = next;
      if (ts != null) _ts = Typesetter(next, s, ts.palette, ts.page);
      _chapter = map(_chapter) ?? _chapter.clamp(0, paths.length - 1);
      if (_aloud?.current case final at?) {
        if (map(at.chapter) case final moved?) _aloud!.chapterMoved(moved);
      }
      _selection = null;
      _searchHit = null;
      if (_returnTo case (final c, final o)?) {
        _returnTo = map(c) == null ? null : (map(c)!, o);
      }
    });
    if (_layouts[_chapter] == null) {
      _goTo(_chapter, _offset, remember: false);
    } else {
      _preload();
    }
    _countPages(_gen);
    if (state != null) _scheduleSave();
  }

  Future<void> _init() async {
    final settings = widget.settings ?? await ReaderSettings.load();
    final state = await BookState.load(widget.bookId);
    // Ready for the first held word, once the first page is up: loading
    // the dictionary would compete with opening the book.
    if (settings.holdToDefine) {
      _warmUp = Timer(const Duration(seconds: 2), () {
        if (!mounted) return;
        unawaited(
          Dictionary.instance
              .warmUp(language: _language)
              .catchError((Object _) {}),
        );
      });
    }
    for (final entry in settings.customFonts.entries) {
      try {
        final bytes = await readFont(entry.value);
        if (bytes == null) continue;
        final loader = FontLoader(entry.key)
          ..addFont(Future.value(ByteData.sublistView(bytes)));
        await loader.load();
      } catch (_) {}
    }
    if (!mounted) return;
    // Follow chapters added before the saved place since it was saved.
    if (state.follow([for (final c in doc.chapters) c.path])) state.save();
    // A book never opened starts where its text does, after the front
    // matter (which is a page back).
    final fresh = state.untouched;
    state.started ??= DateTime.now();
    final chapter =
        (widget.initialChapter ?? (fresh ? doc.bodyStart : state.chapter))
            .clamp(0, doc.chapters.length - 1);
    PageSnapshot.lastSettings = settings;
    final offset = widget.initialChapter != null
        ? widget.initialOffset ?? 0
        : state.offset;
    setState(() {
      _settings = settings;
      _state = state;
      _chapter = chapter;
      _offset = offset;
      // Opened at a chosen chapter: the saved place stays one tap away.
      if (_awayFromSaved(state, chapter, offset)) {
        _returnTo = (state.chapter, state.offset);
        _movesSinceJump = 0;
      }
    });
    settings.addListener(_settingsChanged);
    _syncVolume();
    _awake();
    _clock = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted && s.footer) setState(() {});
    });
    _applySystemUi();
  }

  /// Whether opening at [chapter] and [offset] leaves a saved place behind.
  bool _awayFromSaved(BookState state, int chapter, int offset) {
    if (widget.initialChapter == null) return false;
    if (state.chapter == 0 && state.offset == 0) return false;
    if (state.chapter >= doc.chapters.length) return false;
    return state.chapter != chapter || state.offset != offset;
  }

  void _settingsChanged() {
    if (mounted) setState(() {});
    _applySystemUi();
    _syncVolume();
  }

  void _applySystemUi() {
    if (!mounted || _settings == null) return;
    // On e-ink the system bars stay hidden with the menu open: showing them
    // redraws the whole screen.
    final hide = s.fullscreen && (!_menu || _eink);
    if (hide == _systemUiHidden) return;
    _systemUiHidden = hide;
    SystemChrome.setEnabledSystemUIMode(
      hide ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _record(forward: false);
      _save();
    } else if (state == AppLifecycleState.resumed) {
      _shownAt = DateTime.now();
      _syncVolume(force: true);
      _awake(force: true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Also when a screen opens over the reader or closes again.
    _syncVolume();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_hardwareKey);
    ReaderDevice.volumePages(this, on: false);
    _awakeTimer?.cancel();
    _warmUp?.cancel();
    ReaderDevice.keepScreenOn(false);
    _stopAloud(rebuild: false);
    _updates?.cancel();
    widget.downloading?.removeListener(_rebuild);
    _settings?.removeListener(_settingsChanged);
    if (widget.settings == null) _settings?.dispose();
    _clock?.cancel();
    _saveTimer?.cancel();
    if (_state != null) {
      _record(forward: false);
      _save();
    }
    _scroll?.dispose();
    _turn.dispose();
    _scrub.dispose();
    for (final l in _layouts.values) {
      l.dispose();
    }
    if (_systemUiHidden) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  ReaderPalette get palette => resolvePalette(
    _settings?.palette ?? 'app',
    dark: Theme.of(_ctx).brightness == Brightness.dark,
    ereaderApp: widget.ereaderApp,
  );

  /// E-ink screen mode: automatic on e-ink devices, the e-reader app
  /// appearance and E-ink page colors, unless the reader turned it on or off.
  bool get _eink =>
      s.eink ?? (Device.eink || widget.ereaderApp || palette.eink);

  /// Sheets and menus appear instantly on e-ink so the screen doesn't flash.
  AnimationStyle? get _motion => _eink ? AnimationStyle.noAnimation : null;

  bool get _animate =>
      s.animation != PageAnimation.none &&
      !_eink &&
      !MediaQuery.of(context).disableAnimations;

  // ---------------------------------------------------------------------------
  // Layout and navigation.

  void _relayout(Size page, ReaderPalette pal) {
    final key =
        '${s.layoutKey}|${page.width.round()}x${page.height.round()}|'
        '${pal.label}';
    if (key == _tsKey) return;
    _tsKey = key;
    _gen++;
    _view++;
    // Pages are laid out again: a turn in progress has nothing to show.
    _turn.stop();
    _settle = null;
    _peer = null;
    _dragging = false;
    if (_turn.value != 0) _turn.value = 0;
    for (final l in _layouts.values) {
      l.dispose();
    }
    _layouts.clear();
    _pending.clear();
    _counts = List.filled(doc.chapters.length, null);
    _ts = Typesetter(doc, s, pal, page);
    final gen = _gen;
    _load(_chapter).then((layout) {
      if (layout == null || gen != _gen || !mounted) return;
      setState(() => _page = layout.pageOf(_offset));
      _shownAt = DateTime.now();
      _preload();
      _countPages(gen);
    });
  }

  Future<ChapterLayout?> _load(int chapter) {
    final ready = _layouts[chapter];
    if (ready != null) return SynchronousFuture(ready);
    final gen = _gen, ts = _ts!;
    return _pending[chapter] ??= () async {
      final layout = await ts.layout(chapter);
      if (gen != _gen || !mounted) {
        layout.dispose();
        return null;
      }
      _pending.remove(chapter);
      _layouts[chapter] = layout;
      _counts[chapter] = layout.pages.length;
      return layout;
    }();
  }

  void _evict() {
    for (final c in _layouts.keys.toList()) {
      if ((c - _chapter).abs() > 1) _layouts.remove(c)!.dispose();
    }
  }

  void _preload() {
    if (_chapter + 1 < doc.chapters.length) _load(_chapter + 1);
    if (_chapter > 0) _load(_chapter - 1);
  }

  Future<void> _countPages(int gen) async {
    final ts = _ts;
    if (ts == null) return;
    for (var c = 0; c < doc.chapters.length; c++) {
      await Future<void>.delayed(Duration.zero);
      if (gen != _gen || !mounted) return;
      if (_counts[c] != null) continue;
      final layout = await ts.layout(c, decode: false);
      if (gen != _gen || !mounted) {
        layout.dispose();
        return;
      }
      _counts[c] ??= layout.pages.length;
      layout.dispose();
    }
    if (mounted && gen == _gen) setState(() {});
  }

  bool get _counted => _counts.every((c) => c != null);
  int get _bookPage {
    var page = 0;
    for (var c = 0; c < _chapter; c++) {
      page += _counts[c] ?? 0;
    }
    return page + _page + 1;
  }

  int get _bookPages => _counts.fold(0, (a, b) => a + (b ?? 0));

  int _bookPageAt(int chapter, int offset) {
    var page = 0;
    for (var c = 0; c < chapter; c++) {
      page += _counts[c] ?? 0;
    }
    final l = _layouts[chapter];
    return page + (l?.pageOf(offset) ?? 0) + 1;
  }

  PageInfo? get _pageInfo {
    final l = _layout;
    if (l == null || _page >= l.pages.length) return null;
    return l.pages[_page];
  }

  void _record({required bool forward}) {
    final state = _state;
    if (state == null) return;
    final secs = math.min(DateTime.now().difference(_shownAt).inSeconds, 120);
    final info = _pageInfo;
    final chars = forward && info != null ? info.end - info.start : 0;
    state.addTime(secs, chars);
    if (forward) state.pagesTurned++;
    _shownAt = DateTime.now();
  }

  void _show(int chapter, int page, int direction, {bool animate = true}) {
    final l = _layouts[chapter];
    if (l == null) return;
    _record(forward: direction > 0);
    final from = (_chapter, _page);
    final slide = animate && _animate && !_scrollMode;
    setState(() {
      _chapter = chapter;
      _page = page.clamp(0, l.pages.length - 1);
      _offset = l.pages[_page].start;
      _selection = null;
      if (_returnTo != null && ++_movesSinceJump > 6) _returnTo = null;
      // The page that was showing moves out on the other side.
      _peer = slide ? from : null;
      _peerSide = -direction;
    });
    if (slide) {
      _turn.value = direction.toDouble();
      _turn
          .animateTo(
            0,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          )
          .whenCompleteOrCancel(() {
            if (mounted && !_dragging && _settle == null && _turn.value == 0) {
              setState(() => _peer = null);
            }
          });
    } else if (_turn.value != 0) {
      _turn.value = 0;
    }
    _evict();
    _preload();
    _scheduleSave();
  }

  /// The page next to the shown one: [direction] 1 is the next page, -1 the
  /// previous one. Null at either end of the book, or when the neighboring
  /// chapter isn't laid out yet.
  (int, int)? _neighbor(int direction) {
    final l = _layout;
    if (l == null) return null;
    final page = _page + direction;
    if (page >= 0 && page < l.pages.length) return (_chapter, page);
    final n = _layouts[_chapter + direction];
    if (n == null || n.pages.isEmpty) return null;
    return (_chapter + direction, direction > 0 ? 0 : n.pages.length - 1);
  }

  /// Ends any page turn in progress at once.
  void _finishTurn() {
    if (!_turn.isAnimating && _settle == null && _peer == null) return;
    _turn.stop();
    final settle = _settle;
    _settle = null;
    if (settle != null) {
      settle();
    } else {
      if (_turn.value != 0) _turn.value = 0;
      if (_peer != null) setState(() => _peer = null);
    }
  }

  /// Pages follow the finger: on phones with slide turns, not on e-ink,
  /// where every frame of a moving page would flash.
  bool get _dragTurns =>
      s.swipe &&
      _animate &&
      s.animation == PageAnimation.slide &&
      !_scrollMode &&
      _selection == null &&
      !_menu;

  /// Moves the page with a horizontal drag, revealing its neighbor.
  void _dragTo(Offset swipe) {
    final width = _pagePitch;
    if (width <= 0) return;
    if (!_dragging) {
      if (swipe.dx.abs() < 12 || swipe.dx.abs() < swipe.dy.abs() * 1.2) {
        return;
      }
      _finishTurn();
      _dragging = true;
    }
    final side = swipe.dx < 0 ? 1 : -1;
    final forward = (side > 0) != (s.tapLayout == TapLayout.inverted);
    final neighbor = _neighbor(forward ? 1 : -1);
    if (neighbor != _peer || side != _peerSide) {
      setState(() {
        _peer = neighbor;
        _peerSide = side;
      });
    }
    var o = swipe.dx / width;
    // At the first or last page the page gives a little, then stops.
    if (neighbor == null) o *= .15;
    _turn.value = o.clamp(-1.0, 1.0);
  }

  /// Lets go of a dragged page: it turns if it was pulled far or flung,
  /// otherwise it springs back.
  void _endDrag(double velocity, {bool cancel = false}) {
    _dragging = false;
    final peer = _peer;
    final side = _peerSide;
    final o = _turn.value;
    // Speed toward the neighboring page (pixels per second).
    final toward = -side * velocity;
    final turn =
        !cancel &&
        peer != null &&
        toward > -300 &&
        (o.abs() > .3 || toward > 600);
    void done() {
      if (!mounted) return;
      final settle = _settle;
      _settle = null;
      settle?.call();
    }

    if (turn) {
      final forward =
          peer.$1 > _chapter || (peer.$1 == _chapter && peer.$2 > _page);
      _settle = () {
        _show(peer.$1, peer.$2, forward ? 1 : -1, animate: false);
        if (_peer != null) setState(() => _peer = null);
      };
      final left = 1 - o.abs();
      _turn
          .animateTo(
            -side.toDouble(),
            duration: Duration(
              milliseconds: (300 * left).clamp(80, 300).round(),
            ),
            curve: Curves.easeOutCubic,
          )
          .whenCompleteOrCancel(done);
    } else {
      _settle = () {
        if (_turn.value != 0) _turn.value = 0;
        if (_peer != null) setState(() => _peer = null);
      };
      _turn
          .animateTo(
            0,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          )
          .whenCompleteOrCancel(done);
    }
  }

  Future<void> _next() async {
    _finishTurn();
    _awake();
    if (_selection != null) return setState(() => _selection = null);
    if (_scrollMode) return _scrollBy(1);
    final l = _layout;
    if (l == null) return;
    if (_page + 1 < l.pages.length) return _show(_chapter, _page + 1, 1);
    if (_chapter + 1 >= doc.chapters.length) return _finished();
    final next = await _load(_chapter + 1);
    if (next != null && mounted) _show(_chapter + 1, 0, 1);
  }

  Future<void> _previous() async {
    _finishTurn();
    _awake();
    if (_selection != null) return setState(() => _selection = null);
    if (_scrollMode) return _scrollBy(-1);
    if (_layout == null) return;
    if (_page > 0) return _show(_chapter, _page - 1, -1);
    if (_chapter == 0) return;
    final prev = await _load(_chapter - 1);
    if (prev != null && mounted) {
      _show(_chapter - 1, prev.pages.length - 1, -1);
    }
  }

  void _finished() {
    if (_growing) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'The next chapter is still downloading. It will appear here '
              'in a moment.',
            ),
          ),
        );
      return;
    }
    final state = _state!;
    state.finished ??= DateTime.now();
    _save();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('You reached the end of this book.')),
      );
  }

  /// Jump to a chapter position. With [remember], the reader offers a way back.
  Future<void> _goTo(
    int chapter,
    int offset, {
    bool remember = true,
    (int, int, int)? hit,
  }) async {
    _finishTurn();
    chapter = chapter.clamp(0, doc.chapters.length - 1);
    if (remember) {
      _returnTo = (_chapter, _offset);
      _movesSinceJump = 0;
    }
    _record(forward: false);
    final l = await _load(chapter);
    if (l == null || !mounted) return;
    setState(() {
      _chapter = chapter;
      _page = l.pageOf(offset);
      _offset = _scrollMode ? offset : l.pages[_page].start;
      _searchHit = hit;
      _selection = null;
    });
    if (_scrollMode) _jumpScroll(offset);
    _evict();
    _preload();
    _scheduleSave();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), _save);
  }

  void _save() {
    final state = _state;
    if (state == null) return;
    state
      ..chapter = _chapter
      ..offset = _offset
      ..progress = _progress;
    if (_progress >= .999 && !_growing) state.finished ??= DateTime.now();
    state.save();
    widget.onProgress?.call(_progress);
    _snapshot();
  }

  /// Saves a picture of the page, so reopening the book can show it at once
  /// (see [ReaderPlaceholder]). Only a settled page with nothing over it.
  void _snapshot() {
    if (!mounted || _settings == null || _layout == null) return;
    if (_menu || _selection != null || _dragging || _peer != null) return;
    if (_pinchSize != null || _turn.isAnimating) return;
    // With a frame on its way the picture could be out of date.
    if (SchedulerBinding.instance.hasScheduledFrame) return;
    final boundary = _shot.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary || !boundary.attached) return;
    final pal = palette;
    final key =
        '$_tsKey|$_chapter|$_page|$_offset|${pal.label}|$_bookmarked|'
        '${_state!.highlights.length}|${_aloud != null}';
    if (key == _shotTaken) return;
    _shotTaken = key;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    unawaited(
      PageSnapshot.capture(
        widget.bookId,
        boundary,
        pixelRatio: ratio,
        meta: {
          'w': boundary.size.width,
          'h': boundary.size.height,
          'dpr': ratio,
          'layout': s.layoutKey,
          'palette': pal.label,
          'chapter': _chapter,
          'offset': _offset,
        },
      ).catchError((Object _) {}),
    );
  }

  /// Progress as shown to the reader: by page once book pages are counted,
  /// like KOReader, otherwise by characters.
  double get _shownProgress {
    if (_counted && !_scrollMode && _bookPages > 0) {
      return (_bookPage / _bookPages).clamp(0.0, 1.0);
    }
    return _progress;
  }

  double get _progress {
    if (doc.length == 0) return 0;
    final info = _scrollMode ? null : _pageInfo;
    final at = info == null
        ? _offset
        : (_chapter == doc.chapters.length - 1 &&
                  _page == (_layout?.pages.length ?? 1) - 1
              ? doc.chapters[_chapter].length
              : info.start);
    return doc.progressOf(_chapter, at);
  }

  // ---------------------------------------------------------------------------
  // Continuous (scroll) view.

  List<double> _scrollExtents(ChapterLayout l) {
    final extents = <double>[_chapter > 0 ? 64 : 8];
    for (var i = 0; i < l.blocks.length; i++) {
      final b = l.blocks[i];
      final gap = i == 0 ? 0.0 : math.max(b.before, l.blocks[i - 1].after);
      extents.add(gap + b.height);
    }
    extents.add(140);
    return extents;
  }

  double _scrollOffsetFor(ChapterLayout l, int offset) {
    final extents = _scrollExtents(l);
    final block = l.blockAt(offset);
    var y = 0.0;
    for (var i = 0; i <= block; i++) {
      y += extents[i];
    }
    final lb = l.blocks[block];
    final gap = block == 0
        ? 0.0
        : math.max(lb.before, l.blocks[block - 1].after);
    y += gap;
    final painter = lb.painter;
    if (painter != null) {
      final local = (offset - lb.block.charStart).clamp(0, lb.block.length);
      y += painter
          .getOffsetForCaret(
            TextPosition(offset: lb.localToPainter(local)),
            Rect.zero,
          )
          .dy;
    }
    return math.max(0, y - 8);
  }

  void _jumpScroll(int offset) {
    final l = _layout, c = _scroll;
    if (l == null || c == null || !c.hasClients) return;
    c.jumpTo(_scrollOffsetFor(l, offset).clamp(0, c.position.maxScrollExtent));
  }

  void _scrollBy(int direction) {
    final c = _scroll;
    if (c == null || !c.hasClients) return;
    final target = (c.offset + direction * _content.height * .9).clamp(
      0.0,
      c.position.maxScrollExtent,
    );
    if (_animate) {
      c.animateTo(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    } else {
      c.jumpTo(target);
    }
  }

  void _scrolled() {
    final l = _layout, c = _scroll;
    if (l == null || c == null || !c.hasClients || l.blocks.isEmpty) return;
    final extents = _scrollExtents(l);
    final probe = c.offset + 8;
    var y = extents[0];
    var block = 0;
    for (var i = 0; i < l.blocks.length; i++) {
      block = i;
      if (y + extents[i + 1] > probe) break;
      y += extents[i + 1];
    }
    final lb = l.blocks[block];
    var offset = lb.block.charStart;
    final painter = lb.painter;
    final inside = probe - y - (extents[block + 1] - lb.height);
    if (painter != null && inside > 0) {
      offset += lb.painterToLocal(
        painter.getPositionForOffset(Offset(0, inside)).offset,
      );
    }
    final state = _state;
    if (state != null) {
      final secs = math.min(DateTime.now().difference(_shownAt).inSeconds, 120);
      state.addTime(secs, offset > _offset ? offset - _offset : 0);
      _shownAt = DateTime.now();
    }
    setState(() => _offset = offset);
    _scheduleSave();
  }

  // ---------------------------------------------------------------------------
  // Gestures.

  Offset _toContent(Offset global) {
    final box = _area.currentContext?.findRenderObject() as RenderBox?;
    final local = box?.globalToLocal(global) ?? global;
    return local - _content.topLeft;
  }

  void _zoneTap(Offset global) {
    if (_selection != null) {
      setState(() => _selection = null);
      return;
    }
    if (_menu) {
      _setMenu(false);
      return;
    }
    final box = _area.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final p = box.globalToLocal(global);
    final x = p.dx / box.size.width, y = p.dy / box.size.height;
    if (y < .14) return _setMenu(true);
    if (y > .9) {
      _themes();
      return;
    }
    final back = s.tapLayout == TapLayout.inverted
        ? x > 1 - s.backZone
        : x < s.backZone;
    final forwardZone = s.tapLayout == TapLayout.inverted
        ? x < s.backZone
        : x > 1 - s.backZone;
    if (s.tapLayout == TapLayout.forwardAnywhere) {
      if (x < s.backZone * .6) {
        _previous();
      } else {
        _next();
      }
      return;
    }
    if (back) {
      _previous();
    } else if (forwardZone || !_scrollMode) {
      // The wide middle column also turns forward, like KOReader's defaults,
      // except in continuous view where it shows the menu.
      if (!forwardZone && (x > .35 && x < .65 && y > .4 && y < .6)) {
        _setMenu(true);
      } else {
        _next();
      }
    } else {
      _setMenu(true);
    }
  }

  void _setMenu(bool open) {
    setState(() => _menu = open);
    _applySystemUi();
  }

  /// Handles a tap that landed on text: links, highlights, search hits.
  bool _tapText(({int block, int local, int offset})? hit) {
    if (hit == null || _selection != null || _menu) return false;
    final l = _layout!;
    for (final h in _state!.highlights) {
      if (h.chapter == _chapter &&
          hit.offset >= h.start &&
          hit.offset < h.end) {
        _editHighlight(h);
        return true;
      }
    }
    final href = l.blocks[hit.block].linkAt(hit.local);
    if (href != null) {
      _openLink(href, l.blocks[hit.block]);
      return true;
    }
    return false;
  }

  void _selectAt(({int block, int local, int offset})? hit) {
    if (hit == null) return;
    final lb = _layout!.blocks[hit.block];
    final painter = lb.painter;
    if (painter == null) return;
    final word = painter.getWordBoundary(
      TextPosition(offset: lb.localToPainter(hit.local)),
    );
    final start = lb.block.charStart + lb.painterToLocal(word.start);
    final end = lb.block.charStart + lb.painterToLocal(word.end);
    HapticFeedback.selectionClick();
    setState(() {
      _anchor = start;
      _selection = (_chapter, start, math.max(end, start + 1));
      _selecting = true;
      if (_menu) _menu = false;
    });
  }

  void _extendTo(({int block, int local, int offset})? hit) {
    final anchor = _anchor;
    if (hit == null || anchor == null) return;
    final lb = _layout!.blocks[hit.block];
    final painter = lb.painter;
    var offset = hit.offset;
    if (painter != null) {
      final word = painter.getWordBoundary(
        TextPosition(offset: lb.localToPainter(hit.local)),
      );
      offset =
          lb.block.charStart +
          lb.painterToLocal(offset >= anchor ? word.end : word.start);
    }
    setState(
      () => _selection = offset >= anchor
          ? (_chapter, anchor, math.max(offset, anchor + 1))
          : (_chapter, offset, anchor + 1),
    );
  }

  String get _selectedText {
    final sel = _selection;
    if (sel == null) return '';
    final text = doc.chapters[sel.$1].plainText;
    return text
        .substring(sel.$2.clamp(0, text.length), sel.$3.clamp(0, text.length))
        .replaceAll('￼', '')
        .trim();
  }

  /// The last button press the reader acted on.
  KeyEvent? _handledKey;

  bool _hardwareKey(KeyEvent event) {
    // Only while the reader is on top: dialogs and sheets over it (such as
    // assigning a button) get the buttons themselves.
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final handled = _key(event) == KeyEventResult.handled;
    if (handled) _handledKey = event;
    return handled;
  }

  /// Focus still sees every press after [_hardwareKey]; presses the reader
  /// acted on stop here so they don't also move focus or press buttons.
  KeyEventResult _focusKey(FocusNode node, KeyEvent event) =>
      identical(event, _handledKey)
      ? KeyEventResult.handled
      : KeyEventResult.ignored;

  KeyEventResult _key(KeyEvent event) {
    if (event is KeyUpEvent || _settings == null) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (_selection != null || _menu) {
        setState(() {
          _selection = null;
          _menu = false;
        });
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    // While reading aloud the volume buttons are for the volume.
    if (_aloud != null &&
        (key == LogicalKeyboardKey.audioVolumeUp ||
            key == LogicalKeyboardKey.audioVolumeDown)) {
      return KeyEventResult.ignored;
    }
    // Handled keys are consumed, so volume buttons don't change the volume.
    return _act(s.actionFor(key))
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  bool _act(KeyAction? action) {
    switch (action) {
      case KeyAction.next:
        _next();
      case KeyAction.previous:
        _previous();
      case KeyAction.menu:
        _setMenu(!_menu);
      case null:
        return false;
    }
    return true;
  }

  /// On Android the volume buttons are taken before Flutter sees them (see
  /// MainActivity), while the reader is the top screen and they turn pages.
  void _syncVolume({bool force = false}) {
    // While reading aloud the buttons are for the volume.
    final on =
        mounted &&
        _settings != null &&
        s.volumeKeys &&
        _aloud == null &&
        ModalRoute.isCurrentOf(context) != false;
    ReaderDevice.volumePages(this, on: on, onVolume: _volume, force: force);
  }

  void _volume(bool up) {
    if (!mounted || _settings == null) return;
    if (ModalRoute.isCurrentOf(context) == false) return;
    _act(
      s.actionFor(
        up
            ? LogicalKeyboardKey.audioVolumeUp
            : LogicalKeyboardKey.audioVolumeDown,
      ),
    );
  }

  /// The screen stays on while reading, until the reader has been left
  /// untouched for [_awakeFor] (someone who fell asleep reading).
  static const _awakeFor = Duration(minutes: 10);
  Timer? _awakeTimer;
  Timer? _warmUp;

  void _awake({bool force = false}) {
    if (!mounted) return;
    ReaderDevice.keepScreenOn(true, force: force);
    _awakeTimer?.cancel();
    _awakeTimer = Timer(_awakeFor, () => ReaderDevice.keepScreenOn(false));
  }

  // ---------------------------------------------------------------------------
  // Building.

  List<_Mark> _marks([int? chapter]) {
    final state = _state!;
    final c = chapter ?? _chapter;
    return [
      if (_aloud?.current case final at? when at.chapter == c)
        (
          at.start,
          at.end,
          palette.eink
              ? palette.text.withValues(alpha: .18)
              : const Color(0x4434C759),
          false,
        ),
      for (final h in state.highlights)
        if (h.chapter == c)
          (
            h.start,
            h.end,
            h.color == 'underline'
                ? palette.text
                : palette.eink
                ? palette.highlight
                : highlightColors[h.color] ?? palette.highlight,
            h.color == 'underline',
          ),
      if (_searchHit case final hit? when hit.$1 == c)
        (hit.$2, hit.$3, const Color(0x88FF9800), false),
      if (_selection case final sel? when sel.$1 == c)
        (
          sel.$2,
          sel.$3,
          palette.eink
              ? palette.text.withValues(alpha: .3)
              : const Color(0x664A90E2),
          false,
        ),
    ];
  }

  bool get _bookmarked {
    final info = _pageInfo;
    if (info == null || _scrollMode) {
      return _state!.bookmarks.any(
        (b) => b.chapter == _chapter && (b.offset - _offset).abs() < 200,
      );
    }
    return _state!.bookmarks.any(
      (b) =>
          b.chapter == _chapter &&
          b.offset >= info.start &&
          (b.offset < info.end || info.end <= info.start),
    );
  }

  void _toggleBookmark() {
    final state = _state!;
    final info = _scrollMode ? null : _pageInfo;
    setState(() {
      if (_bookmarked) {
        state.bookmarks.removeWhere(
          (b) =>
              b.chapter == _chapter &&
              (info == null
                  ? (b.offset - _offset).abs() < 200
                  : b.offset >= info.start &&
                        b.offset < math.max(info.end, info.start + 1)),
        );
      } else {
        final start = info?.start ?? _offset;
        final text = doc.chapters[_chapter].plainText;
        final snippet = text
            .substring(
              start.clamp(0, text.length),
              math.min(text.length, start + 160),
            )
            .replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        state.bookmarks.add(Bookmark(_chapter, start, snippet, DateTime.now()));
        state.bookmarks.sort(
          (a, b) => a.chapter != b.chapter
              ? a.chapter.compareTo(b.chapter)
              : a.offset.compareTo(b.offset),
        );
      }
    });
    _save();
  }

  String _duration(double minutes) {
    if (minutes < 1) return '<1m';
    if (minutes < 60) return '${minutes.round()}m';
    final h = minutes ~/ 60, m = (minutes % 60).round();
    return m == 0 ? '${h}h' : '${h}h ${m}m';
  }

  Widget _footer() {
    final state = _state!;
    final l = _layout;
    final items = s.footerItems;
    final info = _pageInfo;
    final chapterLength = doc.chapters[_chapter].length;
    final position = _scrollMode ? _offset : info?.start ?? _offset;
    final parts = <String>[];
    if (items.contains(FooterItem.pageInChapter)) {
      if (_scrollMode) {
        parts.add(
          '${(chapterLength == 0 ? 100 : position * 100 / chapterLength).round()}% of chapter',
        );
      } else if (l != null) {
        parts.add('${_page + 1} / ${l.pages.length}');
      }
    }
    // Only once every chapter is paginated: a count shown in the meantime
    // would change while you watch.
    if (items.contains(FooterItem.pageInBook) &&
        !_scrollMode &&
        l != null &&
        _counted) {
      parts.add('$_bookPage / $_bookPages');
    }
    if (items.contains(FooterItem.pagesLeftChapter) &&
        l != null &&
        !_scrollMode) {
      final left = l.pages.length - _page - 1;
      parts.add(left == 0 ? 'Last page of chapter' : '$left left in chapter');
    }
    if (items.contains(FooterItem.timeLeftChapter)) {
      parts.add(
        '${_duration((chapterLength - position) / state.speed)} left in chapter',
      );
    }
    if (items.contains(FooterItem.timeLeftBook)) {
      final left = doc.length - (doc.chapterStarts[_chapter] + position);
      parts.add('${_duration(left / state.speed)} left in book');
    }
    if (items.contains(FooterItem.bookPercent)) {
      parts.add(
        '${(_shownProgress * 100).toStringAsFixed(_shownProgress < .1 ? 1 : 0)}%',
      );
    }
    if (items.contains(FooterItem.bookmarks)) {
      parts.add('${state.bookmarks.length} bookmarks');
    }
    if (items.contains(FooterItem.clock)) {
      parts.add(TimeOfDay.now().format(context));
    }
    final style = TextStyle(
      color: palette.muted,
      fontSize: 11.5,
      fontFamily: 'DM Sans',
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            if (items.contains(FooterItem.chapterTitle))
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Text(
                    doc.chapterTitle(_chapter, position),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ),
              ),
            if (items.contains(FooterItem.chapterTitle))
              Text(parts.join('  ·  '), style: style, maxLines: 1)
            else
              Expanded(
                child: Text(
                  parts.join('  ·  '),
                  style: style,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
              ),
          ],
        ),
        if (items.contains(FooterItem.progressBar))
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: SizedBox(
              height: 4,
              width: double.infinity,
              child: CustomPaint(
                painter: _ProgressPainter(_shownProgress, [
                  for (final t in doc.toc.where((t) => t.depth == 0))
                    doc.progressOf(t.chapter, t.offset),
                ], palette),
              ),
            ),
          ),
      ],
    );
  }

  /// One page, painted once into its own layer: moving it during a turn
  /// only shifts the layer, so the text isn't painted again every frame.
  Widget _pageAt(int chapter, int page) {
    final l = _layouts[chapter]!;
    final info = l.pages[page.clamp(0, l.pages.length - 1)];
    return RepaintBoundary(
      child: ColoredBox(
        color: palette.background,
        child: CustomPaint(
          size: _content.size,
          painter: PagePainter(
            layout: l,
            slices: info.slices,
            palette: palette,
            marks: _marks(chapter),
            invertImages: s.invertImages,
          ),
        ),
      ),
    );
  }

  /// How far apart neighboring pages sit while sliding: a page plus the
  /// side margins, so the two pages' text never runs together mid-drag.
  double get _pagePitch =>
      _content.width <= 0 ? 0 : _content.width + math.max(24, s.marginSide * 2);

  Key _pageKey(int chapter, int page) =>
      ValueKey('$_view-${doc.chapters[chapter].path}-$page');

  Widget _pageView(ChapterLayout l) {
    final page = _page.clamp(0, l.pages.length - 1);
    final currentKey = _pageKey(_chapter, page);
    final current = _pageAt(_chapter, page);
    final peer = _peer;
    final hasPeer = peer != null && _layouts[peer.$1] != null;
    final peerKey = hasPeer ? _pageKey(peer.$1, peer.$2) : null;
    final other = hasPeer ? _pageAt(peer.$1, peer.$2) : null;
    final fade = s.animation == PageAnimation.fade && !_dragging;
    final width = _pagePitch;
    return ClipRect(
      child: AnimatedBuilder(
        animation: _turn,
        // The pages are built once per turn; each frame only moves them.
        builder: (context, _) {
          final o = _turn.value;
          if (fade) {
            return Stack(
              children: [
                if (other != null) KeyedSubtree(key: peerKey, child: other),
                Opacity(
                  key: currentKey,
                  opacity: (1 - o.abs()).clamp(0.0, 1.0),
                  child: current,
                ),
              ],
            );
          }
          return Stack(
            children: [
              if (other != null)
                Transform.translate(
                  key: peerKey,
                  offset: Offset((o + _peerSide) * width, 0),
                  child: other,
                ),
              Transform.translate(
                key: currentKey,
                offset: Offset(o * width, 0),
                child: current,
              ),
            ],
          );
        },
      ),
    );
  }

  /// The current page's text, for screen readers.
  String _pageText(ChapterLayout l) {
    final info = l.pages[_page.clamp(0, l.pages.length - 1)];
    final text = doc.chapters[_chapter].plainText;
    final start = info.start.clamp(0, text.length);
    return text.substring(start, info.end.clamp(start, text.length)).trim();
  }

  Widget _scrollView(ChapterLayout l) {
    final key = '$_view-${doc.chapters[_chapter].path}';
    if (_scrollKey != key) {
      _scrollKey = key;
      final old = _scroll;
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
      _scroll = ScrollController(
        initialScrollOffset: _scrollOffsetFor(l, _offset),
      );
    }
    final extents = _scrollExtents(l);
    final marks = _marks();
    return NotificationListener<ScrollEndNotification>(
      onNotification: (_) {
        _scrolled();
        return false;
      },
      child: ListView.builder(
        key: ValueKey(key),
        controller: _scroll,
        padding: EdgeInsets.zero,
        itemCount: extents.length,
        itemExtentBuilder: (i, _) => i < extents.length ? extents[i] : null,
        itemBuilder: (context, i) {
          if (i == 0) {
            return _chapter == 0
                ? const SizedBox.shrink()
                : Center(
                    child: TextButton.icon(
                      onPressed: () async {
                        final prev = await _load(_chapter - 1);
                        if (prev != null) {
                          _goTo(
                            _chapter - 1,
                            prev.pages.last.start,
                            remember: false,
                          );
                        }
                      },
                      icon: const Icon(CupertinoIcons.chevron_up),
                      label: const Text('Previous chapter'),
                      style: TextButton.styleFrom(
                        foregroundColor: palette.muted,
                      ),
                    ),
                  );
          }
          if (i == extents.length - 1) {
            final last = _chapter + 1 >= doc.chapters.length;
            return Center(
              child: last
                  ? Text(
                      'The end',
                      style: TextStyle(
                        color: palette.muted,
                        fontFamily: 'Fraunces',
                      ),
                    )
                  : FilledButton.tonalIcon(
                      onPressed: () => _goTo(_chapter + 1, 0, remember: false),
                      icon: const Icon(CupertinoIcons.chevron_down),
                      label: Text(
                        'Next: ${doc.chapterTitle(_chapter + 1, 0)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
            );
          }
          final index = i - 1;
          final lb = l.blocks[index];
          final gap = extents[i] - lb.height;
          ({int block, int local, int offset})? hit(Offset local) =>
              l.hitBlock(index, local - Offset(0, gap));
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              if (!_tapText(hit(d.localPosition))) _zoneTap(d.globalPosition);
            },
            onLongPressStart: (d) => _selectAt(hit(d.localPosition)),
            onLongPressMoveUpdate: (d) => _extendTo(hit(d.localPosition)),
            onLongPressEnd: (_) => setState(() => _selecting = false),
            child: Padding(
              padding: EdgeInsets.only(top: gap),
              child: Semantics(
                label: lb.block.text.trim(),
                child: CustomPaint(
                  size: Size(_content.width, lb.height),
                  painter: BlockPainter(lb, palette, marks, s.invertImages),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_settings == null || _state == null) {
      final placeholder = widget.placeholder;
      return Scaffold(
        body: placeholder != null
            ? SizedBox.expand(child: placeholder)
            : const Center(child: CupertinoActivityIndicator(radius: 14)),
      );
    }
    final pal = palette;
    final readerTheme = _readerTheme(pal, eink: _eink);
    return Theme(
      data: readerTheme,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: pal.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: PopScope(
          // Back closes what is open over the page before it closes the book:
          // the selection, then the menu, then read aloud.
          canPop: _selection == null && !_menu && _aloud == null,
          onPopInvokedWithResult: (popped, _) {
            if (popped) {
              _snapshot();
            } else if (_selection != null) {
              setState(() => _selection = null);
            } else if (_menu) {
              _setMenu(false);
            } else {
              _stopAloud();
            }
          },
          child: Scaffold(
            key: _themed,
            // A keyboard (Go To, notes) must not shrink the page: that would
            // repaginate the book, and page numbers typed in a dialog would
            // point into the shorter keyboard-sized pages.
            resizeToAvoidBottomInset: false,
            backgroundColor: pal.background,
            body: Listener(
              // Any touch counts as reading, also scrolling and the menus.
              onPointerDown: (_) => _awake(),
              child: Focus(
                autofocus: true,
                onKeyEvent: _focusKey,
                child: LayoutBuilder(
                  builder: (context, box) => _body(box, pal),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BoxConstraints box, ReaderPalette pal) {
    final live = MediaQuery.viewPaddingOf(context);
    // The page keeps its insets while the menu is open, so system bars
    // appearing with the menu never reflow the text underneath.
    if (!_menu || _pagePad == null) _pagePad = live;
    final pad = _pagePad!;
    // The header and status bar grow with the system text size.
    final line = MediaQuery.textScalerOf(context).scale(11.5) * 1.45;
    final headerH = s.header ? line + 10 : 0.0;
    final footerH = s.footer
        ? line + (s.footerItems.contains(FooterItem.progressBar) ? 13.0 : 4.0)
        : 0.0;
    final left = pad.left + s.marginSide, right = pad.right + s.marginSide;
    final top = pad.top + headerH + s.marginTop;
    final bottom = pad.bottom + footerH + s.marginBottom;
    _content = Rect.fromLTRB(
      left,
      top,
      math.max(left + 80, box.maxWidth - right),
      math.max(top + 80, box.maxHeight - bottom),
    );
    _relayout(_content.size, pal);
    final l = _layout;
    final info = _pageInfo;
    final chapterTitle = doc.chapterTitle(
      _chapter,
      _scrollMode ? _offset : info?.start ?? _offset,
    );
    final body = Stack(
      key: _area,
      children: [
        Positioned.fill(
          child: Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent && !_scrollMode) {
                if (event.scrollDelta.dy > 0) {
                  _next();
                } else if (event.scrollDelta.dy < 0) {
                  _previous();
                }
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                final p = _toContent(d.globalPosition);
                final hit = l == null || _scrollMode ? null : l.hit(_page, p);
                if (!_tapText(hit)) _zoneTap(d.globalPosition);
              },
              onLongPressStart: _scrollMode || l == null
                  ? null
                  : (d) =>
                        _selectAt(l.hit(_page, _toContent(d.globalPosition))),
              onLongPressMoveUpdate: _scrollMode || l == null
                  ? null
                  : (d) =>
                        _extendTo(l.hit(_page, _toContent(d.globalPosition))),
              onLongPressEnd: _scrollMode
                  ? null
                  : (_) => setState(() => _selecting = false),
              onScaleStart: _scrollMode
                  ? null
                  : (d) {
                      _dragging = false;
                      _pointers = d.pointerCount;
                      _swipe = Offset.zero;
                      _pinchBase = s.fontSize;
                    },
              onScaleUpdate: _scrollMode
                  ? null
                  : (d) {
                      _pointers = math.max(_pointers, d.pointerCount);
                      if (_pointers >= 2 && _dragging) {
                        // A second finger: put the page back, then pinch.
                        _endDrag(0, cancel: true);
                      }
                      if (_pointers >= 2 && s.pinch) {
                        setState(
                          () => _pinchSize = (_pinchBase! * d.scale)
                              .clamp(10.0, 48.0)
                              .roundToDouble(),
                        );
                      } else {
                        _swipe += d.focalPointDelta;
                        if (_pointers == 1 && (_dragging || _dragTurns)) {
                          _dragTo(_swipe);
                        }
                      }
                    },
              onScaleEnd: _scrollMode
                  ? null
                  : (d) {
                      if (_dragging) {
                        _endDrag(d.velocity.pixelsPerSecond.dx);
                        _pointers = 0;
                        return;
                      }
                      final size = _pinchSize;
                      if (size != null) {
                        setState(() => _pinchSize = null);
                        if (size != s.fontSize) {
                          s.update((s) => s.fontSize = size);
                        }
                      } else if (s.swipe &&
                          _pointers == 1 &&
                          _swipe.dx.abs() > 40 &&
                          _swipe.dx.abs() > _swipe.dy.abs()) {
                        final forward = _swipe.dx < 0;
                        if (forward != (s.tapLayout == TapLayout.inverted)) {
                          _next();
                        } else {
                          _previous();
                        }
                      } else if (_pointers == 1 &&
                          _swipe.dy > 80 &&
                          _swipe.dy.abs() > _swipe.dx.abs() * 2) {
                        _setMenu(true);
                      }
                      _pointers = 0;
                    },
              child: ColoredBox(color: pal.background),
            ),
          ),
        ),
        Positioned.fromRect(
          rect: _content,
          child: l == null
              ? Center(child: CupertinoActivityIndicator(color: pal.muted))
              : _scrollMode
              ? _scrollView(l)
              // Taps reach the reader's gesture layer; screen readers still
              // get the page's text.
              : Semantics(
                  container: true,
                  label: _pageText(l),
                  child: IgnorePointer(child: _pageView(l)),
                ),
        ),
        if (s.header)
          Positioned(
            left: left,
            right: right,
            top: pad.top + 6,
            height: headerH - 6,
            child: IgnorePointer(
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      chapterTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: pal.muted,
                        fontSize: 11.5,
                        fontFamily: 'DM Sans',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_bookmarked)
          Positioned(
            top: 0,
            right: pad.right + 10,
            child: IgnorePointer(
              child: CustomPaint(
                size: const Size(22, 34),
                painter: _DogEarPainter(
                  pal.dark ? pal.muted : const Color(0xFFB4483C),
                ),
              ),
            ),
          ),
        if (s.footer && !_showReturn)
          Positioned(
            left: left,
            right: right,
            bottom: pad.bottom + 6,
            height: footerH - 4,
            child: IgnorePointer(child: _footer()),
          ),
        if (_pinchSize != null)
          Center(
            child: IgnorePointer(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 14,
                  ),
                  child: Text(
                    'Font size ${_pinchSize!.round()}',
                    style: Theme.of(_ctx).textTheme.titleMedium,
                  ),
                ),
              ),
            ),
          ),
        if (_aloud case final aloud? when !_menu)
          Positioned(
            left: 8,
            right: 8,
            bottom: pad.bottom + footerH + 8,
            child: Center(
              child: ReadAloudBar(
                aloud: aloud,
                onVoice: () => showVoiceSheet(_ctx, language: _language),
                onClose: _stopAloud,
              ),
            ),
          ),
        if (_showReturn)
          Positioned(
            left: 0,
            right: 0,
            // In the band below the text, standing in for the status bar,
            // so it doesn't cover the last line.
            bottom:
                pad.bottom +
                math.max(0.0, (footerH + s.marginBottom - _returnHeight) / 2),
            child: Center(
              child: InputChip(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                avatar: const Icon(CupertinoIcons.arrow_uturn_left, size: 16),
                label: const Text('Back to where you were'),
                onPressed: () {
                  final back = _returnTo!;
                  setState(() => _returnTo = null);
                  _goTo(back.$1, back.$2, remember: false);
                },
                deleteButtonTooltipMessage: 'Dismiss',
                onDeleted: () => setState(() => _returnTo = null),
              ),
            ),
          ),
        if (_selection != null && !_selecting) _selectionBar(live),
        if (_menu) ..._menus(live, chapterTitle),
      ],
    );
    final placeholder = widget.placeholder;
    if (l != null) _laidOut = true;
    return Stack(
      children: [
        Positioned.fill(
          child: RepaintBoundary(key: _shot, child: body),
        ),
        // The saved page or a skeleton until the first page is laid out.
        if (!_laidOut && placeholder != null)
          Positioned.fill(child: placeholder),
      ],
    );
  }

  /// Whether "Back to where you were" shows (in place of the status bar).
  bool get _showReturn =>
      _returnTo != null && !_menu && _selection == null && _aloud == null;

  /// About how tall the compact return pill is.
  static const _returnHeight = 32.0;

  /// Where the slider is being dragged to, while it is.
  final _scrub = ValueNotifier<double?>(null);

  List<Widget> _menus(EdgeInsets pad, String chapterTitle) {
    final p = Palette.of(_ctx);
    final pages = _counted && !_scrollMode
        ? 'Page $_bookPage of $_bookPages'
        : _scrollMode
        ? 'Chapter ${_chapter + 1} of ${doc.chapters.length}'
        : 'Page ${_page + 1} of ${_layout?.pages.length ?? '…'} in chapter';
    final state = _state!;
    final title = TextStyles.headline.copyWith(color: p.label);
    final small = TextStyles.caption1.copyWith(color: p.secondaryLabel);
    // Bar text grows with the text size, up to 1.5x.
    Widget clamp(Widget child) =>
        MediaQuery.withClampedTextScaling(maxScaleFactor: 1.5, child: child);
    return [
      // Top: close on the leading edge, the book in the middle, and search
      // and bookmark grouped on the trailing edge.
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: clamp(
          GlassBar(
            child: Padding(
              padding: EdgeInsets.only(
                top: pad.top,
                left: pad.left + 4,
                right: pad.right + 4,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Close book',
                      icon: const Icon(CupertinoIcons.xmark),
                      // pop, not maybePop: the PopScope blocks popping while
                      // the menu is open, and this button only shows then,
                      // so maybePop would only close the menu.
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            doc.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: title,
                          ),
                          Text(
                            chapterTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: small,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Read aloud',
                      icon: const Icon(CupertinoIcons.headphones),
                      onPressed: _listen,
                    ),
                    IconButton(
                      tooltip: 'Search in book',
                      icon: const Icon(CupertinoIcons.search),
                      onPressed: _search,
                    ),
                    IconButton(
                      tooltip: _bookmarked
                          ? 'Remove bookmark'
                          : 'Bookmark this page',
                      icon: Icon(
                        _bookmarked
                            ? CupertinoIcons.bookmark_fill
                            : CupertinoIcons.bookmark,
                      ),
                      onPressed: _toggleBookmark,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
      // Bottom: contents, the scrubber, Themes & Settings and More.
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: clamp(
          GlassBar(
            child: Padding(
              padding: EdgeInsets.only(
                bottom: pad.bottom + 4,
                left: pad.left + 4,
                right: pad.right + 4,
                top: 8,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // While scrubbing, the place the slider would go to; the
                  // slider has no bubble to cover this line.
                  ValueListenableBuilder(
                    valueListenable: _scrub,
                    builder: (context, scrub, _) {
                      final (c, o) = scrub == null ? (0, 0) : doc.locate(scrub);
                      return Text(
                        scrub == null
                            ? '$pages · ${(_shownProgress * 100).toStringAsFixed(1)}%'
                            : '${(scrub * 100).round()}% · '
                                  '${doc.chapterTitle(c, o)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: scrub == null
                            ? small
                            : small.copyWith(fontWeight: FontWeight.w600),
                      );
                    },
                  ),
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Contents',
                        icon: const Icon(CupertinoIcons.list_bullet),
                        onPressed: () => _navigate(0),
                      ),
                      Expanded(child: _Skimmer(this)),
                      IconButton(
                        tooltip: 'Themes & Settings',
                        icon: const Icon(CupertinoIcons.textformat_size),
                        onPressed: _themes,
                      ),
                      PopupMenuButton<String>(
                        popUpAnimationStyle: _motion,
                        tooltip: 'More',
                        icon: const Icon(CupertinoIcons.ellipsis_circle),
                        onSelected: (v) => switch (v) {
                          'notes' => _navigate(1),
                          'goto' => _goToDialog(),
                          'previous' => _goTo(_chapter - 1, 0, remember: false),
                          'next' => _goTo(_chapter + 1, 0, remember: false),
                          'stats' => _stats(),
                          'info' => _info(),
                          'export' => _exportNotes(),
                          _ => null,
                        },
                        itemBuilder: (_) => [
                          const PopupMenuItem(
                            value: 'notes',
                            child: Text('Bookmarks & Highlights'),
                          ),
                          const PopupMenuItem(
                            value: 'goto',
                            child: Text('Go to Page or %'),
                          ),
                          PopupMenuItem(
                            value: 'previous',
                            enabled: _chapter > 0,
                            child: const Text('Previous Chapter'),
                          ),
                          PopupMenuItem(
                            value: 'next',
                            enabled: _chapter + 1 < doc.chapters.length,
                            child: const Text('Next Chapter'),
                          ),
                          const PopupMenuItem(
                            value: 'stats',
                            child: Text('Reading Statistics'),
                          ),
                          const PopupMenuItem(
                            value: 'info',
                            child: Text('Book Information'),
                          ),
                          PopupMenuItem(
                            value: 'export',
                            enabled: state.highlights.isNotEmpty,
                            child: const Text('Copy Highlights & Notes'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ];
  }

  /// The selected text's bounds on screen (paged view), for placing the
  /// selection menu next to it.
  Rect? _selectionRect() {
    final sel = _selection, l = _layout, info = _pageInfo;
    if (sel == null || l == null || info == null || _scrollMode) return null;
    if (sel.$1 != _chapter) return null;
    Rect? box;
    for (final slice in info.slices) {
      final lb = l.blocks[slice.block];
      final painter = lb.painter;
      if (painter == null) continue;
      final start = lb.block.charStart, end = start + lb.block.length;
      if (sel.$3 <= start || sel.$2 >= end) continue;
      final boxes = painter.getBoxesForSelection(
        TextSelection(
          baseOffset: lb.localToPainter(math.max(sel.$2, start) - start),
          extentOffset: lb.localToPainter(math.min(sel.$3, end) - start),
        ),
      );
      for (final b in boxes) {
        final r = b.toRect().shift(Offset(lb.left, slice.y - slice.top));
        if (r.bottom < slice.y || r.top > slice.y + slice.bottom - slice.top) {
          continue;
        }
        box = box == null ? r : box.expandToInclude(r);
      }
    }
    return box?.shift(_content.topLeft);
  }

  /// The edit menu for selected text, placed just above the selection (or
  /// below it near the top of the page), like the system menu on iPhone.
  Widget _selectionBar(EdgeInsets pad) {
    final text = _selectedText;
    final scaler = MediaQuery.textScalerOf(_ctx);
    final screen = MediaQuery.sizeOf(_ctx);
    final anchor = _selectionRect();
    // Holding a single word shows its definition above the actions.
    final word = s.holdToDefine ? Dictionary.lookupText(text, words: 1) : null;
    final width = math.min(440.0, screen.width - 24 - pad.left - pad.right);
    // Every action fits on screen at once: a grid of tiles, four to a row
    // on a phone, rather than a row to scroll through.
    const actionCount = 7;
    final columns = (width / 84).floor().clamp(3, actionCount);
    final rows = (actionCount / columns).ceil();
    final tileHeight = math.max(minTarget + 4, scaler.scale(13) * 1.3 + 34);
    final menuHeight = rows * tileHeight + 8;
    final height = menuHeight + (word == null ? 0 : scaler.scale(76));
    double? top, bottom;
    if (anchor == null) {
      bottom = pad.bottom + 40;
    } else if (anchor.top - height - 12 > pad.top + 8) {
      bottom = screen.height - anchor.top + 12;
    } else {
      top = math.min(anchor.bottom + 12, screen.height - height - 24);
    }
    const ink = Color(0xFF2C2C2E);
    final foreground = palette.eink ? palette.text : Colors.white;
    final tileWidth = (width - 8) / columns;
    Widget action(IconData icon, String label, VoidCallback onTap) => SizedBox(
      width: tileWidth,
      height: tileHeight,
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          // Dark ink normally; on e-ink the menu is the page color.
          foregroundColor: foreground,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          textStyle: TextStyles.caption1.copyWith(fontWeight: FontWeight.w500),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 20),
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
    final rule = palette.eink ? palette.text : Colors.white24;
    final actions = [
      action(CupertinoIcons.doc_on_doc, 'Copy', () {
        Clipboard.setData(ClipboardData(text: text));
        setState(() => _selection = null);
        _toast('Copied');
      }),
      action(Icons.border_color_outlined, 'Highlight', () => _highlight()),
      action(CupertinoIcons.text_bubble, 'Note', () => _highlight(note: true)),
      action(CupertinoIcons.book, 'Look Up', () => _lookUp(text, 'dictionary')),
      action(Icons.translate, 'Translate', () => _lookUp(text, 'translate')),
      action(CupertinoIcons.search, 'Search', () {
        setState(() => _selection = null);
        _search(initial: text);
      }),
      action(
        CupertinoIcons.globe,
        'Wikipedia',
        () => _lookUp(text, 'wikipedia'),
      ),
    ];
    assert(actions.length == actionCount);
    return Positioned(
      left: 12 + pad.left,
      right: 12 + pad.right,
      top: top,
      bottom: bottom,
      child: Center(
        child: Material(
          color: palette.eink ? palette.background : ink,
          elevation: palette.eink ? 0 : 8,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: palette.eink
                ? BorderSide(color: palette.text)
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: Theme(
            data: palette.eink
                ? Theme.of(_ctx).copyWith(
                    textButtonTheme: TextButtonThemeData(
                      style: TextButton.styleFrom(
                        foregroundColor: palette.text,
                      ),
                    ),
                  )
                : Theme.of(_ctx),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (word != null) ...[
                  SizedBox(
                    width: width,
                    child: DefinitionPreview(
                      word: word,
                      language: _language,
                      color: foreground,
                      onOpen: () => _lookUp(text, 'dictionary'),
                      onSpeak: _say,
                      book: doc.title,
                    ),
                  ),
                  Container(width: width, height: .5, color: rule),
                ],
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: SizedBox(
                    width: width - 8,
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      children: actions,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Read Aloud.

  /// Starts reading aloud from the top of the page.
  void _listen() {
    _setMenu(false);
    if (_aloud != null) {
      _aloud!.play();
      return;
    }
    final aloud = ReadAloud(
      chapters: () => [for (final c in doc.chapters) c.plainText],
      engine: Speech.instance.engine,
      ranges: (c) {
        final clips = doc.chapters[c].overlay;
        return clips.isEmpty
            ? null
            : [for (final clip in clips) (start: clip.start, end: clip.end)];
      },
      voiceAt: (c, start) {
        final clip = doc.chapters[c].overlay
            .where((clip) => clip.start == start)
            .firstOrNull;
        if (clip == null) return null;
        final recording = _recording ??= RecordedSpeech(
          (path) => doc.resource(path),
        );
        return recording
          ..selected = clip
          ..rate = Speech.instance.rate;
      },
      onError: (_) => _toast(
        'Read Aloud stopped: the voice isn’t available. Try another voice.',
      ),
    );
    aloud.addListener(_aloudChanged);
    aloud.spokenTo.addListener(_aloudSpoke);
    _aloudNote = ReadAloudNotification(
      onButton: (button) => switch (button) {
        'play' => _aloud?.play(),
        'pause' => _aloud?.pause(),
        'next' => _aloud?.skip(1),
        'stop' => _stopAloud(),
        _ => null,
      },
    );
    setState(() => _aloud = aloud);
    _syncVolume();
    final info = _scrollMode ? null : _pageInfo;
    aloud.start(_chapter, info?.start ?? _offset);
  }

  /// Follows what's being read: highlights it and turns to its page.
  void _aloudChanged() {
    final aloud = _aloud;
    if (aloud == null || !mounted) return;
    final at = aloud.current;
    _aloudNote?.show(
      title: doc.title,
      text: at == null ? '' : doc.chapterTitle(at.chapter, at.start),
      playing: aloud.playing,
    );
    if (at != null && at != _followed) {
      _followed = at;
      final info = _scrollMode ? null : _pageInfo;
      final shown =
          at.chapter == _chapter &&
          (_scrollMode ||
              (info != null && at.start >= info.start && at.start < info.end));
      // Not while text is selected, so the menu stays put.
      if (!shown && _selection == null) {
        _goTo(at.chapter, at.start, remember: false);
        return;
      }
    }
    setState(() {});
  }

  /// A sentence that runs onto the next page: turns the page when the
  /// voice gets there, if the page it started on is the one showing.
  void _aloudSpoke() {
    final aloud = _aloud;
    final at = aloud?.current;
    final to = aloud?.spokenTo.value;
    if (at == null || to == null || !mounted || _scrollMode) return;
    if (_selection != null || at.chapter != _chapter) return;
    final info = _pageInfo;
    if (info == null) return;
    if (at.start < info.end && to >= info.end && to < at.end) {
      _goTo(at.chapter, to, remember: false);
    }
  }

  void _stopAloud({bool rebuild = true}) {
    final aloud = _aloud;
    if (aloud == null) return;
    aloud.removeListener(_aloudChanged);
    aloud.spokenTo.removeListener(_aloudSpoke);
    aloud.dispose();
    unawaited(_recording?.dispose());
    _recording = null;
    _aloudNote?.dispose();
    _aloudNote = null;
    _followed = null;
    _aloud = null;
    _syncVolume();
    if (rebuild && mounted) setState(() {});
  }

  /// Reads a word and its definition aloud, pausing the book.
  Future<void> _say(String text) async {
    await _aloud?.pause();
    try {
      await Speech.instance.say(text);
    } catch (_) {
      if (mounted) _toast('The voice isn’t available. Try another voice.');
    }
  }

  /// The book's language code, for the dictionary.
  String get _language {
    final lang = doc.language.split('-').first.toLowerCase();
    return RegExp(r'^[a-z]{2,3}$').hasMatch(lang) ? lang : 'en';
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _rebuild() => setState(() {});
}

/// App theme recolored so menus and sheets sit naturally on the page color.
ThemeData _readerTheme(ReaderPalette pal, {bool eink = false}) {
  final base = novelTheme(
    pal.dark ? Brightness.dark : Brightness.light,
    ereader: pal.eink,
  );
  if (pal.eink) return base;
  final themed = _pageTheme(base, pal, eink);
  return eink ? withoutMotion(themed) : themed;
}

ThemeData _pageTheme(ThemeData base, ReaderPalette pal, bool eink) {
  Color tint(double a) =>
      Color.alphaBlend(pal.text.withValues(alpha: a), pal.background);
  final colors = base.colorScheme.copyWith(
    surface: tint(.03),
    surfaceContainerLowest: pal.background,
    surfaceContainerLow: tint(.04),
    surfaceContainer: tint(.06),
    surfaceContainerHigh: tint(.09),
    surfaceContainerHighest: tint(.12),
    onSurface: pal.text,
    onSurfaceVariant: pal.muted,
    outlineVariant: tint(.18),
  );
  final app = Palette.ofTheme(base);
  // Menus, sheets and the glass bars take their colors from the page.
  final page = Palette(
    dark: pal.dark,
    background: tint(.03),
    cell: tint(.06),
    elevated: tint(.05),
    label: pal.text,
    secondaryLabel: pal.muted,
    tertiaryLabel: pal.muted.withValues(alpha: .6),
    separator: pal.text.withValues(alpha: .16),
    fill: pal.text.withValues(alpha: .08),
    accent: app.accent,
    onAccent: app.onAccent,
    destructive: app.destructive,
    bar: tint(.05).withValues(alpha: .86),
    epaper: eink,
  );
  return base.copyWith(
    colorScheme: colors.copyWith(
      surfaceContainerLow: page.cell,
      surfaceContainerHigh: page.elevated,
    ),
    extensions: [PaletteExtension(page)],
    bottomSheetTheme: base.bottomSheetTheme.copyWith(
      backgroundColor: page.elevated,
      modalBackgroundColor: page.elevated,
    ),
    dialogTheme: DialogThemeData(backgroundColor: colors.surfaceContainerHigh),
    popupMenuTheme: PopupMenuThemeData(color: colors.surfaceContainerHigh),
  );
}

/// Book-wide progress slider that previews the destination while dragging.
class _Skimmer extends StatefulWidget {
  const _Skimmer(this.reader);
  final _ReaderScreenState reader;
  @override
  State<_Skimmer> createState() => _SkimmerState();
}

class _SkimmerState extends State<_Skimmer> {
  double? _value;
  @override
  Widget build(BuildContext context) {
    final r = widget.reader;
    final value = _value ?? r._progress;
    return Slider(
      value: value.clamp(0.0, 1.0),
      divisions: 1000,
      semanticFormatterCallback: (v) {
        final (c, o) = r.doc.locate(v);
        return '${(v * 100).round()}%, ${r.doc.chapterTitle(c, o)}';
      },
      onChanged: (v) {
        setState(() => _value = v);
        r._scrub.value = v;
      },
      onChangeEnd: (v) {
        setState(() => _value = null);
        r._scrub.value = null;
        final (c, o) = r.doc.locate(v);
        r._goTo(c, o);
      },
    );
  }
}

class _ProgressPainter extends CustomPainter {
  _ProgressPainter(this.progress, this.ticks, this.palette);
  final double progress;
  final List<double> ticks;
  final ReaderPalette palette;
  @override
  void paint(Canvas canvas, Size size) {
    final track = Paint()..color = palette.muted.withValues(alpha: .25);
    final fill = Paint()..color = palette.muted;
    final y = size.height / 2;
    canvas.drawRRect(
      RRect.fromLTRBR(0, y - 1, size.width, y + 1, const Radius.circular(1)),
      track,
    );
    canvas.drawRRect(
      RRect.fromLTRBR(
        0,
        y - 1,
        size.width * progress,
        y + 1,
        const Radius.circular(1),
      ),
      fill,
    );
    if (ticks.length < 120) {
      final tick = Paint()
        ..color = palette.muted.withValues(alpha: .6)
        ..strokeWidth = 1;
      for (final t in ticks.skip(1)) {
        canvas.drawLine(
          Offset(size.width * t, 0),
          Offset(size.width * t, size.height),
          tick,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ProgressPainter old) =>
      old.progress != progress || old.palette != palette;
}

class _DogEarPainter extends CustomPainter {
  _DogEarPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(size.width / 2, size.height * .75)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_DogEarPainter old) => old.color != color;
}
