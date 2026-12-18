import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'novel_service.dart';

class NovelChapter {
  const NovelChapter(this.title, this.content, this.url, this.next);
  final String title;
  final String content;
  final Uri url;
  final Uri? next;
}

/// Add a site's parser here and register it in [extractorFor].
abstract class SiteExtractor {
  const SiteExtractor();

  /// The site's name for messages.
  String get name;

  /// Sites that ask every visitor to pass a human check (Cloudflare) are
  /// loaded through the in-app browser instead of plain requests.
  bool get needsBrowser => false;

  /// Sites that publish their own EPUB: Moonleaf downloads that file instead
  /// of collecting chapters.
  bool get officialEpub => false;

  /// Sites whose books are finished when published: they never gain
  /// chapters, so checking every book for new chapters skips them.
  bool get complete => false;

  Map<String, String> get requestHeaders => const {};

  /// The address to request for a page (for example with consent flags).
  Uri fetchUrl(Uri url) => url;

  /// The official EPUB file linked from a book page.
  Uri? epubLink(String source, Uri page) => null;
  BookMetadata book(String source, Uri url);
  NovelChapter chapter(String source, Uri url, int number);

  /// Whether [url] is a chapter page rather than the novel's main page.
  bool isChapter(Uri url);

  /// The novel's main page when the chapter address alone is enough.
  Uri? novelFromPath(Uri chapter) => null;

  /// The novel's main page as linked from a downloaded chapter page.
  Uri? novelFromChapter(String source, Uri chapter);
}

/// [base]'s site with a new path and no query or fragment.
Uri _page(Uri base, String path) => Uri(
  scheme: base.scheme,
  host: base.host,
  port: base.hasPort ? base.port : null,
  path: path,
);

List<String> _segments(Uri url) =>
    url.pathSegments.where((s) => s.isNotEmpty).toList();

/// The page a breadcrumb trail (schema.org BreadcrumbList) links to just
/// above the current page, or null.
Uri? _breadcrumbParent(Document doc, Uri url, bool Function(Uri) accept) {
  for (final data in structuredData(doc)) {
    if (data['@type'] != 'BreadcrumbList') continue;
    final items =
        (data['itemListElement'] as List? ?? [])
            .whereType<Map<String, dynamic>>()
            .toList()
          ..sort(
            (a, b) => ((a['position'] as num?) ?? 0).compareTo(
              (b['position'] as num?) ?? 0,
            ),
          );
    for (final item in items.reversed) {
      final link = resolveLink(url, valueText(item['item'], '@id'));
      if (link != null && accept(link)) return link;
    }
  }
  return null;
}

SiteExtractor extractorFor(Uri url) {
  if (!['http', 'https'].contains(url.scheme) || url.userInfo.isNotEmpty) {
    throw const ApiException('Enter an HTTP or HTTPS novel URL.');
  }
  switch (url.host.toLowerCase().replaceFirst(RegExp(r'^(www|m)\.'), '')) {
    case 'roliascan.com':
      return const RoliaExtractor();
    case 'indratranslations.com':
      return const IndraExtractor();
    case 'novelsworld.org':
      return const NovelsWorldExtractor();
    case 'royalroad.com':
      return const RoyalRoadExtractor();
    case 'scribblehub.com':
      return const ScribbleHubExtractor();
    case 'fanfiction.net' || 'fictionpress.com':
      return const FanFictionExtractor();
    case 'archiveofourown.org' || 'ao3.org':
      return const Ao3Extractor();
    case 'standardebooks.org':
      return const StandardEbooksExtractor();
    case 'novellunar.com':
      return const NovellunarExtractor();
    case 'en-thunderscans.com':
      return const ThunderscansExtractor();
    default:
      throw const ApiException(
        'This site is not supported yet. Try Royal Road, Scribble Hub, '
        'FanFiction.net, AO3, Standard Ebooks, RoliaScan, Indra Translations, '
        'Novels World, Novellunar or Thunderscans.',
      );
  }
}

Uri? resolveLink(Uri base, String? href) {
  if (href == null || href.trim().isEmpty || href.startsWith('#')) return null;
  final url = base.resolve(href.trim());
  return ['http', 'https'].contains(url.scheme) ? url.removeFragment() : null;
}

List<Map<String, dynamic>> structuredData(Document doc) {
  final result = <Map<String, dynamic>>[];
  void visit(dynamic value) {
    if (value is List) {
      for (final item in value) {
        visit(item);
      }
    }
    if (value is Map<String, dynamic>) {
      result.add(value);
      visit(value['@graph']);
    }
  }

  for (final script in doc.querySelectorAll(
    'script[type="application/ld+json"]',
  )) {
    try {
      visit(jsonDecode(script.text));
    } on FormatException {
      /* Ignore malformed site metadata. */
    }
  }
  return result;
}

String valueText(dynamic value, String key) {
  if (value is String) return value;
  if (value is List) {
    return value
        .map((v) => valueText(v, key))
        .where((s) => s.isNotEmpty)
        .join(', ');
  }
  if (value is Map) return valueText(value[key], key);
  return '';
}

