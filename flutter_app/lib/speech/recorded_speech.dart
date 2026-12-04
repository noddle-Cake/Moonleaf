import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';

import '../reader/media_overlay.dart';
import 'speech_engine.dart';

/// Keeps the player running across adjoining clips in the same chapter.
class RecordedSpeech extends SpeechEngine {
  RecordedSpeech(this.read) {
    _player.positionUpdater = TimerPositionUpdater(
      getPosition: _player.getCurrentPosition,
      interval: const Duration(milliseconds: 60),
    );
    _position = _player.onPositionChanged.listen(_tick);
    _complete = _player.onPlayerComplete.listen((_) {
      if (_clip != null) _finish(true);
    });
  }

  final Uint8List? Function(String) read;
  final _player = AudioPlayer();
  late final StreamSubscription<Duration> _position;
  late final StreamSubscription<void> _complete;
  late OverlayClip selected;
  double rate = 1;
  OverlayClip? _clip;
  String? _loaded;
  Duration? _continuation;
  Completer<bool>? _done;
  Future<void> _commands = Future.value();

  Future<void> _queue(Future<void> Function() action) {
    final next = _commands.then((_) => action());
    _commands = next.catchError((Object _) {});
    return next;
  }

  void _finish(bool value) {
    final done = _done;
    _done = null;
    _clip = null;
    done?.complete(value);
  }

  void _tick(Duration pos) {
    final clip = _clip;
    if (clip == null || pos < clip.begin) return;
    onSpoken?.call(
      ((pos - clip.begin).inMicroseconds *
              (clip.end - clip.start) ~/
              (clip.until - clip.begin).inMicroseconds)
          .clamp(0, clip.end - clip.start),
    );
    if (pos >= clip.until) {
      _continuation = clip.until;
      _finish(true);
    }
  }

  @override
  Future<bool> speak(String text) async {
    _finish(false);
    final clip = selected;
    final done = _done = Completer<bool>();
    await _queue(() async {
      if (_done != done) return;
      final contiguous =
          _loaded == clip.audio &&
          _continuation == clip.begin &&
          _player.state == PlayerState.playing;
      _continuation = null;
      if (!contiguous) {
        if (_loaded != null) await _player.pause();
        if (_loaded != clip.audio || _player.state == PlayerState.completed) {
          final bytes = read(clip.audio);
          if (bytes == null) throw StateError('Missing recording');
          await _player.setReleaseMode(ReleaseMode.stop);
          await _player.setSourceBytes(bytes);
          _loaded = clip.audio;
        }
        await _player.seek(clip.begin);
      }
      if (_done != done) return;
      _clip = clip;
      await _player.setPlaybackRate(rate);
      if (!contiguous) await _player.resume();
    });
    return done.future;
  }

  @override
  Future<void> stop() {
    _finish(false);
    _continuation = null;
    return _queue(_player.pause);
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _position.cancel();
    await _complete.cancel();
    await _player.dispose();
  }
}
