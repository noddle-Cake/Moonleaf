import 'package:http/http.dart' as http;

Future<String> downloadRecording(
  http.Client client,
  Uri url,
  String id,
  String digest,
  void Function(int, int) progress,
) => throw UnsupportedError('Android storage required');