NovelChapter parseChapter(
  Document doc,
  Uri url,
  int number,
  String selector,
  Element? next, {
  String? title,
}) {
  final content = doc.querySelector(selector);
  if (content == null) {
    throw const ApiException(
      'No readable chapter text found. This chapter may be restricted or image-only.',
    );
  }
  for (final element in content.querySelectorAll(
    'script,style,iframe,form,.rolia-ad-slot',
  )) {
    element.remove();
  }
  if (content.text.trim().isEmpty) {
    throw const ApiException('This chapter has no readable text.');
  }
  final heading = (title ?? doc.querySelector('h1')?.text ?? '').trim();
  return NovelChapter(
    heading.isEmpty ? 'Chapter $number' : heading,
    content.innerHtml,
    url,
    resolveLink(url, next?.attributes['href']),
  );
}

class IndraExtractor extends SiteExtractor {
  const IndraExtractor();
  @override
  String get name => 'Indra Translations';

  // The reader returns 404 for the default HTTP client user agent.
  @override
  Map<String, String> get requestHeaders => const {'User-Agent': 'Mozilla/5.0'};

  @override
  bool isChapter(Uri url) {
    final parts = _segments(url);
    return parts.length == 2 && parts[1].contains('-chapter-');
  }

  @override
  Uri? novelFromPath(Uri chapter) => isChapter(chapter)
      ? _page(chapter, '/${_segments(chapter).first}/')
      : null;

  @override
  Uri? novelFromChapter(String source, Uri chapter) => novelFromPath(chapter);

  @override
  BookMetadata book(String source, Uri url) {
    final doc = html.parse(source);
    final first = resolveLink(
      url,
      doc
          .querySelectorAll('.td-story-actions a[href]')
          .where((a) => a.querySelector('.fa-book-open') != null)
          .firstOrNull
          ?.attributes['href'],
    );
    final title = _text(doc.querySelector('h1.story-main-title'));
    if (title.isEmpty ||
        first == null ||
        !isChapter(first) ||
        !sameNovel(first, first) ||
        _segments(url).isEmpty ||
        _segments(url).first != _segments(first).first) {
      throw const ApiException(
        'Indra Translations book title or first chapter link is missing.',
      );
    }
    final synopsis = doc.querySelector('#story-synopsis');
    final paragraphs = synopsis?.querySelectorAll('p') ?? <Element>[];
    return BookMetadata(
      title: title,
      author: _text(doc.querySelector('.story-meta-list a[href*="/tac-gia/"]')),
      firstChapter: first.toString(),
      coverUrl: resolveLink(
        url,
        doc.querySelector('meta[property="og:image"]')?.attributes['content'],
      )?.toString(),
      description: paragraphs.isEmpty
          ? _text(synopsis)
          : paragraphs.map(_text).join(' '),
    );
  }

  @override
  NovelChapter chapter(String source, Uri url, int number) {
    final doc = html.parse(source);
    if (doc.querySelector('#vip-gate-area, .gd-vip-gate') != null) {
      throw const ApiException(
        'This Indra Translations chapter is premium or requires login; '
        'only publicly readable chapters can be downloaded.',
      );
    }
    final content = doc.querySelector('#chapter-content-text');
    if (content == null) {
      throw const ApiException('Indra Translations chapter text is missing.');
    }
    for (final e in content.querySelectorAll(
      'script,style,iframe,form,.td-ad-container,.adsbygoogle,'
      '.td-s-noise,.td-s-para-noise,.td-hidden-watermark,'
      '.td-copy-honeypot,.td-canary-trap,[aria-hidden="true"],[hidden]',
    )) {
      e.remove();
    }
    // Match the order shown by the site's flex layout, not its shuffled DOM.
    for (final flow in content.querySelectorAll('.td-reading-flow')) {
      final children = flow.children.toList();
      double order(Element e) =>
          double.tryParse(e.attributes['data-order'] ?? '') ?? double.nan;
      if (children.any((e) => !order(e).isFinite)) {
        throw const ApiException(
          'Indra Translations paragraph order is missing or invalid.',
        );
      }
      children.sort((a, b) => order(a).compareTo(order(b)));
      for (final child in children) {
        child.remove();
        flow.append(child);
      }
    }
    final next = doc.querySelector('a.btn-next-chap[href]:not(.disabled)');
    final chapter = parseChapter(
      doc,
      url,
      number,
      '#chapter-content-text',
      next,
      title: _text(doc.querySelector('#chapter-heading, h1.chapter-title')),
    );
    if (chapter.next != null && !sameNovel(url, chapter.next!)) {
      throw const ApiException(
        'Indra Translations next link leaves this novel.',
      );
    }
    return chapter;
  }
}

class NovelsWorldExtractor extends SiteExtractor {
  const NovelsWorldExtractor();
  @override
  String get name => 'Novels World';

  @override
  bool isChapter(Uri url) {
    final parts = _segments(url);
    return parts.length == 3 && parts[0] == 'novel';
  }

  @override
  Uri? novelFromPath(Uri chapter) => isChapter(chapter)
      ? _page(chapter, '/novel/${_segments(chapter)[1]}')
      : null;

  @override
  Uri? novelFromChapter(String source, Uri chapter) => novelFromPath(chapter);

