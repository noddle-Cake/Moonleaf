import 'package:xml/xml.dart';

/// Chapter offsets use the reader's flattened UTF-16 text. Times are relative
/// to the local audio file referenced by the SMIL pair.
class OverlayClip {
  const OverlayClip(this.start, this.end, this.audio, this.begin, this.until);
  final int start, end;
  final String audio;
  final Duration begin, until;
}

Duration? _clock(String? value) {
  if (value == null) return null;
  final raw = value.trim();
  final match = RegExp(r'^(\d+(?:\.\d+)?)(ms|min|h|s)?$').firstMatch(raw);
  if (match != null) {
    final factor = switch (match[2]) {
      'ms' => 1,
      'min' => 60000,
      'h' => 3600000,
      _ => 1000,
    };
    return Duration(milliseconds: (double.parse(match[1]!) * factor).round());
  }
  if (!RegExp(r'^(?:\d+:)?\d+:\d{2}(?:\.\d+)?$').hasMatch(raw)) return null;
  final seconds = raw
      .split(':')
      .fold(0.0, (sum, part) => sum * 60 + double.parse(part));
  return Duration(milliseconds: (seconds * 1000).round());
}

List<OverlayClip> parseOverlay(
  String source,
  String path,
  String chapter,
  String text,
  Map<String, int> anchors,
  bool Function(String) hasFile,
) {
  final pairs = <({int start, String audio, Duration begin, Duration until})>[];
  final base = Uri(path: '/$path');
  final xml = XmlDocument.parse(source);
  for (final par in xml.descendantElements.where((e) => e.localName == 'par')) {
    final target = par.childElements
        .where((e) => e.localName == 'text')
        .firstOrNull
        ?.getAttribute('src');
    final audio = par.childElements
        .where((e) => e.localName == 'audio')
        .firstOrNull;
    final src = audio?.getAttribute('src');
    if (target == null || src == null) continue;
    final dest = base.resolve(target), file = base.resolve(src);
    String local(Uri uri) => uri.pathSegments.join('/');
    if (dest.hasScheme ||
        dest.hasAuthority ||
        local(dest) != chapter ||
        file.hasScheme ||
        file.hasAuthority ||
        !hasFile(local(file))) {
      continue;
    }
    final start = anchors[Uri.decodeComponent(dest.fragment)];
    final begin = _clock(audio!.getAttribute('clipBegin') ?? '0');
    final until = _clock(audio.getAttribute('clipEnd'));
    if (start == null ||
        start >= text.length ||
        begin == null ||
        until == null ||
        until <= begin ||
        (pairs.isNotEmpty && start <= pairs.last.start)) {
      continue;
    }
    pairs.add((start: start, audio: local(file), begin: begin, until: until));
  }
  return [
    for (var i = 0; i < pairs.length; i++)
      OverlayClip(
        pairs[i].start,
        pairs[i].start +
            text
                .substring(
                  pairs[i].start,
                  i + 1 < pairs.length ? pairs[i + 1].start : text.length,
                )
                .trimRight()
                .length,
        pairs[i].audio,
        pairs[i].begin,
        pairs[i].until,
      ),
  ];
}
