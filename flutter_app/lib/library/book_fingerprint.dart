import 'dart:typed_data';

import 'package:archive/archive.dart';

int _stride(int length) => length > 4 << 20 ? length ~/ (1 << 20) : 1;

// Two 32-bit FNV-1a hashes; the arithmetic stays exact on the web too.
int _mix(int hash, int byte) {
  hash = (hash ^ byte) & 0xFFFFFFFF;
  return (((hash << 24) & 0xFFFFFFFF) + hash * 403) & 0xFFFFFFFF;
}

String _id(int length, int a, int b) =>
    '${length.toRadixString(36)}-${a.toRadixString(36)}${b.toRadixString(36)}';

String bookFingerprint(List<int> bytes) {
  var a = 0x811c9dc5, b = 0x050c5d1f;
  final step = _stride(bytes.length);
  for (var i = 0; i < bytes.length; i += step) {
    a = _mix(a, bytes[i]);
    b = _mix(b, bytes[bytes.length - 1 - i]);
  }
  return _id(bytes.length, a, b);
}

/// Reproduce the original book ID with one sequential pass. Keep only the
/// samples needed for the reverse hash when the EPUB is larger than 4 MiB.
String fileFingerprint(String path) {
  final file = InputFileStream(path);
  try {
    final length = file.length;
    if (length <= 4 << 20) return bookFingerprint(file.toUint8List());
    final step = _stride(length);
    final reverse = Uint8List(1 + (length - 1) ~/ step);
    var a = 0x811c9dc5, b = 0x050c5d1f;
    var front = 0, back = (length - 1) % step;
    while (!file.isEOS) {
      final start = file.position;
      final block = file.readBytes(1 << 20).toUint8List();
      final end = start + block.length;
      for (; front < end; front += step) {
        a = _mix(a, block[front - start]);
      }
      for (; back < end; back += step) {
        reverse[(length - 1 - back) ~/ step] = block[back - start];
      }
    }
    for (final byte in reverse) {
      b = _mix(b, byte);
    }
    return _id(length, a, b);
  } finally {
    file.closeSync();
  }
}