  @override
  BookMetadata book(String source, Uri url) {
    final doc = html.parse(source);
    final first = resolveLink(
      url,
      doc
          .querySelectorAll('a[href*="/novel/"]')
          .where((a) => _text(a) == 'Start Reading')
          .firstOrNull
          ?.attributes['href'],
    );
    final title = _text(doc.querySelector('h1'));
    final parts = _segments(url);
    if (title.isEmpty ||
        first == null ||
        !isChapter(first) ||
        !sameNovel(first, first) ||
        parts.length < 2 ||
        parts[0] != 'novel' ||
        parts[1] != _segments(first)[1]) {
      throw const ApiException(
        'Novels World book title or first chapter link is missing.',
      );
    }
    final synopsis = doc
        .querySelectorAll('h2')
        .where((h) => _text(h) == 'Synopsis')
        .firstOrNull
        ?.nextElementSibling;
    final paragraphs = synopsis?.querySelectorAll('p') ?? <Element>[];
    return BookMetadata(
      title: title,
      author:
          (doc.querySelector('meta[name="author"]')?.attributes['content'] ??
                  '')
              .trim(),
      firstChapter: first.toString(),
      coverUrl: resolveLink(
        url,
        doc.querySelector('meta[property="og:image"]')?.attributes['content'],
      )?.toString(),
      description: paragraphs.isEmpty
          ? _text(synopsis)
          : paragraphs.map(_text).join(' '),
    );
  }

  @override
  NovelChapter chapter(String source, Uri url, int number) {
    final doc = html.parse(source);
    if (doc.querySelector('article .max-w-none') == null) {
      throw const ApiException(
        'Novels World chapter text is missing; only free chapters can be '
        'downloaded.',
      );
    }
    final next = doc
        .querySelectorAll('a[href]')
        .where((a) => _text(a) == 'Next chapter')
        .firstOrNull;
    final chapter = parseChapter(
      doc,
      url,
      number,
      'article .max-w-none',
      next,
      title: _text(doc.querySelector('article header h1')),
    );
    if (chapter.next != null && !sameNovel(url, chapter.next!)) {
      throw const ApiException('Novels World next link leaves this novel.');
    }
    return chapter;
  }
}

/// Novellunar: web and light novels. Pages sit behind a human check, so they
/// load through the in-app browser. Chapters are numbered in the address,
/// and the reader shows "N/total" instead of a next link.
class NovellunarExtractor extends SiteExtractor {
  const NovellunarExtractor();
  @override
  String get name => 'Novellunar';
  @override
  bool get needsBrowser => true;

  /// `/novel/<slug>/chapter/<n>`.
  @override
  bool isChapter(Uri url) {
    final s = _segments(url);
    return s.length == 4 &&
        s[0] == 'novel' &&
        s[2] == 'chapter' &&
        int.tryParse(s[3]) != null;
  }

  @override
  Uri? novelFromPath(Uri chapter) => isChapter(chapter)
      ? _page(chapter, '/novel/${_segments(chapter)[1]}')
      : null;

  @override
  Uri? novelFromChapter(String source, Uri chapter) => novelFromPath(chapter);

  /// The page's own heading: every page also has "Novellunar" headings in
  /// its navigation.
  static Element? _heading(Document doc) => doc
      .querySelectorAll('h1')
      .where((h) => _text(h).isNotEmpty && _text(h) != 'Novellunar')
      .firstOrNull;

  @override
  BookMetadata book(String source, Uri url) {
    final doc = html.parse(source);
    final data =
        structuredData(doc).where((d) => d['@type'] == 'Product').firstOrNull ??
        {};
    final heading = _heading(doc);
    final title = _text(heading).isNotEmpty
        ? _text(heading)
        : valueText(data['name'], 'name').trim();
    final first = resolveLink(
      url,
      doc
          .querySelectorAll('a[href*="/chapter/"]')
          .where((a) => _text(a) == 'Start Reading' || _text(a) == 'Read Now')
          .firstOrNull
          ?.attributes['href'],
    );
    final parts = _segments(url);
    if (title.isEmpty ||
        first == null ||
        !isChapter(first) ||
        parts.length != 2 ||
        parts[0] != 'novel' ||
        parts[1] != _segments(first)[1]) {
      throw const ApiException(
        'Novellunar book title or first chapter link is missing.',
      );
    }
    // "by <a href="/author/…">Name</a>" right under the title.
    final byline = heading?.nextElementSibling;
    final image = valueText(data['image'], 'url');
    return BookMetadata(
      title: title,
      author: _text(byline?.querySelector('a[href*="/author/"]')),
      firstChapter: first.toString(),
      coverUrl: resolveLink(
        url,
        image.isNotEmpty
            ? image
            : doc
                  .querySelector('meta[property="og:image"]')
                  ?.attributes['content'],
      )?.toString(),
      description: valueText(data['description'], 'description').trim(),
    );
  }

