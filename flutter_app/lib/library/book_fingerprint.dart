import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Stable across memory-backed and file-backed imports, including older books.
String bookFingerprint(List<int> bytes) =>
    _fingerprint(bytes.length, (i) => bytes[i], (i) => bytes[i]);

String fileFingerprint(String path) {
  final file = InputFileStream(path);
  try {
    // The two sample cursors move in opposite directions. Keep one aligned
    // block per cursor to avoid a seek for every sampled byte.
    int Function(int) cursor() {
      const blockSize = 64 * 1024;
      var start = -blockSize;
      var block = Uint8List(0);
      final length = file.length;
      return (index) {
        if (index < start || index >= start + block.length) {
          start = (index ~/ blockSize) * blockSize;
          file.setPosition(start);
          block = file
              .readBytes(math.min(blockSize, length - start))
              .toUint8List();
        }
        return block[index - start];
      };
    }

    return _fingerprint(file.length, cursor(), cursor());
  } finally {
    file.closeSync();
  }
}

String _fingerprint(
  int length,
  int Function(int) forward,
  int Function(int) backward,
) {
  int mix(int hash, int byte) {
    hash = (hash ^ byte) & 0xFFFFFFFF;
    return (((hash << 24) & 0xFFFFFFFF) + hash * 403) & 0xFFFFFFFF;
  }

  var a = 0x811c9dc5, b = 0x050c5d1f;
  final step = length > 4 << 20 ? length ~/ (1 << 20) : 1;
  for (var i = 0; i < length; i += step) {
    a = mix(a, forward(i));
    b = mix(b, backward(length - 1 - i));
  }
  return '${length.toRadixString(36)}-${a.toRadixString(36)}${b.toRadixString(36)}';
}
