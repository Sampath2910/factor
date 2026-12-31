import 'dart:async';
import 'dart:convert' show jsonEncode;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'circle_connect_channel.dart';
import 'json_http.dart' show logDebug;

/// Android small call window (picture-in-picture) for Circle Connect calls.
///
/// Native (MainActivity) decides when the window opens: Home / leaving the app
/// during a video call, or [leaveDuringCall] on Back. It reports each change as
/// `pipChanged {inPip}`; [inPip] carries it to the Circle Connect page, which
/// tells the web page (`circleConnectPipChanged`) and hides the app's own
/// overlays so only the call shows in the small window.
class CallPip {
  CallPip._();

  static const MethodChannel _channel =
      MethodChannel('tech.efactor/circle_connect');

  /// True while the app is shown in the small window.
  static final ValueNotifier<bool> inPip = ValueNotifier<bool>(false);

  /// The small window was closed with its X (not expanded back). For a huddle
  /// this counts as Leave; for a Circle Connect call the call keeps going.
  static final StreamController<void> _dismissed =
      StreamController<void>.broadcast();
  static Stream<void> get dismissed => _dismissed.stream;

  /// A button in the small window was pressed (huddle): `mute`, `unmute`,
  /// `leave`.
  static final StreamController<String> _actions =
      StreamController<String>.broadcast();
  static Stream<String> get actions => _actions.stream;

  static bool _registered = false;

  /// iPhone: the identifier of the WebView hosting the huddle (set by the
  /// GRID page on huddleJoined), so native can show it in the small window.
  static int? huddleWebViewId;

  @visibleForTesting
  static bool? isAndroidOverride;
  @visibleForTesting
  static bool? isIOSOverride;
  @visibleForTesting
  static Future<dynamic> Function(String method)? invokeOverride;

  static bool get _android =>
      isAndroidOverride ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static bool get _ios =>
      isIOSOverride ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  /// Listens for native `pipChanged`. Safe to call more than once.
  static void ensureRegistered() {
    if (_registered) return;
    _registered = true;
    CircleConnectChannel.register('pipChanged', handleNativeCall);
    CircleConnectChannel.register('pipAction', handleNativeCall);
  }

  @visibleForTesting
  static Future<dynamic> handleNativeCall(MethodCall call) async {
    final args = call.arguments;
    if (call.method == 'pipAction') {
      final action = args is Map ? args['action']?.toString() ?? '' : '';
      logDebug('[CallPip] window button=$action');
      if (action.isNotEmpty) _actions.add(action);
      return null;
    }
    if (call.method != 'pipChanged') return null;
    final value = args is Map ? args['inPip'] == true : false;
    final dismissed = args is Map && args['dismissed'] == true;
    logDebug('[CallPip] pipChanged inPip=$value dismissed=$dismissed');
    inPip.value = value;
    if (dismissed) _dismissed.add(null);
    return null;
  }

  /// Huddle joined / state changed / left: the small window opens on leaving
  /// the app (audio or video).
  /// - Android: shows Mute/Unmute + Leave buttons.
  /// - iPhone: no buttons (iOS doesn't allow them); needs [huddleWebViewId].
  ///   Closing the window with X = Leave on both (GRID team).
  static Future<void> setHuddlePip({
    required bool active,
    bool muted = false,
  }) async {
    if (_android) {
      try {
        final override = invokeOverride;
        if (override != null) {
          await override('setHuddlePip active=$active muted=$muted');
        } else {
          await _channel.invokeMethod<bool>(
            'setHuddlePip',
            <String, bool>{'active': active, 'muted': muted},
          );
        }
      } catch (e) {
        logDebug('[CallPip] setHuddlePip failed: $e');
      }
      return;
    }
    if (!_ios) return;
    final webViewId = huddleWebViewId;
    if (active && webViewId == null) return;
    try {
      final override = invokeOverride;
      if (override != null) {
        await override('setHuddlePip ios active=$active webViewId=$webViewId');
      } else {
        await _channel.invokeMethod<bool>(
          'setHuddlePip',
          <String, Object?>{'active': active, 'webViewId': webViewId},
        );
      }
    } catch (e) {
      logDebug('[CallPip] setHuddlePip (iOS) failed: $e');
    }
    if (!active) huddleWebViewId = null;
  }

  /// iPhone small window for a Circle Connect **video** call (Way C: Apple's
  /// video-call window showing the Circle Connect WebView). Armed on
  /// callStarted (video) / callMediaTypeChanged(video: true), cleared on a
  /// switch to voice and on callEnded, so it never opens without a call.
  /// Closing it keeps the call (Circle Connect rule). iPhone only; Android
  /// has its own window (MainActivity).
  static Future<void> setIosCallPip({
    required bool active,
    int? webViewId,
  }) async {
    if (!_ios) return;
    if (active && webViewId == null) return;
    try {
      final override = invokeOverride;
      if (override != null) {
        await override('setIosCallPip active=$active webViewId=$webViewId');
      } else {
        await _channel.invokeMethod<bool>(
          'setHuddlePip',
          <String, Object?>{'active': active, 'webViewId': webViewId},
        );
      }
    } catch (e) {
      logDebug('[CallPip] setIosCallPip failed: $e');
    }
  }

  /// JS for the GRID huddle page: the small window opened / closed.
  static String huddlePipJs(bool active) =>
      "(function(){try{window.dispatchEvent(new CustomEvent("
      "'efactor-pip',{detail:{active:$active}}));}"
      "catch(e){console.error('efactor-pip',e);}})();";

  /// JS for the GRID huddle page: a small-window button was pressed.
  static String huddlePipActionJs(String action) {
    final safe = jsonEncode(action);
    return "(function(){try{window.dispatchEvent(new CustomEvent("
        "'efactor-pip-action',{detail:{action:$safe}}));}"
        "catch(e){console.error('efactor-pip-action',e);}})();";
  }

  /// Back on the last page while a call is active (Android): a video call
  /// opens the small window; a voice call (or a phone without PiP) sends the
  /// whole app to the background. The call keeps running either way and is
  /// never hidden inside the app. Returns true when the small window opened.
  /// Not Android: does nothing and returns false.
  static Future<bool> leaveDuringCall() async {
    if (!_android) return false;
    try {
      final override = invokeOverride;
      final result = override != null
          ? await override('leaveDuringCall')
          : await _channel.invokeMethod<bool>('leaveDuringCall');
      return result == true;
    } catch (e) {
      logDebug('[CallPip] leaveDuringCall failed: $e');
      return false;
    }
  }

  /// JS that tells the Circle Connect page the small window opened / closed.
  static String pipChangedJs(bool inPip) =>
      "(function(){try{window.dispatchEvent(new CustomEvent("
      "'circleConnectPipChanged',{detail:{inPip:$inPip}}));}"
      "catch(e){console.error('circleConnectPipChanged',e);}})();";

  @visibleForTesting
  static void resetForTesting() {
    inPip.value = false;
    isAndroidOverride = null;
    isIOSOverride = null;
    invokeOverride = null;
    huddleWebViewId = null;
  }
}