  @override
  NovelChapter chapter(String source, Uri url, int number) {
    final doc = html.parse(source);
    // The text is a run of sentence spans; blank-line spans between them
    // end paragraphs. Its container is the one holding the most spans.
    Element? text;
    var most = 0;
    for (final article in doc.querySelectorAll('article')) {
      for (final parent in {
        for (final span in article.querySelectorAll('span')) span.parent!,
      }) {
        final count = parent.children
            .where((c) => c.localName == 'span')
            .length;
        if (count > most) {
          most = count;
          text = parent;
        }
      }
    }
    if (text == null) {
      throw const ApiException(
        'No readable chapter text found. This chapter may be restricted or '
        'image-only.',
      );
    }
    final paragraphs = <String>[];
    final current = StringBuffer();
    void end() {
      final p = current.toString().trim();
      if (p.isNotEmpty) paragraphs.add('<p>$p</p>');
      current.clear();
    }

    for (final node in text.nodes) {
      if (node is Text) {
        if (node.text.contains('\n\n')) end();
        if (node.text.trim().isNotEmpty) {
          current.write(
            const HtmlEscape(HtmlEscapeMode.element).convert(node.text),
          );
        }
      } else if (node is Element) {
        if (!const {
          'span',
          'em',
          'i',
          'strong',
          'b',
          'u',
          'br',
        }.contains(node.localName)) {
          continue; // Ads and embeds.
        }
        if (node.text.trim().isEmpty) {
          if (node.text.contains('\n\n') || node.localName == 'br') {
            end();
          } else {
            current.write(' ');
          }
          continue;
        }
        current.write(
          node.localName == 'span' ? node.innerHtml : node.outerHtml,
        );
      }
    }
    end();
    if (paragraphs.isEmpty) {
      throw const ApiException('This chapter has no readable text.');
    }
    // "3/130": this chapter's place and the chapter count.
    final counter = doc
        .querySelectorAll('button')
        .map((b) => RegExp(r'^(\d+)\s*/\s*(\d+)$').firstMatch(_text(b)))
        .whereType<RegExpMatch>()
        .firstOrNull;
    if (counter == null) {
      throw const ApiException(
        'Novellunar chapter navigation is missing. Try again later.',
      );
    }
    final parts = _segments(url);
    final at = int.tryParse(parts.length == 4 ? parts[3] : '') ?? number;
    final next = at < int.parse(counter[2]!)
        ? _page(url, '/novel/${parts[1]}/chapter/${at + 1}')
        : null;
    final heading = _text(_heading(doc));
    return NovelChapter(
      heading.isEmpty ? 'Chapter $at' : heading,
      paragraphs.join('\n'),
      url,
      next,
    );
  }
}

/// Thunderscans: scanlations, some of them novels (`… [Novel]`). The newest
/// chapters cost coins; the download stops at the last free one.
class ThunderscansExtractor extends SiteExtractor {
  const ThunderscansExtractor();
  @override
  String get name => 'Thunderscans';

  /// The series slug of a chapter slug, `<series>-chapter-<n>[-<part>]`.
  static String? _series(String slug) =>
      RegExp(r'^(.+)-chapter-\d+(?:-\d+)*$').firstMatch(slug)?[1];

  @override
  bool isChapter(Uri url) {
    final s = _segments(url);
    return s.length == 1 && _series(s[0]) != null;
  }

  static bool _isSeries(Uri url) {
    final s = _segments(url);
    return url.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '') ==
            'en-thunderscans.com' &&
        s.length == 2 &&
        s[0] == 'comics';
  }

  @override
  Uri? novelFromChapter(String source, Uri chapter) {
    final doc = html.parse(source);
    final linked = resolveLink(
      chapter,
      doc.querySelector('.novel-series-link a[href]')?.attributes['href'],
    );
    if (linked != null && _isSeries(linked)) return linked;
    final series = _series(_segments(chapter).firstOrNull ?? '');
    return series == null ? null : _page(chapter, '/comics/$series/');
  }

  /// A "<h1>Label</h1> <i>value</i>" detail on the series page.
  static String _detail(Document doc, String label) => _text(
    doc
        .querySelectorAll('.imptdt')
        .where((d) => _text(d.querySelector('h1')) == label)
        .firstOrNull
        ?.querySelector('i'),
  );

  @override
  BookMetadata book(String source, Uri url) {
    final doc = html.parse(source);
    final type = _detail(doc, 'Type');
    if (type.isNotEmpty && type.toLowerCase() != 'novel') {
      throw ApiException(
        'This Thunderscans series is a ${type.toLowerCase()}, not a novel. '
        'Moonleaf downloads text only; look for the series marked [Novel].',
      );
    }
    final title = _text(doc.querySelector('h1.entry-title'))
        .replaceFirst(RegExp(r'\s*\[Novel\]$', caseSensitive: false), '');
    // The list is newest first; locked chapters have no address.
    final free = [
      for (final li in doc.querySelectorAll('#chapterlist li[data-num]'))
        if (resolveLink(url, li.querySelector('a[href]')?.attributes['href'])
            case final link? when isChapter(link))
          (
            double.tryParse(li.attributes['data-num']!) ?? double.infinity,
            link,
          ),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    if (title.isEmpty || free.isEmpty) {
      throw const ApiException(
        'Thunderscans book title or a free first chapter is missing.',
      );
    }
    final description = doc.querySelector(
      '.entry-content[itemprop="description"]',
    );
    final paragraphs = description?.querySelectorAll('p') ?? <Element>[];
    return BookMetadata(
      title: title,
      author: _detail(doc, 'Author'),
      firstChapter: free.first.$2.toString(),
      coverUrl: resolveLink(
        url,
        doc.querySelector('img.wp-post-image')?.attributes['src'],
      )?.toString(),
      description: paragraphs.isEmpty
          ? _text(description)
          : paragraphs.map(_text).join(' '),
    );
  }

  @override
  NovelChapter chapter(String source, Uri url, int number) {
    final doc = html.parse(source);
    if (doc.querySelector('.lock-title') != null) {
      throw const LockedChapterException(
        'The next Thunderscans chapter costs coins. Moonleaf downloads the '
        'free chapters only.',
      );
    }
    // The next chapter's address is in the reader script, not a link.
    Uri? next;
    for (final script in doc.querySelectorAll('script')) {
      final run = RegExp(r'ts_reader\.run\((\{.*\})\)').firstMatch(script.text);
      if (run == null) continue;
      try {
        final data = jsonDecode(run[1]!) as Map<String, dynamic>;
        next = resolveLink(url, data['nextUrl'] as String?);
      } on FormatException {
        /* No next chapter then. */
      }
      break;
    }
    if (next != null && (!isChapter(next) || !sameNovel(url, next))) {
      throw const ApiException('Thunderscans next link leaves this novel.');
    }
    final series = _text(doc.querySelector('.novel-series-link a'));
    var title = _text(doc.querySelector('h1.entry-title'));
    if (series.isNotEmpty && title.startsWith(series)) {
      title = title.substring(series.length).trim();
    }
    final chapter = parseChapter(
      doc,
      url,
      number,
      '#readerarea',
      null,
      title: title,
    );
    return NovelChapter(chapter.title, chapter.content, url, next);
  }
}

