import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'book_files.dart';
import 'reader_settings.dart';

/// A picture of the last page shown in a book, so reopening it can show
/// that page at once while the book loads. Only used when the screen size,
/// typesetting and page colors still match.
class PageSnapshot {
  PageSnapshot._(this.bookId, this.image, this.meta);
  final String bookId;
  final ui.Image image;
  final Map<String, dynamic> meta;

  static const _folder = 'page-snapshots';

  /// The most recent snapshot, kept decoded so the reader can show it on
  /// its first frame. One book at a time.
  static PageSnapshot? _last;
  static Future<PageSnapshot?>? _loading;
  static String? _loadingId;

  /// Settings read for the placeholder, reused so it can draw at once.
  static ReaderSettings? lastSettings;

  static String _name(String bookId) {
    // FNV-1a, so file names stay short and stable for long book URLs.
    var hash = 0x811c9dc5;
    for (final unit in utf8.encode(bookId)) {
      hash = ((hash ^ unit) * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// The snapshot for [bookId] if it is already decoded.
  static PageSnapshot? peek(String bookId) =>
      _last?.bookId == bookId ? _last : null;

  /// Reads and decodes the saved snapshot for [bookId], if any.
  static Future<PageSnapshot?> load(String bookId) {
    final ready = peek(bookId);
    if (ready != null) return Future.value(ready);
    if (_loadingId == bookId && _loading != null) return _loading!;
    _loadingId = bookId;
    return _loading = () async {
      try {
        final name = _name(bookId);
        final metaBytes = await readData(_folder, '$name.json');
        final png = await readData(_folder, '$name.png');
        if (metaBytes == null || png == null) return null;
        final meta = jsonDecode(utf8.decode(metaBytes)) as Map<String, dynamic>;
        if (meta['book'] != bookId) return null;
        final codec = await ui.instantiateImageCodec(png);
        final frame = await codec.getNextFrame();
        codec.dispose();
        final snap = PageSnapshot._(bookId, frame.image, meta);
        _keep(snap);
        return snap;
      } catch (_) {
        return null;
      } finally {
        if (_loadingId == bookId) {
          _loading = null;
          _loadingId = null;
        }
      }
    }();
  }

  static void _keep(PageSnapshot snap) {
    final old = _last;
    _last = snap;
    if (old != null && !identical(old.image, snap.image)) {
      // Painted frames may still hold it; let them finish first.
      WidgetsBinding.instance.addPostFrameCallback((_) => old.image.dispose());
    }
  }

  /// Captures [boundary] as the book's snapshot.
  static Future<void> capture(
    String bookId,
    RenderRepaintBoundary boundary, {
    required double pixelRatio,
    required Map<String, Object?> meta,
  }) async {
    final image = await boundary.toImage(pixelRatio: pixelRatio);
    final data = {...meta, 'book': bookId};
    _keep(PageSnapshot._(bookId, image, data));
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) return;
      final name = _name(bookId);
      await saveData(
        _folder,
        '$name.png',
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
      await saveData(
        _folder,
        '$name.json',
        Uint8List.fromList(utf8.encode(jsonEncode(data))),
      );
    } catch (_) {}
  }

  /// Whether this picture matches how the page would be drawn now.
  bool fits({
    required Size size,
    required double pixelRatio,
    required String layoutKey,
    required String palette,
  }) =>
      (meta['w'] as num?)?.toDouble() == size.width &&
      (meta['h'] as num?)?.toDouble() == size.height &&
      (meta['dpr'] as num?)?.toDouble() == pixelRatio &&
      meta['layout'] == layoutKey &&
      meta['palette'] == palette;
}

/// Shown while a book opens: the last page the reader saw, or a skeleton
/// page in the reader's own font size, margins and colors.
class ReaderPlaceholder extends StatefulWidget {
  const ReaderPlaceholder({
    super.key,
    required this.bookId,
    this.ereaderApp = false,
    this.useSnapshot = true,
  });
  final String bookId;
  final bool ereaderApp;

  /// False when the book opens somewhere other than where it was left.
  final bool useSnapshot;

  /// Loads the reader settings and the book's snapshot, so the
  /// placeholder's first frame is already the page. Waits briefly at most.
  static Future<void> prepare(String bookId, {bool snapshot = true}) async {
    try {
      await Future.wait([
        if (snapshot) PageSnapshot.load(bookId),
        if (PageSnapshot.lastSettings == null)
          ReaderSettings.load().then(
            (settings) => PageSnapshot.lastSettings ??= settings,
          ),
      ]).timeout(const Duration(milliseconds: 300));
    } catch (_) {}
  }

  @override
  State<ReaderPlaceholder> createState() => _ReaderPlaceholderState();
}

class _ReaderPlaceholderState extends State<ReaderPlaceholder> {
  ReaderSettings? _settings = PageSnapshot.lastSettings;
  PageSnapshot? _snap;

  @override
  void initState() {
    super.initState();
    if (widget.useSnapshot) {
      _snap = PageSnapshot.peek(widget.bookId);
      if (_snap == null) {
        PageSnapshot.load(widget.bookId).then((snap) {
          if (mounted && snap != null) setState(() => _snap = snap);
        });
      }
    }
    if (_settings == null) {
      ReaderSettings.load().then((settings) {
        PageSnapshot.lastSettings ??= settings;
        if (mounted) setState(() => _settings = settings);
      }, onError: (Object _) {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (settings == null) {
      return ColoredBox(color: Theme.of(context).scaffoldBackgroundColor);
    }
    final palette = resolvePalette(
      settings.palette,
      dark: dark,
      ereaderApp: widget.ereaderApp,
    );
    final size = MediaQuery.sizeOf(context);
    final snap = _snap;
    final Widget child;
    if (snap != null &&
        snap.fits(
          size: size,
          pixelRatio: MediaQuery.devicePixelRatioOf(context),
          layoutKey: settings.layoutKey,
          palette: palette.label,
        )) {
      child = RawImage(
        image: snap.image,
        width: size.width,
        height: size.height,
        fit: BoxFit.fill,
        filterQuality: FilterQuality.none,
      );
    } else {
      child = CustomPaint(
        size: size,
        painter: _SkeletonPainter(
          settings: settings,
          palette: palette,
          padding: MediaQuery.viewPaddingOf(context),
          line: MediaQuery.textScalerOf(context).scale(11.5) * 1.45,
          seed: widget.bookId.hashCode,
        ),
      );
    }
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: palette.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: Semantics(
        label: 'Opening the book',
        child: ColoredBox(color: palette.background, child: child),
      ),
    );
  }
}

/// Lines of text drawn as soft bars where the book's text will appear.
class _SkeletonPainter extends CustomPainter {
  _SkeletonPainter({
    required this.settings,
    required this.palette,
    required this.padding,
    required this.line,
    required this.seed,
  });
  final ReaderSettings settings;
  final ReaderPalette palette;
  final EdgeInsets padding;
  final double line;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final s = settings;
    final headerH = s.header ? line + 10 : 0.0;
    final footerH = s.footer
        ? line + (s.footerItems.contains(FooterItem.progressBar) ? 13.0 : 4.0)
        : 0.0;
    final left = padding.left + s.marginSide;
    final right = size.width - padding.right - s.marginSide;
    final top = padding.top + headerH + s.marginTop;
    final bottom = size.height - padding.bottom - footerH - s.marginBottom;
    final width = right - left;
    if (width <= 0 || bottom <= top) return;
    final paint = Paint()
      ..color = palette.text.withValues(alpha: palette.eink ? .14 : .08);
    final em = s.fontSize;
    final step = em * s.lineHeight;
    final bar = em * .52;
    final radius = Radius.circular(bar / 2);
    void draw(double x, double y, double w, [double h = 0]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, w, h == 0 ? bar : h),
          h == 0 ? radius : Radius.circular(h / 2),
        ),
        paint,
      );
    }

    final small = line * .5;
    if (s.header) {
      draw(left, padding.top + 6 + (line - small) / 2, width * .38, small);
    }
    if (s.footer) {
      final y = size.height - padding.bottom - footerH;
      draw(left + width * .22, y + (line - small) / 2, width * .56, small);
    }
    final random = math.Random(seed);
    final indent = em * s.indent;
    var y = top + (step - bar) / 2;
    while (y + bar <= bottom) {
      final lines = 3 + random.nextInt(5);
      for (var i = 0; i < lines && y + bar <= bottom; i++) {
        final first = i == 0 && s.indent > 0 ? indent : 0.0;
        final last = i == lines - 1;
        final w = last ? width * (.25 + random.nextDouble() * .55) : width;
        draw(left + first, y, math.max(0, w - first));
        y += step;
      }
      y += em * s.paragraphSpacing;
    }
  }

  @override
  bool shouldRepaint(_SkeletonPainter old) =>
      old.settings.layoutKey != settings.layoutKey ||
      old.palette != palette ||
      old.padding != padding ||
      old.line != line;
}
