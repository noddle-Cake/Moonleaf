import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../reader/audio_download_stub.dart'
    if (dart.library.io) '../reader/audio_download_io.dart';
import '../reader/book_files.dart';
import 'library_store.dart';
import 'reading.dart';

const narratorAddressKey = 'moonleaf_narrator_address';
const defaultNarrator = String.fromEnvironment('MOONLEAF_NARRATOR');
Uri narratorUri(String address) {
  final uri = Uri.parse(address.trim());
  if (uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/')) {
    throw const FormatException('Enter an HTTPS server address');
  }
  return uri;
}

class AudioJob {
  AudioJob(
    this.url,
    this.key,
    this.id,
    this.server,
    this.engine,
    this.attribution,
    this.digest,
  );
  final String url, key, id, server, engine, attribution, digest;
  String detail = 'Queued';
  bool failed = false;
  Map<String, dynamic> toJson() => {
    'url': url,
    'key': key,
    'id': id,
    'server': server,
    'engine': engine,
    'attribution': attribution,
    'digest': digest,
    'failed': failed,
    'detail': detail,
  };
  factory AudioJob.fromJson(Map<String, dynamic> m) =>
      AudioJob(
          m['url'],
          m['key'],
          m['id'],
          m['server'],
          m['engine'],
          m['attribution'],
          m['digest'],
        )
        ..failed = m['failed'] == true
        ..detail = m['detail'] ?? 'Queued';
}

class AudiobookJobs extends ChangeNotifier {
  static final instance = AudiobookJobs();
  static const _prefix = 'moonleaf_audio_job:';
  final _jobs = <String, AudioJob>{};
  final _running = <String>{};
  LibraryStore? _store;
  int _lastUpdate = 0;
  AudioJob? forBook(String url) => _jobs[url];
  AudioJob? get active => _jobs.values.where((j) => !j.failed).firstOrNull;

  Future<void> resume(LibraryStore store) async {
    _store = store;
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().where((k) => k.startsWith(_prefix))) {
      final job = AudioJob.fromJson(jsonDecode(prefs.getString(key)!));
      if (store.find(job.url) == null) {
        await prefs.remove(key);
        continue;
      }
      _jobs.putIfAbsent(job.url, () => job);
      if (!job.failed) unawaited(_run(job));
    }
    notifyListeners();
  }

  Future<void> start(
    LibraryStore store,
    LibraryNovel novel,
    String server,
    String engine,
    String attribution,
  ) async {
    if (_jobs[novel.url] case final existing? when !existing.failed) return;
    final key = novel.epub!;
    final bytes = await readBook(key);
    if (bytes == null) throw StateError('Book is missing from this device');
    final digest = sha256.convert(bytes).toString();
    final job = AudioJob(
      novel.url,
      key,
      const Uuid().v4(),
      narratorUri(server).toString(),
      engine,
      attribution,
      digest,
    );
    _store = store;
    if (_jobs[novel.url] case final existing? when !existing.failed) return;
    _jobs[novel.url] = job;
    try {
      await _save(job);
    } catch (_) {
      _jobs.remove(novel.url);
      rethrow;
    }
    notifyListeners();
    unawaited(_run(job));
  }

  Future<void> _save(AudioJob job) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(
      '$_prefix${job.url}',
      jsonEncode(job.toJson()),
    )) {
      throw StateError('Could not save the audiobook request');
    }
  }

  Future<void> dismissActive() async {
    for (final job in _jobs.values.where((j) => !j.failed).toList()) {
      await dismiss(job.url);
    }
  }

  Future<void> dismiss(String url) async {
    _jobs.remove(url);
    await (await SharedPreferences.getInstance()).remove('$_prefix$url');
    notifyListeners();
  }

  Future<void> _run(AudioJob job) async {
    if (!_running.add(job.id)) return;
    final client = http.Client();
    final uri = narratorUri(job.server).resolve('/v1/jobs/${job.id}');
    try {
      while (identical(_jobs[job.url], job) && _store?.find(job.url) != null) {
        try {
          var res = await client.get(uri).timeout(const Duration(seconds: 30));
          if (!identical(_jobs[job.url], job)) return;
          if (res.statusCode == 404) {
            final options = await client
                .get(uri.resolve('/v1/voices'))
                .timeout(const Duration(seconds: 30));
            if (options.statusCode != 200) {
              throw http.ClientException('Server unavailable');
            }
            final capabilities = jsonDecode(options.body);
            if (!(capabilities['engines'] as List).contains(job.engine)) {
              throw StateError(
                'This server does not have ${job.engine} installed.',
              );
            }
            if (job.attribution == 'haiku' && capabilities['haiku'] != true) {
              throw StateError('Set up Haiku on the server or choose Ollama.');
            }
            final bytes = await readBook(job.key);
            if (bytes == null ||
                sha256.convert(bytes).toString() != job.digest) {
              throw StateError('The source book changed. Start a new request.');
            }
            job.detail = 'Sending book';
            notifyListeners();
            res = await client
                .put(
                  uri.replace(
                    queryParameters: {
                      'engine': job.engine,
                      'attribution': job.attribution,
                    },
                  ),
                  headers: {
                    'content-type': 'application/epub+zip',
                    'x-book-sha256': job.digest,
                  },
                  body: bytes,
                )
                .timeout(const Duration(minutes: 5));
          }
          if (res.statusCode >= 400 && res.statusCode < 500) {
            throw StateError(
              'Server rejected the request (${res.statusCode}).',
            );
          }
          if (res.statusCode >= 500) {
            throw http.ClientException('Server unavailable');
          }
          final data = jsonDecode(res.body);
          job.detail = data['detail'];
          notifyListeners();
          if (data['state'] == 'failed') throw StateError(job.detail);
          if (data['state'] == 'ready') {
            final key = await downloadRecording(
              client,
              uri.replace(path: '${uri.path}/book'),
              job.id,
              data['result_sha256'],
              (n, total) {
                final now = DateTime.now().millisecondsSinceEpoch;
                if (now - _lastUpdate < 500) return;
                _lastUpdate = now;
                job.detail = total > 0
                    ? 'Downloading ${100 * n ~/ total}%'
                    : 'Downloading recording';
                notifyListeners();
              },
            );
            if (!identical(_jobs[job.url], job)) return;
            final current = _store!.find(job.url);
            if (current == null || current.epub != job.key) {
              throw StateError('Book changed during render');
            }
            final bytes = await readBook(job.key);
            if (bytes == null ||
                sha256.convert(bytes).toString() != job.digest) {
              throw StateError(
                'Book changed during render. Start a new request.',
              );
            }
            if (!identical(_jobs[job.url], job)) return;
            await _store!.setRecording(job.url, key);
            bookSaved.add(job.key);
            if (current.audioFile != null && current.audioFile != key) {
              await deleteBook(current.audioFile!);
            }
            await dismiss(job.url);
            return;
          }
        } on StateError catch (e) {
          if (!identical(_jobs[job.url], job)) return;
          job.failed = true;
          job.detail = e.message;
          await _save(job);
          notifyListeners();
          return;
        } on FormatException catch (e) {
          if (!identical(_jobs[job.url], job)) return;
          job.failed = true;
          job.detail = e.message;
          await _save(job);
          notifyListeners();
          return;
        } catch (_) {
          job.detail = 'Waiting to reconnect';
          notifyListeners();
        }
        await Future<void>.delayed(const Duration(seconds: 4));
      }
    } finally {
      client.close();
      _running.remove(job.id);
      if (identical(_jobs[job.url], job) && _store?.find(job.url) == null) {
        await dismiss(job.url);
      }
    }
  }
}