class RoliaExtractor extends SiteExtractor {
  const RoliaExtractor();
  @override
  String get name => 'RoliaScan';

  static bool _isNovelPage(Uri url) {
    final s = _segments(url);
    return url.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '') ==
            'roliascan.com' &&
        ['http', 'https'].contains(url.scheme) &&
        s.length == 2 &&
        s[0] == 'manga';
  }

  @override
  bool isChapter(Uri url) {
    final s = _segments(url);
    return s.length >= 3 && s[0] == 'read';
  }

  @override
  Uri? novelFromChapter(String source, Uri chapter) {
    final doc = html.parse(source);
    final fromCrumbs = _breadcrumbParent(doc, chapter, _isNovelPage);
    if (fromCrumbs != null) return fromCrumbs;
    final slug = _segments(chapter)[1];
    final links = doc
        .querySelectorAll('a[href*="/manga/"]')
        .map((a) => resolveLink(chapter, a.attributes['href']))
        .whereType<Uri>()
        .where(_isNovelPage)
        .toList();
    // Prefer the link for this chapter's own novel over sidebar suggestions.
    return links.where((u) => _segments(u)[1] == slug).firstOrNull ??
        (links.length == 1 ? links.single : null) ??
        _page(chapter, '/manga/$slug/');
  }

  @override
  BookMetadata book(String source, Uri url) {
    final doc = html.parse(source);
    final data =
        structuredData(doc)
            .where(
              (d) =>
                  d['@type'] == 'Book' ||
                  (d['@type'] is List && (d['@type'] as List).contains('Book')),
            )
            .firstOrNull ??
        {};
    final first = resolveLink(
      url,
      doc
          .querySelector(
            'a#start-reading-btn[href],a.mobile-start-reading-btn[href]',
          )
          ?.attributes['href'],
    );
    final image = valueText(data['image'], 'url');
    return BookMetadata(
      title:
          doc.querySelector('h1')?.text.trim() ??
          valueText(data['name'], 'name'),
      author: valueText(data['author'], 'name'),
      firstChapter: first?.toString() ?? '',
      coverUrl: resolveLink(
        url,
        image.isEmpty
            ? doc
                  .querySelector('meta[property="og:image"]')
                  ?.attributes['content']
            : image,
      )?.toString(),
      description:
          doc.querySelector('#description-content-tab')?.text.trim() ??
          valueText(data['description'], 'description'),
    );
  }

  @override
  NovelChapter chapter(String source, Uri url, int number) {
    final doc = html.parse(source);
    final next =
        doc.querySelector(
          'a[title="Next Chapter"][href],a[rel~="next"][href]',
        ) ??
        doc
            .querySelectorAll('a[href]')
            .where(
              (a) => (a.attributes['title'] ?? '').startsWith('Next: Chapter'),
            )
            .firstOrNull;
    return parseChapter(doc, url, number, '.reader-text', next);
  }
}

class RoyalRoadExtractor extends SiteExtractor {
  const RoyalRoadExtractor();
  @override
  String get name => 'Royal Road';

  @override
  bool isChapter(Uri url) {
    final s = _segments(url);
    return s.isNotEmpty && s[0] == 'fiction' && s.contains('chapter');
  }

  /// `/fiction/<id>/<slug>/chapter/<id>/<slug>` → `/fiction/<id>/<slug>`.
  @override
  Uri? novelFromPath(Uri chapter) {
    final s = _segments(chapter);
    final at = s.indexOf('chapter');
    if (at < 2 || int.tryParse(s[1]) == null) return null;
    return _page(chapter, '/${s.sublist(0, at).join('/')}');
  }

  /// Short links such as `/fiction/chapter/<id>` name only the chapter, so
  /// read the full address from the page itself.
  @override
  Uri? novelFromChapter(String source, Uri chapter) {
    final doc = html.parse(source);
    for (final href in [
      doc.querySelector('link[rel="canonical"]')?.attributes['href'],
      doc.querySelector('meta[property="og:url"]')?.attributes['content'],
    ]) {
      final full = resolveLink(chapter, href);
      final novel = full == null ? null : novelFromPath(full);
      if (novel != null) return novel;
    }
    for (final a in doc.querySelectorAll('a[href^="/fiction/"]')) {
      final link = resolveLink(chapter, a.attributes['href']);
      final s = link == null ? const <String>[] : _segments(link);
      if (link != null &&
          s.length >= 2 &&
          !s.contains('chapter') &&
          int.tryParse(s[1]) != null) {
        return _page(link, link.path);
      }
    }
    return null;
  }

