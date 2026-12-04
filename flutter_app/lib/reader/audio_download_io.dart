import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Resume to app-private storage; the library pointer changes only after verification.
Future<String> downloadRecording(
  http.Client client,
  Uri url,
  String id,
  String digest,
  void Function(int, int) progress,
) async {
  final dir = Directory(
    '${(await getApplicationSupportDirectory()).path}/books',
  );
  await dir.create(recursive: true);
  final name = 'recording-$id.epub';
  final finalFile = File('${dir.path}/$name');
  if (await finalFile.exists() &&
      (await sha256.bind(finalFile.openRead()).first).toString() == digest) {
    return name;
  }
  final part = File('${finalFile.path}.part');
  var offset = await part.exists() ? await part.length() : 0;
  final req = http.Request('GET', url);
  if (offset > 0) req.headers['Range'] = 'bytes=$offset-';
  final res = await client.send(req).timeout(const Duration(seconds: 30));
  if (res.statusCode == 416) {
    await res.stream.drain<void>();
  } else {
    if (res.statusCode != 200 && res.statusCode != 206) {
      await res.stream.drain<void>();
      throw HttpException('Download failed (${res.statusCode})');
    }
    if (res.statusCode == 200) offset = 0;
    if (res.statusCode == 206 &&
        !(res.headers['content-range'] ?? '').startsWith('bytes $offset-')) {
      await res.stream.drain<void>();
      throw const FormatException('Invalid download range');
    }
    final out = part.openWrite(
      mode: offset == 0 ? FileMode.write : FileMode.append,
    );
    final total = offset + (res.contentLength ?? 0);
    try {
      await out.addStream(
        res.stream.timeout(const Duration(seconds: 45)).map((chunk) {
          offset += chunk.length;
          progress(offset, total);
          return chunk;
        }),
      );
    } finally {
      await out.close();
    }
  }
  if ((await sha256.bind(part.openRead()).first).toString() != digest) {
    await part.delete();
    throw const FormatException('Incomplete audiobook download');
  }
  await part.rename(finalFile.path);
  return name;
}
