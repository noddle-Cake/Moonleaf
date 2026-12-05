import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:novel_to_epub/library/book_fingerprint.dart';
import 'package:novel_to_epub/reader/epub_document.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync());
  tearDown(() => dir.deleteSync(recursive: true));

  test('disk imports retain the same identifier across block and sampling boundaries', () {
    for (final size in [0, 1, 65535, 65536, 65537, (4 << 20) + 3]) {
      final bytes = Uint8List(size);
      for (var i = 0; i < size; i++) {
        bytes[i] = (i * 31 + (i >> 16)) & 255;
      }
      final file = File('${dir.path}/book')..writeAsBytesSync(bytes);
      expect(fileFingerprint(file.path), bookFingerprint(bytes));
    }
  });

  test('file-backed contents and overlays survive isolate transfer and read audio on demand', () async {
    final archive = Archive()
      ..addFile(
        ArchiveFile.string('book.opf', '''
      <package><metadata><title>Moon</title></metadata><manifest>
      <item id="ch" href="ch.xhtml" media-type="application/xhtml+xml" media-overlay="mo"/>
      <item id="mo" href="ch.smil" media-type="application/smil+xml"/>
      </manifest><spine><itemref idref="ch"/></spine></package>'''),
      )
      ..addFile(
        ArchiveFile.string(
          'ch.xhtml',
          '<html><head><title>Chapter One</title></head><body><h1 id="s">One</h1></body></html>',
        ),
      )
      ..addFile(
        ArchiveFile.string(
          'ch.smil',
          '<smil><body><par><text src="ch.xhtml#s"/><audio src="clip.m4a" clipEnd="2s"/></par></body></smil>',
        ),
      )
      ..addFile(
        ArchiveFile.bytes('clip.m4a', Uint8List.fromList([4, 3, 2, 1]))
          ..compression = CompressionType.none,
      );
    final path = '${dir.path}/book.epub';
    final bytes = ZipEncoder().encodeBytes(archive);
    File(path).writeAsBytesSync(bytes);
    final doc = await Isolate.run(() => EpubDocument.parseFile(path));
    expect(doc.toc.single.title, EpubDocument.parse(bytes).toc.single.title);
    final clip = doc.chapters.single.overlay.single;
    expect(doc.resource(clip.audio), [4, 3, 2, 1]);
    File(path).renameSync('$path.moved');
    expect(() => doc.resource(clip.audio), throwsA(isA<FileSystemException>()));
    File('$path.moved').renameSync(path);
    expect(
      doc.resource('ch.xhtml'),
      EpubDocument.parse(bytes).resource('ch.xhtml'),
    );
  });
}