  @override
  BookMetadata book(String source, Uri url) {
    final doc = html.parse(source);
    final data =
        structuredData(doc).where((d) => d['name'] != null).firstOrNull ?? {};
    String? href = doc
        .querySelector('#chapters tbody a[href*="/chapter/"]')
        ?.attributes['href'];
    final action = data['potentialAction'];
    if (href == null && action is Map && action['target'] is Map) {
      href = action['target']['urlTemplate'] as String?;
    }
    return BookMetadata(
      title: valueText(data['name'], 'name').isNotEmpty
          ? valueText(data['name'], 'name')
          : doc.querySelector('h1')?.text.trim() ?? '',
      author:
          doc.querySelector('a[href^="/profile/"]')?.text.trim() ??
          valueText(data['author'], 'name'),
      firstChapter: resolveLink(url, href)?.toString() ?? '',
      coverUrl: resolveLink(
        url,
        valueText(data['thumbnailUrl'], 'url'),
      )?.toString(),
    );
  }

  @override
  NovelChapter chapter(String source, Uri url, int number) {
    final doc = html.parse(source);
    final next =
        doc.querySelector('a[rel~="next"][href]') ??
        doc
            .querySelectorAll('a[href*="/chapter/"]')
            .where((a) => a.text.trim().toLowerCase() == 'next chapter')
            .firstOrNull;
    return parseChapter(doc, url, number, '.chapter-content', next);
  }
}

String _text(Element? e) =>
    e?.text.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';

/// Scribble Hub: original web novels. Pages sit behind a human check, so
/// they load through the in-app browser.
class ScribbleHubExtractor extends SiteExtractor {
  const ScribbleHubExtractor();
  @override
  String get name => 'Scribble Hub';
  @override
  bool get needsBrowser => true;

  @override
  bool isChapter(Uri url) {
    final s = _segments(url);
    return s.length >= 3 && s[0] == 'read' && s.contains('chapter');
  }

  /// `/read/<id>-<slug>/chapter/<n>/` → `/series/<id>/<slug>/`.
  @override
  Uri? novelFromPath(Uri chapter) {
    final s = _segments(chapter);
    final m = s.length >= 2 ? RegExp(r'^(\d+)-(.+)$').firstMatch(s[1]) : null;
    return m == null ? null : _page(chapter, '/series/${m[1]}/${m[2]}/');
  }

  @override
  Uri? novelFromChapter(String source, Uri chapter) => novelFromPath(chapter);

  @override
  BookMetadata book(String source, Uri url) {
    final doc = html.parse(source);
    var first = doc
        .querySelectorAll('a[href*="/chapter/"]')
        .where((a) => _text(a).toLowerCase().contains('read first'))
        .firstOrNull
        ?.attributes['href'];
    if (first == null) {
      // The contents list is ordered by chapter number in `order`.
      final items = doc.querySelectorAll('li.toc_w[order]').toList()
        ..sort(
          (a, b) => (int.tryParse(a.attributes['order']!) ?? 1 << 30).compareTo(
            int.tryParse(b.attributes['order']!) ?? 1 << 30,
          ),
        );
      first = items.firstOrNull
          ?.querySelector('a.toc_a[href]')
          ?.attributes['href'];
    }
    return BookMetadata(
      title: _text(doc.querySelector('.fic_title')),
      author: _text(doc.querySelector('.auth_name_fic')),
      firstChapter: resolveLink(url, first)?.toString() ?? '',
      coverUrl: resolveLink(
        url,
        doc.querySelector('.fic_image img')?.attributes['src'],
      )?.toString(),
      description: _text(doc.querySelector('.wi_fic_desc')),
    );
  }

  @override
  NovelChapter chapter(String source, Uri url, int number) {
    final doc = html.parse(source);
    final next = doc
        .querySelectorAll('a.btn-next[href]')
        .where(
          (a) =>
              !a.classes.contains('disabled') &&
              (a.attributes['href'] ?? '').contains('/chapter/'),
        )
        .firstOrNull;
    return parseChapter(
      doc,
      url,
      number,
      '#chp_raw',
      next,
      title: _text(doc.querySelector('.chapter-title')),
    );
  }
}

/// FanFiction.net and FictionPress share one layout. A story's "main page"
/// is its first chapter. Pages load through the in-app browser.
class FanFictionExtractor extends SiteExtractor {
  const FanFictionExtractor();
  @override
  String get name => 'FanFiction.net';
  @override
  bool get needsBrowser => true;

  /// Mobile pages use a different layout; always ask for the desktop one.
  @override
  Uri fetchUrl(Uri url) => url.host.startsWith('m.')
      ? url.replace(host: 'www.${url.host.substring(2)}')
      : url;

  static Uri? _chapterPage(Uri url, int chapter) {
    final s = _segments(url);
    if (s.length < 2 || s[0] != 's' || int.tryParse(s[1]) == null) {
      return null;
    }
    return _page(
      url,
      ['', 's', s[1], '$chapter', if (s.length > 3) s[3]].join('/'),
    );
  }

