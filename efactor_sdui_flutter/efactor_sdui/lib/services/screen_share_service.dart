import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'json_http.dart' show logDebug;

/// Off switch: build with `--dart-define=SCREEN_SHARE=false` and the app
/// keeps telling the GRID page that screen share is "Desktop only".
const bool kScreenShareEnabled =
    bool.fromEnvironment('SCREEN_SHARE', defaultValue: true);

/// Why a share could not start / ended.
class ScreenShareError implements Exception {
  const ScreenShareError(this.code);

  /// cancelled | busy | unavailable | failed
  final String code;

  @override
  String toString() => 'ScreenShareError($code)';
}

/// Native side (`tech.efactor/screen_share`). Replaced in tests.
abstract class ScreenSharePlatform {
  Future<Object?> invoke(String method, [Object? arguments]);
  void setHandler(Future<Object?> Function(MethodCall call) handler);
}

class _ChannelPlatform implements ScreenSharePlatform {
  static const MethodChannel _channel = MethodChannel('tech.efactor/screen_share');

  @override
  Future<Object?> invoke(String method, [Object? arguments]) =>
      _channel.invokeMethod<Object?>(method, arguments);

  @override
  void setHandler(Future<Object?> Function(MethodCall call) handler) =>
      _channel.setMethodCallHandler(handler);
}

/// Huddle screen share from the app (Android), agreed with the GRID team:
/// the app provides `navigator.mediaDevices.getDisplayMedia()` to the GRID
/// page and hands it a normal MediaStream, so the page's desktop code works
/// unchanged.
///
/// Native captures the screen (Android's consent each time) and sends the
/// video to the page over a WebRTC connection inside the phone. This class
/// only relays: `start` / `signal` / `stop` to native, and the native offer,
/// candidates and "ended" back to the page.
class ScreenShareService {
  ScreenShareService._();

  static final ScreenShareService instance = ScreenShareService._();

  @visibleForTesting
  static bool? isAndroidOverride;

  /// A new random value for one page load; only the main page gets it, so a
  /// frame can't start a share.
  static String newPageToken() {
    final random = Random.secure();
    return List<String>.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  ScreenSharePlatform _platform = _ChannelPlatform();
  bool _handlerSet = false;

  @visibleForTesting
  set platform(ScreenSharePlatform value) {
    _platform = value;
    _handlerSet = false;
  }

  final StreamController<Map<String, dynamic>> _signals =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<String> _ended = StreamController<String>.broadcast();

  /// Native offer / candidates for the page.
  Stream<Map<String, dynamic>> get signals => _signals.stream;

  /// The share ended on the phone (Stop in the notification, the system's own
  /// stop, a failed connection): the page ends its track.
  Stream<String> get ended => _ended.stream;

  /// The app can share the screen here (Android; iPhone needs a broadcast
  /// extension, later).
  bool get supported =>
      kScreenShareEnabled &&
      (isAndroidOverride ??
          (!kIsWeb && defaultTargetPlatform == TargetPlatform.android));

  void _ensureHandler() {
    if (_handlerSet) return;
    _handlerSet = true;
    _platform.setHandler(handleNativeCall);
  }

  @visibleForTesting
  Future<Object?> handleNativeCall(MethodCall call) async {
    final args = call.arguments;
    switch (call.method) {
      case 'screenShareSignal':
        if (args is Map) {
          _signals.add(Map<String, dynamic>.from(args));
        }
      case 'screenShareEnded':
        final reason = args is Map ? args['reason']?.toString() ?? '' : '';
        logDebug('[SCREEN_SHARE] ended on the phone ($reason)');
        _ended.add(reason);
    }
    return null;
  }

  /// Asks Android for consent and starts capture; the offer follows on
  /// [signals]. Throws [ScreenShareError].
  Future<void> start() async {
    if (!supported) throw const ScreenShareError('unavailable');
    _ensureHandler();
    try {
      await _platform.invoke('start');
      logDebug('[SCREEN_SHARE] started');
    } on PlatformException catch (e) {
      logDebug('[SCREEN_SHARE] start -> ${e.code}');
      throw ScreenShareError(e.code);
    } on MissingPluginException {
      throw const ScreenShareError('unavailable');
    }
  }

  /// The page's answer / candidates.
  Future<void> signal(Map<String, dynamic> message) async {
    if (!supported) return;
    final type = message['type']?.toString();
    if (type != 'answer' && type != 'candidate') return;
    try {
      await _platform.invoke('signal', <String, Object?>{
        'type': type,
        if (message['sdp'] != null) 'sdp': message['sdp'].toString(),
        if (message['candidate'] != null)
          'candidate': message['candidate'].toString(),
        if (message['sdpMid'] != null) 'sdpMid': message['sdpMid'].toString(),
        if (message['sdpMLineIndex'] is num)
          'sdpMLineIndex': (message['sdpMLineIndex'] as num).toInt(),
      });
    } catch (e) {
      logDebug('[SCREEN_SHARE] signal failed: ${e.runtimeType}');
    }
  }

  /// The page stopped sharing (or left).
  Future<void> stop() async {
    if (!supported) return;
    try {
      await _platform.invoke('stop');
    } catch (_) {}
  }
}
