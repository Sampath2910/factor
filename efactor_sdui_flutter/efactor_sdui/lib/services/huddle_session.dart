import 'dart:async';

import 'package:flutter/foundation.dart';

import 'call_pip.dart';
import 'json_http.dart' show logDebug;
import 'ongoing_call_service.dart';

/// One GRID huddle message from the page (`huddleJoined`, `huddleState`,
/// `huddleLeft`, `huddleEnded`).
///
/// Contract confirmed by the Professional Space team (30 Dec 2026), all on
/// `window.CircleConnectPushBridge`:
/// - `huddleJoined`: `channel_id`, `channel_name` (no "#"), `huddle_id`,
///   `video` (camera on when joining).
/// - `huddleState`: `channel_id`, `huddle_id`, `muted`, `camera` (sent on join
///   and after every mute / camera change).
/// - `huddleLeft` (you left) / `huddleEnded` (ended for everyone):
///   `channel_id`, `huddle_id`.
@immutable
class HuddleMessage {
  const HuddleMessage({
    this.channelId = '',
    this.huddleId = '',
    this.channelName = '',
    this.video = false,
    this.muted,
    this.cameraOn,
  });

  final String channelId;
  final String huddleId;
  final String channelName;
  final bool video;

  /// Null when the message doesn't say.
  final bool? muted;
  final bool? cameraOn;

  static String _text(Map data, List<String> keys) {
    for (final key in keys) {
      final value = data[key]?.toString().trim() ?? '';
      if (value.isNotEmpty && value != 'null') return value;
    }
    return '';
  }

  static bool? _flag(Map data, List<String> keys) {
    for (final key in keys) {
      if (!data.containsKey(key)) continue;
      final value = data[key];
      if (value is bool) return value;
      final text = value?.toString().trim().toLowerCase() ?? '';
      if (text == 'true' || text == '1') return true;
      if (text == 'false' || text == '0') return false;
    }
    return null;
  }

  factory HuddleMessage.fromJson(Map data) {
    final camera = _flag(data, const ['camera']);
    return HuddleMessage(
      channelId: _text(data, const ['channel_id']),
      huddleId: _text(data, const ['huddle_id']),
      channelName: _text(data, const ['channel_name']),
      video: _flag(data, const ['video']) == true || camera == true,
      muted: _flag(data, const ['muted']),
      cameraOn: camera,
    );
  }

  /// Notification label, e.g. `#design`.
  String get label {
    final name = channelName.isNotEmpty ? channelName : channelId;
    if (name.isEmpty) return '';
    return name.startsWith('#') ? name : '#$name';
  }
}

/// The user's current GRID huddle (between `huddleJoined` and
/// `huddleLeft` / `huddleEnded`).
///
/// While joined:
/// - Android keeps it running with the call foreground service
///   ("In a huddle · #channel") and opens the small window when the user
///   leaves the app, with Mute/Unmute and Leave buttons.
/// - The call guard holds Home refreshes (they would rebuild the page holding
///   the huddle) and keeps the WebView running in the small window.
class HuddleSession {
  HuddleSession._();
  static final HuddleSession instance = HuddleSession._();

  /// The joined huddle, or null.
  final ValueNotifier<HuddleMessage?> current = ValueNotifier<HuddleMessage?>(
    null,
  );

  bool get active => current.value != null;
  bool _muted = false;
  bool get muted => _muted;

  /// Camera on (from `video` on join, then `camera` in huddleState). Turning
  /// it on adds the camera type to the foreground service.
  bool _camera = false;
  bool get camera => _camera;

  /// After the app asked the page to leave (window closed / Leave button),
  /// the page leaves on the server and then sends huddleLeft (about 5 s). The
  /// WebView and foreground service stay up until then; this only ends the
  /// session if huddleLeft never arrives.
  static const Duration leaveTimeout = Duration(seconds: 15);
  Timer? _leaveTimer;

  /// The call id used for the foreground service, set when this session
  /// started it (null when another call already owned it).
  String? _serviceCallId;

  @visibleForTesting
  void resetForTesting() {
    current.value = null;
    _muted = false;
    _camera = false;
    _serviceCallId = null;
    _leaveTimer?.cancel();
    _leaveTimer = null;
  }

  /// The app asked the page to leave: wait for huddleLeft, at most
  /// [leaveTimeout].
  void leaveRequested() {
    if (!active) return;
    _leaveTimer?.cancel();
    _leaveTimer = Timer(leaveTimeout, () {
      if (!active) return;
      logDebug('[HUDDLE] no huddleLeft after leave: ending the session');
      unawaited(ended(const <String, dynamic>{}));
    });
  }

  static String callIdFor(HuddleMessage m) =>
      'huddle:${m.huddleId.isNotEmpty ? m.huddleId : m.channelId}';

  Future<void> joined(Map data) async {
    final message = HuddleMessage.fromJson(data);
    final wasActive = active;
    current.value = message;
    _muted = message.muted ?? (wasActive ? _muted : false);
    _camera = message.video;
    logDebug('[HUDDLE] joined channel=${message.channelId} '
        'huddle=${message.huddleId} video=${message.video}');
    final calls = OngoingCallService.instance;
    if (!calls.isCallActive || calls.activeCallId == _serviceCallId) {
      _serviceCallId = callIdFor(message);
      await calls.startCall(
        callId: _serviceCallId!,
        callType: message.video ? 'video' : 'audio',
        name: message.label,
        isGroup: true,
        kind: 'huddle',
      );
    } else {
      // A Circle Connect call already owns the foreground service.
      _serviceCallId = null;
      logDebug('[HUDDLE] another call is active: no second foreground service');
    }
    await CallPip.setHuddlePip(active: true, muted: _muted);
  }

  /// `huddleState`: mute / camera changed (labels the window buttons).
  Future<void> state(Map data) async {
    if (!active) return;
    final message = HuddleMessage.fromJson(data);
    if (message.muted != null) _muted = message.muted!;
    final camera = message.cameraOn;
    if (camera != null && camera != _camera) {
      _camera = camera;
      if (_serviceCallId != null) {
        await OngoingCallService.instance.updateCallMedia(video: camera);
      }
    }
    await CallPip.setHuddlePip(active: true, muted: _muted);
  }

  /// `huddleLeft` / `huddleEnded`.
  Future<void> ended(Map data) async {
    if (!active) return;
    logDebug('[HUDDLE] ended');
    _leaveTimer?.cancel();
    _leaveTimer = null;
    current.value = null;
    _muted = false;
    _camera = false;
    final callId = _serviceCallId;
    _serviceCallId = null;
    await CallPip.setHuddlePip(active: false);
    if (callId != null) {
      await OngoingCallService.instance.stopCall(callId);
    }
  }
}