  @override
  bool isChapter(Uri url) {
    final s = _segments(url);
    // Mobile links count too, so they're saved under the desktop address.
    return s.length >= 3 &&
        s[0] == 's' &&
        (s[2] != '1' || url.host.startsWith('m.'));
  }

  @override
  Uri? novelFromPath(Uri chapter) {
    final first = _chapterPage(chapter, 1);
    return first == null ? null : fetchUrl(first);
  }

  @override
  Uri? novelFromChapter(String source, Uri chapter) => novelFromPath(chapter);

  @override
  BookMetadata book(String source, Uri url) {
    final doc = html.parse(source);
    final profile = doc.querySelector('#profile_top');
    final cover = profile?.querySelector('img.cimage');
    return BookMetadata(
      title: _text(profile?.querySelector('b.xcontrast_txt')),
      author: _text(profile?.querySelector('a[href^="/u/"]')),
      firstChapter: (_chapterPage(url, 1) ?? url).toString(),
      coverUrl: resolveLink(
        url,
        cover?.attributes['data-original'] ?? cover?.attributes['src'],
      )?.toString(),
      description: _text(profile?.querySelector('div.xcontrast_txt')),
    );
  }

  @override
  NovelChapter chapter(String source, Uri url, int number) {
    final doc = html.parse(source);
    // Navigation buttons use onclick="self.location='/s/1/2/slug'".
    Element? next;
    for (final b in doc.querySelectorAll('[onclick*="self.location"]')) {
      if (!_text(b).toLowerCase().startsWith('next')) continue;
      final m = RegExp(r"""self\.location\s*=\s*['"]([^'"]+)""")
          .firstMatch(b.attributes['onclick']!);
      if (m != null) {
        next = Element.tag('a')..attributes['href'] = m[1]!;
        break;
      }
    }
    final selected = doc.querySelector(
      'select[name="chapter"] option[selected]',
    );
    final title = selected == null
        ? _text(doc.querySelector('#profile_top b.xcontrast_txt'))
        : _text(selected).replaceFirst(RegExp(r'^\d+\.\s*'), '');
    return parseChapter(doc, url, number, '#storytext', next, title: title);
  }
}

/// Archive of Our Own publishes an EPUB of every work; Moonleaf downloads it.
class Ao3Extractor extends SiteExtractor {
  const Ao3Extractor();
  @override
  String get name => 'AO3';
  @override
  bool get officialEpub => true;

  /// Skips the "this work may have adult content" notice.
  @override
  Uri fetchUrl(Uri url) => url.replace(
    queryParameters: {...url.queryParameters, 'view_adult': 'true'},
  );

  int? _workId(Uri url) {
    final s = _segments(url);
    final at = s.indexOf('works');
    return at >= 0 && at + 1 < s.length ? int.tryParse(s[at + 1]) : null;
  }

  @override
  bool isChapter(Uri url) => _workId(url) != null && _segments(url).length > 2;

  /// `/works/1/chapters/2` and `/collections/x/works/1` → `/works/1`.
  @override
  Uri? novelFromPath(Uri chapter) {
    final id = _workId(chapter);
    return id == null ? null : _page(chapter, '/works/$id');
  }

  @override
  Uri? novelFromChapter(String source, Uri chapter) => novelFromPath(chapter);

  @override
  BookMetadata book(String source, Uri url) {
    if (source.contains('only available to registered users')) {
      throw const ApiException(
        'This AO3 work is visible only to signed-in members, so Moonleaf can’t download it.',
      );
    }
    final doc = html.parse(source);
    final title = _text(doc.querySelector('h2.title.heading'));
    if (title.isEmpty) {
      throw const ApiException('This doesn’t look like an AO3 work page.');
    }
    return BookMetadata(
      title: title,
      author: doc
          .querySelectorAll(
            'h3.byline a[rel^="author"], h3.heading a[rel^="author"]',
          )
          .map(_text)
          .toSet()
          .join(', '),
      firstChapter: (novelFromPath(url) ?? url).toString(),
      description: _text(doc.querySelector('.summary blockquote.userstuff')),
    );
  }

  @override
  Uri? epubLink(String source, Uri page) {
    final doc = html.parse(source);
    final link = doc
        .querySelectorAll('li.download a[href*="/downloads/"]')
        .map((a) => resolveLink(page, a.attributes['href']))
        .whereType<Uri>()
        .where((u) => u.path.toLowerCase().endsWith('.epub'))
        .firstOrNull;
    if (link != null) return link;
    // AO3 serves downloads by work id; the file name is cosmetic.
    final id = _workId(page);
    return id == null ? null : _page(page, '/downloads/$id/work.epub');
  }

  @override
  NovelChapter chapter(String source, Uri url, int number) =>
      throw const ApiException('AO3 books are downloaded as one EPUB.');
}

/// Standard Ebooks: free, carefully produced public-domain EPUBs.
class StandardEbooksExtractor extends SiteExtractor {
  const StandardEbooksExtractor();
  @override
  String get name => 'Standard Ebooks';
  @override
  bool get officialEpub => true;
  @override
  bool get complete => true;

  /// The book page is `/ebooks/<author>/<title>[/<translator>…]`; reading
  /// pages and downloads hang off it.
  @override
  bool isChapter(Uri url) {
    final s = _segments(url);
    return s.isNotEmpty &&
        s[0] == 'ebooks' &&
        (s.contains('text') || s.contains('downloads'));
  }

