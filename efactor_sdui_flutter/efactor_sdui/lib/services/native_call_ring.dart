import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'call_lifecycle_tracker.dart';
import 'incoming_call_service.dart';
import '../grid_sdui/grid_in_app_webview_page.dart';
import 'huddle_notification.dart';
import 'json_http.dart';
import 'locked_call_mode.dart';
import 'push_notification_bootstrap.dart' show routeProfessionalSpaceNotificationTap;

/// Dart side of the native Android incoming-call ring (NativeCallRing.kt).
///
/// On Android a call push is rung natively the moment it arrives, before the
/// Flutter background isolate starts. This class:
/// - tells the background handler a call was already rung natively, so it does
///   not post a second ring ([wasRenderedNatively]);
/// - removes the native ring when the call is answered / declined / dismissed
///   in the app ([cancel]);
/// - turns a native full-screen / Answer launch into the existing Dart flow
///   (IncomingCallService.recordNotificationRing / recordNotificationAnswer /
///   answerCall), on a cold start ([consumeColdStartLaunch]) and while running
///   ([handleLaunch], [handleAction]).
class NativeCallRing {
  NativeCallRing._();

  static const MethodChannel _channel =
      MethodChannel('tech.efactor/circle_connect');

  /// Written by NativeCallRing.kt before it posts the ring.
  static String markerKey(String callId) => 'efactor_native_ring_$callId';

  /// A marker older than this is ignored (the native ring times out at 60 s).
  static const Duration markerMaxAge = Duration(minutes: 2);

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Test seam: replaces the platform channel calls.
  @visibleForTesting
  static Future<dynamic> Function(String method, [dynamic args])?
      invokeOverride;

  /// Test seam: forces the Android check.
  @visibleForTesting
  static bool? isAndroidOverride;

  static bool get _android => isAndroidOverride ?? _isAndroid;

  static Future<dynamic> _invoke(String method, [dynamic args]) {
    final override = invokeOverride;
    if (override != null) return override(method, args);
    return _channel.invokeMethod<dynamic>(method, args);
  }

  /// True when the native side already rang [callId] (recently).
  static Future<bool> wasRenderedNatively(String callId) async {
    final id = callId.trim();
    if (id.isEmpty || !_android) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final ts = prefs.getInt(markerKey(id));
      if (ts == null) return false;
      final age = DateTime.now().millisecondsSinceEpoch - ts;
      return age >= 0 && age < markerMaxAge.inMilliseconds;
    } catch (_) {
      return false;
    }
  }

  /// Removes the native ring for [callId]. No-op off Android or without an
  /// engine (e.g. the background isolate, where native already handled it).
  static Future<void> cancel(String callId) async {
    final id = callId.trim();
    if (id.isEmpty || !_android) return;
    try {
      await _invoke('cancelNativeCallNotification', <String, String>{
        'callId': id,
      });
    } catch (_) {}
  }

  /// The call in a native launch / action message, or null.
  @visibleForTesting
  static IncomingCallData? callFrom(dynamic message) {
    if (message is! Map) return null;
    final raw = message['payload']?.toString() ?? '';
    if (raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final call = IncomingCallData.fromJson(Map<String, dynamic>.from(decoded));
      return call.callId.isEmpty ? null : call;
    } catch (_) {
      return null;
    }
  }

  /// Cold start: picks up a native full-screen / Answer launch. True when the
  /// app was launched by one (handled here; skip the other launch checks).
  static Future<bool> consumeColdStartLaunch() async {
    if (!_android) return false;
    dynamic launch;
    try {
      launch = await _invoke('getPendingNativeCallLaunch');
    } catch (_) {
      return false;
    }
    if (launch is! Map) return false;
    await handleLaunch(launch, warm: false);
    return true;
  }

  /// Push data in a native launch / action message (empty when unreadable).
  @visibleForTesting
  static Map<String, dynamic> dataFrom(dynamic message) {
    if (message is! Map) return const <String, dynamic>{};
    try {
      final decoded = jsonDecode(message['payload']?.toString() ?? '');
      return decoded is Map ? Map<String, dynamic>.from(decoded) : const {};
    } catch (_) {
      return const <String, dynamic>{};
    }
  }

  /// Native huddle ring Join / tap: opens the huddle (target_url). Cold start:
  /// as the first screen; running: like a Professional Space tap.
  static Future<void> _openHuddle(dynamic launch, {required bool warm}) async {
    final data = dataFrom(launch);
    final url = HuddlePush.targetUrlOf(data);
    logDebug('[NATIVE_RING] huddle join warm=$warm hasUrl=${url.isNotEmpty}');
    if (url.isEmpty) return;
    if (warm) {
      await routeProfessionalSpaceNotificationTap(data);
    } else {
      GridInAppWebViewPage.setPendingTargetUrl(url);
    }
  }

  /// A native full-screen (`ring`), Answer (`answer`) or huddle Join
  /// (`huddle_join`) launch.
  static Future<void> handleLaunch(dynamic launch, {required bool warm}) async {
    if (launch is Map && launch['action']?.toString() == 'huddle_join') {
      await _openHuddle(launch, warm: warm);
      return;
    }
    final call = callFrom(launch);
    if (call == null) return;
    final action = (launch as Map)['action']?.toString() ?? '';
    logDebug('[NATIVE_RING] launch action=$action warm=$warm '
        'call_id=${call.callId}');
    final calls = IncomingCallService.instance;
    // Shown over the locked phone: keep it locked (Back asks for the unlock,
    // call end returns to the lock screen).
    unawaited(LockedCallMode.instance.enterIfLocked());
    if (action == 'answer') {
      if (warm) {
        unawaited(CallLifecycleTracker.markCallFinished(call.callId));
        await calls.answerCall(call);
      } else {
        await calls.recordNotificationAnswer(call);
      }
      return;
    }
    if (action == 'ring') {
      if (await CallLifecycleTracker.isCallFinished(call.callId)) {
        await cancel(call.callId);
        return;
      }
      calls.recordNotificationRing(call);
    }
  }

  /// A native notification action handed over while the app runs (Decline).
  static Future<void> handleAction(dynamic message) async {
    final call = callFrom(message);
    if (call == null) return;
    final action = (message as Map)['action']?.toString() ?? '';
    logDebug('[NATIVE_RING] action=$action call_id=${call.callId}');
    if (action == 'decline') {
      await IncomingCallService.instance.declineCall(call);
      IncomingCallService.instance.clearPendingRing();
    }
  }
}
