import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// What the open reader asks of the phone: the volume buttons turn pages
/// and the screen stays on while reading. Android only; elsewhere these do
/// nothing.
class ReaderDevice {
  ReaderDevice._();

  static const _channel = MethodChannel('moonleaf/reader');

  static bool get _supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Object? _owner;
  static void Function(bool up)? _onVolume;
  static bool? _volumeSent, _awakeSent;

  /// Volume presses go to [onVolume] while [on]; with [on] false they work
  /// as volume buttons again. [owner] is the reader asking, so a closing
  /// reader can't switch off one opened after it.
  static void volumePages(
    Object owner, {
    required bool on,
    void Function(bool up)? onVolume,
    bool force = false,
  }) {
    if (!on && _owner != owner) return;
    _owner = on ? owner : null;
    _onVolume = on ? onVolume : null;
    if (!_supported) return;
    _channel.setMethodCallHandler(_handle);
    if (_volumeSent == on && !force) return;
    _volumeSent = on;
    _send('volumePages', on);
  }

  /// Keeps the screen from turning off while [on].
  static void keepScreenOn(bool on, {bool force = false}) {
    if (!_supported || (_awakeSent == on && !force)) return;
    _awakeSent = on;
    _send('keepScreenOn', on);
  }

  static void _send(String method, bool value) => unawaited(
    _channel.invokeMethod<void>(method, value).catchError((Object _) {}),
  );

  static Future<void> _handle(MethodCall call) async {
    if (call.method == 'volume') _onVolume?.call(call.arguments == true);
  }

  @visibleForTesting
  static void reset() {
    _owner = _onVolume = _volumeSent = _awakeSent = null;
  }

  /// Simulates a volume button press arriving from Android.
  @visibleForTesting
  static Future<void> pressVolume({required bool up}) =>
      _handle(MethodCall('volume', up));
}