  @override
  Uri? novelFromPath(Uri chapter) {
    final s = _segments(chapter);
    final end = s.indexWhere((p) => p == 'text' || p == 'downloads');
    return end < 3 ? null : _page(chapter, '/${s.sublist(0, end).join('/')}');
  }

  @override
  Uri? novelFromChapter(String source, Uri chapter) => novelFromPath(chapter);

  @override
  BookMetadata book(String source, Uri url) {
    final doc = html.parse(source);
    final title = _text(doc.querySelector('h1[property="schema:name"]'));
    if (title.isEmpty) {
      throw const ApiException(
        'Open a book’s page on Standard Ebooks, not a list of books.',
      );
    }
    final cover = doc
        .querySelectorAll('img[src*="/images/covers/"]')
        .map((i) => i.attributes['src']!)
        .where((src) => src.endsWith('/cover.jpg'))
        .firstOrNull;
    return BookMetadata(
      title: title,
      author: doc
          .querySelectorAll(
            '[property="schema:author"] [property="schema:name"]',
          )
          .map(_text)
          .where((n) => n.isNotEmpty)
          .toSet()
          .join(', '),
      firstChapter: url.toString(),
      coverUrl: resolveLink(url, cover)?.toString(),
      description: _text(
        doc.querySelector('#description [property="schema:description"] p') ??
            doc.querySelector('#description [property="schema:description"]'),
      ),
    );
  }

  /// The "compatible" EPUB, which works in every reader.
  @override
  Uri? epubLink(String source, Uri page) => html
      .parse(source)
      .querySelectorAll('a[href\$=".epub"]')
      .map((a) => resolveLink(page, a.attributes['href']))
      .whereType<Uri>()
      .where(
        (u) =>
            !u.path.endsWith('.kepub.epub') &&
            !u.path.endsWith('_advanced.epub'),
      )
      .firstOrNull;

  @override
  NovelChapter chapter(String source, Uri url, int number) =>
      throw const ApiException(
        'Standard Ebooks books are downloaded as one EPUB.',
      );
}

/// Prevent a navigation link from silently extracting a different novel.
/// Identifies a chapter regardless of link details such as `www.`, a
/// trailing slash or the title slug, so the same chapter linked two ways is
/// recognized.
String chapterKey(Uri url) {
  final host = url.host.toLowerCase().replaceFirst(RegExp(r'^(www|m)\.'), '');
  final parts = url.pathSegments.where((s) => s.isNotEmpty).toList();
  final at = parts.indexOf('chapter');
  if (at >= 0 && at + 1 < parts.length) {
    return '$host/chapter/${parts[at + 1]}';
  }
  if (parts.length >= 3 && parts[0] == 's') {
    return '$host/s/${parts[1]}/${parts[2]}';
  }
  final query = url.query.isEmpty ? '' : '?${url.query}';
  return '$host/${parts.join('/')}$query';
}

bool sameNovel(Uri first, Uri next) {
  String host(Uri u) =>
      u.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
  if (host(first) != host(next) ||
      !['http', 'https'].contains(next.scheme) ||
      next.userInfo.isNotEmpty) {
    return false;
  }
  final a = first.pathSegments.where((s) => s.isNotEmpty).toList();
  final b = next.pathSegments.where((s) => s.isNotEmpty).toList();
  switch (host(first).replaceFirst(RegExp(r'^m\.'), '')) {
    case 'indratranslations.com':
      return a.length == 2 &&
          b.length == 2 &&
          a[0] == b[0] &&
          a[1].contains('-chapter-') &&
          b[1].contains('-chapter-');
    case 'novelsworld.org':
      return a.length == 3 &&
          b.length == 3 &&
          a[0] == 'novel' &&
          b[0] == 'novel' &&
          a[1] == b[1];
    case 'scribblehub.com':
      String? story(List<String> s) =>
          s.length >= 3 && s[0] == 'read' ? s[1].split('-').first : null;
      return story(a) != null && story(a) == story(b);
    case 'fanfiction.net' || 'fictionpress.com':
      return a.length >= 3 &&
          b.length >= 3 &&
          a[0] == 's' &&
          b[0] == 's' &&
          a[1] == b[1];
    case 'archiveofourown.org' || 'ao3.org':
      String? work(List<String> s) {
        final at = s.indexOf('works');
        return at >= 0 && at + 1 < s.length ? s[at + 1] : null;
      }
      return work(a) != null && work(a) == work(b);
    case 'standardebooks.org':
      return a.length >= 3 && a.join('/') == b.join('/');
    case 'novellunar.com':
      return a.length == 4 &&
          b.length == 4 &&
          a[0] == 'novel' &&
          b[0] == 'novel' &&
          a[1] == b[1] &&
          a[2] == 'chapter' &&
          b[2] == 'chapter';
    case 'en-thunderscans.com':
      final series = ThunderscansExtractor._series;
      return a.length == 1 &&
          b.length == 1 &&
          series(a[0]) != null &&
          series(a[0]) == series(b[0]);
  }
  if (host(first) == 'roliascan.com') {
    return a.length >= 3 &&
        b.length >= 3 &&
        a[0] == 'read' &&
        b[0] == 'read' &&
        a[1] == b[1];
  }
  return a.length >= 4 &&
      b.length >= 4 &&
      a[0] == 'fiction' &&
      b[0] == 'fiction' &&
      a[1] == b[1] &&
      b.contains('chapter');
}
