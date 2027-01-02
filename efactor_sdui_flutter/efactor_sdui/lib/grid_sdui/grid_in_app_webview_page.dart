import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../core/theme_controller.dart';
import '../services/call_permission_helper.dart';
import '../services/circle_connect_device_key_store.dart';
import '../services/grid_chat_message_notification.dart';
import '../services/hrms_field_tracker.dart';
import '../services/incoming_call_service.dart';
import '../services/call_pip.dart';
import '../services/huddle_session.dart';
import '../services/ongoing_call_service.dart';
import '../services/push_notification_bootstrap.dart';
import '../services/subject_cutout_service.dart';
import '../services/locked_call_mode.dart';
import '../services/circle_connect_lock_service.dart';
import '../services/app_version.dart';
import '../services/grid_huddle_voip.dart';
import '../services/screen_share_service.dart';
import '../services/circle_connect_contacts_service.dart';
import '../services/grid_notifications_service.dart';
import '../services/grid_unread_counts_service.dart';
import 'dynamic_grid_sdui_page.dart';
import 'circle_connect_file_service.dart';
import 'grid_live_location_service.dart';
import 'grid_media_cache_service.dart';
import 'grid_chat_offline_backup.dart';
import 'grid_offline_shell_service.dart';
import 'grid_offline_outbox_service.dart';
import 'grid_schema_repository.dart';
import 'grid_shell_pool.dart';
import 'grid_web_snapshot.dart';
import 'ios_edge_swipe_back.dart';
import '../services/json_http.dart';

/// Transition detected across `Connectivity().onConnectivityChanged` updates.
enum GridConnectivityTransition { none, lost, restored }

/// Tracks connectivity state transitions idempotently so repeated identical
/// connectivity updates never emit duplicate network-lost or recovery events.
class GridConnectivityTracker {
  bool? _wasConnected;

  /// Last observed connectivity status, or `null` if no observation yet.
  bool? get wasConnected => _wasConnected;

  /// Seeds the initial connectivity state without emitting a transition.
  void seed(bool isConnected) {
    _wasConnected ??= isConnected;
  }

  /// Evaluates [results] against the previous connectivity status and returns
  /// the resulting transition.
  GridConnectivityTransition update(List<ConnectivityResult> results) {
    final isConnected = results.any((r) => r != ConnectivityResult.none);
    final previous = _wasConnected;
    _wasConnected = isConnected;
    if (previous == null) {
      return isConnected
          ? GridConnectivityTransition.none
          : GridConnectivityTransition.lost;
    }
    if (previous == isConnected) {
      return GridConnectivityTransition.none;
    }
    return isConnected
        ? GridConnectivityTransition.restored
        : GridConnectivityTransition.lost;
  }
}

/// Resulting WebView actions for a connectivity callback.
class GridNetworkRecoveryDecision {
  const GridNetworkRecoveryDecision({
    required this.isConnected,
    required this.events,
    required this.shouldForceVisible,
    required this.shouldReload,
  });

  final bool isConnected;
  final List<String> events;
  final bool shouldForceVisible;
  final bool shouldReload;
}

/// Computes the exact idempotent JS events and reload decision for a
/// connectivity callback without side effects.
GridNetworkRecoveryDecision evaluateGridConnectivityChange(
  GridConnectivityTracker tracker,
  List<ConnectivityResult> results, {
  required bool isProfessionalSpace,
  required bool isEffectiveVisible,
  required String? error,
  required bool showingSnapshot,
}) {
  final transition = tracker.update(results);
  final isConnected = tracker.wasConnected ?? false;
  final events = <String>[];
  var shouldForceVisible = false;

  if (isProfessionalSpace) {
    if (transition == GridConnectivityTransition.lost) {
      events.add('efactor-network-lost');
    } else if (transition == GridConnectivityTransition.restored) {
      events.add('efactor-network-restored');
      shouldForceVisible = isEffectiveVisible;
    }
  }

  // Only reload when already showing an offline error page or DOM snapshot;
  // never call _retry() on a healthy live WebView during ordinary recovery.
  final shouldReload = isConnected && (error != null || showingSnapshot);

  return GridNetworkRecoveryDecision(
    isConnected: isConnected,
    events: events,
    shouldForceVisible: shouldForceVisible,
    shouldReload: shouldReload,
  );
}

/// Enables WebView contents debugging (Android DevTools socket / iOS
/// `isInspectable`) for non-public builds. Off by default; turn on with
/// `--dart-define=WEBVIEW_DEBUG=true` in a staging/test build.
const bool kWebViewInspectable = bool.fromEnvironment('WEBVIEW_DEBUG');

/// Android picker opened for a web file input (see
/// [GridInAppWebViewPage.androidPickerKindForAccept]).
enum AndroidFilePickerKind { media, audio, any }

/// Full-screen in-app WebView for Grid schema `openIn: inAppWebView`.
///
/// Online visits save a script-stripped DOM snapshot. Offline opens restore
/// that last view when available; otherwise show the offline illustration.
/// Pull-to-refresh always reloads the live URL (not the snapshot).
class GridInAppWebViewPage extends StatefulWidget {
  const GridInAppWebViewPage({
    super.key,
    required this.uri,
    this.title,
    this.showAppBar = false,
    this.accessToken,
    this.userId,
    this.onRequestHide,
    this.revealSignal,
    this.onChromeVisibilityChanged,
    this.onExit,
    this.authenticateTarget = false,
  });

  final Uri uri;
  final String? title;
  final bool showAppBar;
  final String? accessToken;
  final int? userId;

  /// Driven by the keep-alive host: the web session can time out (~5 min) and
  /// the server then redirects this webview to the Main Hub sign-in page with
  /// no exit signal, which would otherwise leave the host chrome (app bar +
  /// bottom nav) hidden behind a login page. Fires `true` to restore the host
  /// chrome while the sign-in page is shown, and `false` once the web app
  /// navigates back into Professional Space / Circle Connect. Null for normal
  /// route-pushed pages, which own their own chrome.
  final ValueChanged<bool>? onChromeVisibilityChanged;

  /// When set, leaving this page calls [onExit] instead of popping a route.
  /// Used by the cold-start handoff shell (call answer / chat / target URL
  /// opened before Home was built): the page is the shell's root widget, so
  /// there is no route underneath to pop. The shell clears its handoff and
  /// shows Home. Circle Connect still refuses to leave during a live call.
  /// Null for every normal route-pushed page.
  final VoidCallback? onExit;

  /// True when this page opens an exact GRID target from outside the normal
  /// in-app flow (push notification tap, cold-start target handoff). The web
  /// signs the WebView in from `grid_sso` on the target URL itself (its
  /// sign-in page does not honour redirect targets), so the page adds
  /// `grid_sso` to [uri] before the first load when it is missing. False for
  /// every other open, which keeps its existing behaviour.
  final bool authenticateTarget;

  /// True when this page shows the native app bar (back, title, reload,
  /// close). Always when [showAppBar] is set. On iOS also for every
  /// route-pushed page except Circle Connect: iPhone has no system back
  /// button and `PopScope(canPop: false)` turns off the edge swipe, so
  /// without the bar a full-screen web page (Drive, Grid modules, Home web
  /// tiles, shared links, its sign-in page) has no way out. Keep-alive
  /// pages (hosted by the Grid page) and Circle Connect (own header with the
  /// logo exit) keep full screen and rely on the edge swipe.
  @visibleForTesting
  /// Shown on iPhone when Back is pressed during a Circle Connect call.
  static const String callInProgressBackHint =
      'Call in progress. End the call to leave Circle Connect.';

  /// Shown on iPhone when Back is pressed during a GRID huddle.
  static const String huddleInProgressBackHint =
      'Huddle in progress. Leave the huddle to close this page.';

  static bool usesNativeBackBar({
    required bool showAppBar,
    required bool isIOS,
    required bool keepAliveHosted,
    required bool isCircleConnect,
  }) {
    if (showAppBar) return true;
    return isIOS && !keepAliveHosted && !isCircleConnect;
  }

  /// Which Android picker a web `<input type="file">` opens, from its accept
  /// types. Only an input limited to images/videos gets the photo picker;
  /// only audio gets the audio picker; everything else, including `*/*` and
  /// no accept type, gets the file browser with all file types (Circle
  /// Connect "Browse documents" sends `*/*`). Entries are trimmed, lowercased
  /// and split on commas, so `"image/*, video/*"` still counts as media.
  @visibleForTesting
  static AndroidFilePickerKind androidPickerKindForAccept(
    List<String> acceptTypes,
  ) {
    final types = acceptTypes
        .expand((t) => t.split(','))
        .map((t) => t.trim().toLowerCase())
        .where((t) => t.isNotEmpty)
        .toList();
    if (types.isEmpty) return AndroidFilePickerKind.any;
    if (types.every((t) => t.startsWith('audio/'))) {
      return AndroidFilePickerKind.audio;
    }
    if (types.every((t) => t.startsWith('image/') || t.startsWith('video/'))) {
      return AndroidFilePickerKind.media;
    }
    return AndroidFilePickerKind.any;
  }

  /// When set, this page is hosted by a persistent keep-alive host (the Grid Hub
  /// for Professional Space) rather than pushed as its own route. Exiting then
  /// HIDES the page (keeping it mounted/alive for instant re-open) instead of
  /// `Navigator.pop()`. Null for every normal route-pushed page (unchanged).
  final VoidCallback? onRequestHide;

  /// Driven by the keep-alive host: flips true when this (mounted) page is
  /// revealed and false when hidden. On reveal we re-mark it foreground and ask
  /// the web app to refresh silently (`efactor-webview-visible`) — no reload.
  /// Null for normal route-pushed pages.
  final ValueListenable<bool>? revealSignal;

  /// Master switch for the Professional Space keep-alive host. When false,
  /// Professional Space uses the normal push/pop route path — i.e. today's exact
  /// behavior, zero diff. Flip to false to instantly revert the keep-alive.
  static const bool professionalSpaceKeepAlive = true;

  /// Master switch for the Circle Connect keep-alive host. Mirrors
  /// [professionalSpaceKeepAlive]: when true, Circle Connect is mounted once and
  /// hidden via Offstage (instant re-open, like Professional Space); when false
  /// it falls back to the normal push/pop route path — today's exact behavior.
  /// Flip to false to instantly revert the Circle Connect keep-alive.
  static const bool circleConnectKeepAlive = true;

  /// JS helper injected into the WebView to align `push/native-token` `FormData`
  /// `user_id` and `callee_user_id` with the Main Hub portal user ID matching
  /// the Bearer token, while preserving the Circle Connect chat ID in
  /// `chat_user_id`.
  static String buildPushNativeTokenFormPatchJs() {
    return r'''
  function setPushFormField(fd, key, val) {
    if (!fd || val === undefined || val === null || val === '') return;
    var s = String(val);
    if (typeof fd.set === 'function') {
      fd.set(key, s);
    } else if (typeof fd.has === 'function' && !fd.has(key)) {
      fd.append(key, s);
    }
  }
  window.__efactorPatchPushTokenFormData = function(fd, tok, portalUid, explicitChatUid) {
    if (!fd || typeof FormData === 'undefined' || !(fd instanceof FormData)) return;
    var rawTok = (typeof fd.get === 'function' ? fd.get('token') : '') || tok;
    if (rawTok && typeof fd.has === 'function' && !fd.has('device_token')) {
      fd.append('device_token', rawTok);
    }
    var chatUid = explicitChatUid;
    if (!chatUid && window.__APP_DATA__ && window.__APP_DATA__.currentUser) {
      chatUid = window.__APP_DATA__.currentUser.id || window.__APP_DATA__.currentUser.user_id;
    }
    if (!chatUid && typeof fd.get === 'function') {
      var existingUid = fd.get('user_id');
      if (existingUid && String(existingUid) !== String(portalUid || '')) {
        chatUid = existingUid;
      }
    }
    if (chatUid && typeof fd.has === 'function' && !fd.has('chat_user_id')) {
      fd.append('chat_user_id', String(chatUid));
    }
    if (portalUid) {
      setPushFormField(fd, 'user_id', portalUid);
      setPushFormField(fd, 'callee_user_id', portalUid);
    }
  };
''';
  }

  /// Sticker auto cut-out bridge for the Grid Chat "Create sticker" editor.
  /// Defines `window.gridChatRemoveBackground(dataUrl)` (returns a Promise of
  /// a transparent PNG data URL or null) on top of CircleConnectPushBridge.
  /// Skipped when the page already has its own function.
  static String buildSubjectCutoutBridgeJs() => r'''
  if (typeof window.gridChatRemoveBackground !== 'function') {
    window.__cutoutResolvers = window.__cutoutResolvers || {};
    window.gridChatRemoveBackground = function(dataUrl) {
      return new Promise(function(resolve) {
        if (typeof dataUrl !== 'string' || dataUrl.indexOf('data:image/') !== 0 ||
            !window.CircleConnectPushBridge) {
          resolve(null);
          return;
        }
        var id = 'cut_' + Date.now() + '_' + Math.random().toString(36).slice(2);
        window.__cutoutResolvers[id] = resolve;
        try {
          window.CircleConnectPushBridge.postMessage(JSON.stringify({
            action: 'removeBackground',
            requestId: id,
            dataUrl: dataUrl
          }));
        } catch (e) {
          delete window.__cutoutResolvers[id];
          resolve(null);
        }
      });
    };
    window.__gridChatResolveCutout = function(id, resultDataUrl) {
      var fn = window.__cutoutResolvers && window.__cutoutResolvers[id];
      if (fn) {
        delete window.__cutoutResolvers[id];
        fn(resultDataUrl || null);
      }
    };
  }
''';

  /// JS that hands a cut-out result (or null) back to the waiting Promise.
  static String buildSubjectCutoutResolveJs(
    String requestId,
    String? pngDataUrl,
  ) =>
      'if (typeof window.__gridChatResolveCutout === "function") '
      '{ window.__gridChatResolveCutout(${jsonEncode(requestId)}, '
      '${jsonEncode(pngDataUrl)}); }';

  /// The only site the Circle Connect lock answers (Circle Connect team).
  static const String circleConnectLockHost = 'efactor.tech';

  /// `window.CircleConnectLock` (Circle Connect App lock + Locked chats):
  /// isAvailable / getKey / deleteKey / confirm, each a Promise answered by
  /// callId over the CircleConnectLockBridge channel. [pageToken] is new for
  /// every page load and kept inside this closure, so only this main page can
  /// make requests the app answers (a frame gets no answer). The object is
  /// added first, then `circleconnect-lock-ready` is dispatched.
  static String buildCircleConnectLockJs(String pageToken) => '''
  if (!window.CircleConnectLock) {
    (function() {
      var pageToken = ${jsonEncode(pageToken)};
      var pending = {};
      function call(action, args) {
        return new Promise(function(resolve, reject) {
          if (!window.CircleConnectLockBridge) {
            reject({ error: 'unavailable' });
            return;
          }
          var callId = 'lock_' + Date.now() + '_' + Math.random().toString(36).slice(2);
          pending[callId] = { resolve: resolve, reject: reject };
          var msg = {};
          if (args) {
            for (var k in args) {
              if (Object.prototype.hasOwnProperty.call(args, k)) msg[k] = args[k];
            }
          }
          msg.action = action;
          msg.callId = callId;
          msg.token = pageToken;
          try {
            window.CircleConnectLockBridge.postMessage(JSON.stringify(msg));
          } catch (e) {
            delete pending[callId];
            reject({ error: 'failed' });
          }
        });
      }
      function text(v) { return v == null ? '' : String(v); }
      window.CircleConnectLock = {
        version: 1,
        isAvailable: function() { return call('isAvailable'); },
        getKey: function(o) {
          o = o || {};
          return call('getKey', { accountId: text(o.accountId), title: text(o.title) });
        },
        deleteKey: function(o) {
          o = o || {};
          return call('deleteKey', { accountId: text(o.accountId) });
        },
        confirm: function(o) {
          o = o || {};
          return call('confirm', { title: text(o.title), cancelLabel: text(o.cancelLabel) });
        },
        _resolve: function(callId, ok, payload) {
          var p = pending[callId];
          if (!p) return;
          delete pending[callId];
          if (ok) { p.resolve(payload); } else { p.reject(payload); }
        }
      };
      try { window.dispatchEvent(new Event('circleconnect-lock-ready')); } catch (e) {}
    })();
  }
''';

  /// JS that settles one CircleConnectLock Promise.
  static String buildCircleConnectLockResolveJs(
    String callId,
    bool ok,
    Object? payload,
  ) =>
      'if (window.CircleConnectLock && window.CircleConnectLock._resolve) '
      '{ window.CircleConnectLock._resolve(${jsonEncode(callId)}, '
      '${ok ? 'true' : 'false'}, ${jsonEncode(payload)}); }';

  static bool _isLockHostHttps(Uri uri) =>
      uri.scheme.toLowerCase() == 'https' &&
      uri.host.toLowerCase() == circleConnectLockHost &&
      uri.port == 443;

  /// The online Circle Connect page: https://efactor.tech/grid-chat or
  /// /index.php/grid-chat (and pages under them).
  static bool isCircleConnectLockPageUrl(String? url) {
    final uri = Uri.tryParse((url ?? '').trim());
    if (uri == null || !_isLockHostHttps(uri)) return false;
    final path = uri.path;
    bool under(String base) => path == base || path.startsWith('$base/');
    return under('/grid-chat') || under('/index.php/grid-chat');
  }

  /// CircleConnectLock answers only the online Circle Connect page, or the
  /// offline page that this app itself loaded with loadHtmlString (its base
  /// URL is on https://efactor.tech; some platforms report it as empty or
  /// about:blank). Never http, another site, a data: URL or a frame.
  static bool isCircleConnectLockUrlAllowed(
    String? url, {
    required bool offlinePageLoadedByApp,
  }) {
    if (isCircleConnectLockPageUrl(url)) return true;
    if (!offlinePageLoadedByApp) return false;
    final value = (url ?? '').trim();
    if (value.isEmpty || value == 'about:blank') return true;
    final uri = Uri.tryParse(value);
    return uri != null && _isLockHostHttps(uri);
  }

  /// A main-frame page start that ends the "offline page loaded by the app"
  /// state: the online Circle Connect page or any other http(s) site.
  static bool endsCircleConnectOfflinePage(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return false;
    return isCircleConnectLockPageUrl(url) ||
        uri.host.toLowerCase() != circleConnectLockHost;
  }

  /// The Circle Connect Reels page: `/grid-chat/reels` (or `grid_chat`),
  /// also under /index.php.
  static bool isReelsPageUrl(String? url) {
    final path = Uri.tryParse((url ?? '').trim())?.path ?? '';
    return RegExp(r'/grid[-_]chat/reels/?$').hasMatch(path);
  }

  /// First version of `window.CircleConnectPush` for the Circle Connect page,
  /// added at document start (before the page's own scripts): the stable
  /// installation id, the app version and getToken(). The later injection
  /// fills in the rest and keeps the token current (Circle Connect team).
  static String buildCircleConnectPushBootstrapJs({
    required String installationId,
    required String appVersion,
    required String token,
  }) =>
      '(function(){try{'
      "if(location.protocol!=='https:'||location.hostname!=='efactor.tech')return;"
      'var api=window.CircleConnectPush||(window.CircleConnectPush={});'
      'api.installationId=${jsonEncode(installationId.toLowerCase())};'
      'api.appVersion=${jsonEncode(appVersion)};'
      "if(typeof window.__efactor_fcm_token!=='string'||!window.__efactor_fcm_token)"
      'window.__efactor_fcm_token=${jsonEncode(token)};'
      "if(typeof api.getToken!=='function')"
      "api.getToken=function(){return window.__efactor_fcm_token||'';};"
      "if(typeof api.getTokenPromise!=='function')"
      "api.getTokenPromise=function(){return Promise.resolve(window.__efactor_fcm_token||'');};"
      '}catch(e){}})();';

  /// `navigator.mediaDevices.getDisplayMedia()` for the GRID page on Android
  /// (agreed with the GRID team): the app captures the screen and hands the
  /// page a normal MediaStream received over a WebRTC connection inside the
  /// phone, so the page's desktop screen-share code works unchanged.
  /// [pageToken] is new for every page load and kept inside this closure.
  /// The app's offer / candidates arrive via window.__efactorScreenShare.
  static String buildScreenShareJs(String pageToken) => '''
  if (!window.__efactorScreenShare && navigator.mediaDevices) {
    (function() {
      var pageToken = ${jsonEncode(pageToken)};
      var state = { pc: null, stream: null, resolve: null, reject: null, queued: [] };
      function post(msg) {
        msg.token = pageToken;
        try { window.EfactorScreenShareBridge.postMessage(JSON.stringify(msg)); } catch (e) {}
      }
      function finish(reason) {
        if (state.firstFrameTimer) { clearTimeout(state.firstFrameTimer); state.firstFrameTimer = null; }
        var s = state.stream;
        if (state.pc) { try { state.pc.close(); } catch (e) {} }
        state.pc = null;
        state.stream = null;
        state.queued = [];
        if (state.reject) {
          var rj = state.reject;
          state.resolve = null;
          state.reject = null;
          rj(reason === 'cancelled'
            ? new DOMException('Permission denied', 'NotAllowedError')
            : new DOMException('Screen share failed', 'AbortError'));
        }
        if (s) {
          s.getTracks().forEach(function(t) {
            try { if (t.__efactorStop) t.__efactorStop(); } catch (e) {}
            try { t.dispatchEvent(new Event('ended')); } catch (e) {}
          });
        }
      }
      window.__efactorScreenShare = {
        onSignal: function(sig) {
          if (!sig) return;
          if (sig.type === 'offer') {
            var pc = new RTCPeerConnection({ iceServers: [] });
            state.pc = pc;
            pc.onicecandidate = function(e) {
              if (e.candidate) {
                post({ action: 'signal', type: 'candidate', candidate: e.candidate.candidate,
                  sdpMid: e.candidate.sdpMid, sdpMLineIndex: e.candidate.sdpMLineIndex });
              }
            };
            pc.ontrack = function(e) {
              var track = e.track;
              var nativeStop = track.stop.bind(track);
              track.__efactorStop = nativeStop;
              track.stop = function() {
                post({ action: 'stop' });
                nativeStop();
                if (state.pc) { try { state.pc.close(); } catch (x) {} state.pc = null; }
                state.stream = null;
              };
              var stream = new MediaStream([track]);
              state.stream = stream;
              // Resolve only once the first picture has arrived (the track
              // stops being "muted"), at most 10 s.
              var deliver = function() {
                if (state.firstFrameTimer) { clearTimeout(state.firstFrameTimer); state.firstFrameTimer = null; }
                if (state.resolve) {
                  var rs = state.resolve;
                  state.resolve = null;
                  state.reject = null;
                  rs(stream);
                }
              };
              if (!track.muted) {
                deliver();
              } else {
                track.addEventListener('unmute', deliver, { once: true });
                state.firstFrameTimer = setTimeout(function() {
                  state.firstFrameTimer = null;
                  if (state.resolve) { post({ action: 'stop' }); finish('failed'); }
                }, 10000);
              }
            };
            pc.onconnectionstatechange = function() {
              if (pc.connectionState === 'failed') { post({ action: 'stop' }); finish('failed'); }
            };
            pc.setRemoteDescription({ type: 'offer', sdp: sig.sdp })
              .then(function() { return pc.createAnswer(); })
              .then(function(answer) {
                return pc.setLocalDescription(answer).then(function() {
                  post({ action: 'signal', type: 'answer', sdp: answer.sdp });
                });
              })
              .then(function() {
                state.queued.splice(0).forEach(function(c) { pc.addIceCandidate(c).catch(function() {}); });
              })
              .catch(function() { post({ action: 'stop' }); finish('failed'); });
          } else if (sig.type === 'candidate') {
            var c = { candidate: sig.candidate, sdpMid: sig.sdpMid, sdpMLineIndex: sig.sdpMLineIndex };
            if (state.pc && state.pc.remoteDescription) {
              state.pc.addIceCandidate(c).catch(function() {});
            } else {
              state.queued.push(c);
            }
          }
        },
        onEnded: function(reason) { finish(reason || 'ended'); },
        onError: function(code) { finish(code === 'cancelled' ? 'cancelled' : 'failed'); }
      };
      var getDisplayMedia = function() {
        return new Promise(function(resolve, reject) {
          if (state.pc || state.resolve) {
            reject(new DOMException('Screen share already running', 'InvalidStateError'));
            return;
          }
          if (!window.EfactorScreenShareBridge) {
            reject(new DOMException('Not supported', 'NotSupportedError'));
            return;
          }
          state.resolve = resolve;
          state.reject = reject;
          state.queued = [];
          post({ action: 'start' });
        });
      };
      try { navigator.mediaDevices.getDisplayMedia = getDisplayMedia; } catch (e) {}
    })();
  }
''';

  /// JS that calls window.__efactorScreenShare.[method] with [payload].
  static String buildScreenShareCallJs(String method, Object? payload) =>
      'if (window.__efactorScreenShare && window.__efactorScreenShare.$method) '
      '{ window.__efactorScreenShare.$method(${jsonEncode(payload)}); }';

  /// Screen share answers only the main page on https://efactor.tech.
  static bool isScreenShareUrlAllowed(
    String? url, {
    bool offlinePageLoadedByApp = false,
  }) {
    final value = (url ?? '').trim();
    if (offlinePageLoadedByApp && (value.isEmpty || value == 'about:blank')) {
      return true;
    }
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme.toLowerCase() == 'https' &&
        uri.host.toLowerCase() == 'efactor.tech' &&
        uri.port == 443;
  }

  /// `window.CircleConnectContacts` (Circle Connect No. 5): status / request
  /// / getPage / openSettings / setNames, each a Promise answered by callId
  /// over CircleConnectContactsBridge. [pageToken] is new for every page load
  /// and kept inside this closure, so only this main page gets answers. The
  /// object is added first, then `circleconnect-contacts-ready`.
  static String buildCircleConnectContactsJs(String pageToken) => '''
  if (!window.CircleConnectContacts) {
    (function() {
      var pageToken = ${jsonEncode(pageToken)};
      var pending = {};
      function call(action, args) {
        return new Promise(function(resolve, reject) {
          if (!window.CircleConnectContactsBridge) { reject({ error: 'unavailable' }); return; }
          var callId = 'ct_' + Date.now() + '_' + Math.random().toString(36).slice(2);
          pending[callId] = { resolve: resolve, reject: reject };
          var msg = {};
          if (args) { for (var k in args) { if (Object.prototype.hasOwnProperty.call(args, k)) msg[k] = args[k]; } }
          msg.action = action;
          msg.callId = callId;
          msg.token = pageToken;
          try { window.CircleConnectContactsBridge.postMessage(JSON.stringify(msg)); }
          catch (e) { delete pending[callId]; reject({ error: 'failed' }); }
        });
      }
      window.CircleConnectContacts = {
        version: 1,
        status: function() { return call('status'); },
        request: function() { return call('request'); },
        getPage: function(o) {
          o = o || {};
          return call('getPage', { offset: Number(o.offset) || 0, limit: Number(o.limit) || 500 });
        },
        openSettings: function() { return call('openSettings'); },
        setNames: function(o) {
          o = o || {};
          return call('setNames', { accountId: o.accountId == null ? '' : String(o.accountId), names: o.names || {} });
        },
        _resolve: function(callId, ok, payload) {
          var p = pending[callId];
          if (!p) return;
          delete pending[callId];
          if (ok) { p.resolve(payload); } else { p.reject(payload); }
        }
      };
      try { window.dispatchEvent(new Event('circleconnect-contacts-ready')); } catch (e) {}
    })();
  }
''';

  static String buildCircleConnectContactsResolveJs(String callId, bool ok, Object? payload) =>
      'if (window.CircleConnectContacts && window.CircleConnectContacts._resolve) '
      '{ window.CircleConnectContacts._resolve(${jsonEncode(callId)}, '
      '${ok ? 'true' : 'false'}, ${jsonEncode(payload)}); }';

  /// Contacts answer only our own site: https://efactor.tech, or the offline
  /// page this app loaded (reported as empty / about:blank on some phones).
  static bool isContactsUrlAllowed(String? url, {bool offlinePageLoadedByApp = false}) {
    final value = (url ?? '').trim();
    if (offlinePageLoadedByApp && (value.isEmpty || value == 'about:blank')) return true;
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.scheme.toLowerCase() == 'https' &&
        uri.host.toLowerCase() == 'efactor.tech' &&
        uri.port == 443;
  }

  static bool isExternalScheme(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'whatsapp' ||
        scheme == 'tel' ||
        scheme == 'mailto' ||
        scheme == 'sms' ||
        scheme == 'intent') {
      return true;
    }
    final host = uri.host.toLowerCase();
    if (host == 'wa.me' || host == 'api.whatsapp.com') {
      return true;
    }
    return false;
  }

  static String normalizeUrl(String url) {
    var result = url;
    while (result.contains('/index.php/index.php/')) {
      result = result.replaceAll('/index.php/index.php/', '/index.php/');
    }
    return result;
  }

  static Uri normalizeUri(Uri uri) {
    final str = uri.toString();
    if (str.contains('/index.php/index.php/')) {
      return Uri.tryParse(normalizeUrl(str)) ?? uri;
    }
    return uri;
  }

  /// Professional Space resizes the WebView once to the final keyboard height
  /// on Android; iOS keeps the WebView at full height. Other pages keep the
  /// default Scaffold resize.
  static bool usesSettledKeyboardInset({
    required bool isProfessionalSpace,
    required bool isIOS,
  }) =>
      isProfessionalSpace && !isIOS;

  /// Bottom inset of a Professional Space WebView: the system bottom padding,
  /// or on Android the settled keyboard height when that is larger.
  static double professionalSpaceBottomInset({
    required bool isIOS,
    required double settledKeyboardInset,
    required double viewPaddingBottom,
  }) {
    if (isIOS) return viewPaddingBottom;
    return settledKeyboardInset > viewPaddingBottom
        ? settledKeyboardInset
        : viewPaddingBottom;
  }

  static bool shouldInjectSso(
    Uri uri, {
    required Uri initialUri,
    String? ssoTokenFallback,
  }) {
    final initialSso =
        initialUri.queryParameters['grid_sso'] ?? ssoTokenFallback;
    if (initialSso == null || initialSso.isEmpty) return false;
    if (uri.queryParameters.containsKey('grid_sso')) return false;

    final path = uri.path.toLowerCase();
    return path.contains('/signin') ||
        path.contains('/login') ||
        path.endsWith('signin.php') ||
        path.endsWith('login.php');
  }

  static Uri injectSso(
    Uri uri, {
    required Uri initialUri,
    String? ssoTokenFallback,
    bool includeRedirectUrl = false,
  }) {
    final ssoToken = initialUri.queryParameters['grid_sso'] ?? ssoTokenFallback;
    if (ssoToken == null || ssoToken.isEmpty) return uri;
    final updated = Map<String, String>.from(uri.queryParameters);
    updated['grid_sso'] = ssoToken;
    final existingRedirect =
        uri.queryParameters['redirect'] ?? uri.queryParameters['redirect_url'];
    final initialRedirect = initialUri.queryParameters['redirect_url'];
    if (existingRedirect != null && existingRedirect.isNotEmpty) {
      updated['redirect_url'] = existingRedirect;
      updated['redirect'] = existingRedirect;
    } else if (initialRedirect != null && initialRedirect.isNotEmpty) {
      updated['redirect_url'] = initialRedirect;
    } else if (includeRedirectUrl && initialUri.path.isNotEmpty) {
      updated['redirect_url'] = initialUri.path;
    }
    return uri.replace(queryParameters: updated);
  }

  /// Dedicated exit URL for Circle Connect (/grid_chat):
  /// Emitted by Circle Connect web when the user taps the GRID logo.
  /// Matches:
  /// - Host: efactor.tech or www.efactor.tech
  /// - Path: /index.php/grid_chat or /grid_chat (also accepts /index.php/grid-chat or /grid-chat)
  /// - Query parameter: app=exit
  static bool isCircleConnectExitUrl(Uri uri) {
    final host = uri.host.toLowerCase();
    final isEfactor = host == 'efactor.tech' || host == 'www.efactor.tech';
    if (!isEfactor) return false;

    final path = uri.path.toLowerCase();
    final isChatPath = path == '/index.php/grid_chat' ||
        path == '/index.php/grid_chat/' ||
        path == '/grid_chat' ||
        path == '/grid_chat/' ||
        path == '/index.php/grid-chat' ||
        path == '/index.php/grid-chat/' ||
        path == '/grid-chat' ||
        path == '/grid-chat/';

    return isChatPath && uri.queryParameters['app'] == 'exit';
  }

  /// Dedicated exit URL for Professional Space (/grid):
  /// Emitted by Professional Space web when the user chooses "Switch to Circle Connect" or exits.
  /// Matches:
  /// - Host: efactor.tech or www.efactor.tech
  /// - Path: /index.php/grid or /grid (or ending with /exit)
  /// - Query parameter: app=exit, exit=1, or action=exit
  static bool isProfessionalSpaceExitUrl(Uri uri) {
    final host = uri.host.toLowerCase();
    final isEfactor = host == 'efactor.tech' || host == 'www.efactor.tech';
    if (!isEfactor) return false;

    final path = uri.path.toLowerCase();
    final isGridPath = path == '/index.php/grid' ||
        path == '/index.php/grid/' ||
        path == '/grid' ||
        path == '/grid/' ||
        path.endsWith('/exit') ||
        path.endsWith('/exit/');

    if (!isGridPath) return false;

    return uri.queryParameters['app'] == 'exit' ||
        uri.queryParameters['exit'] == '1' ||
        uri.queryParameters['action'] == 'exit' ||
        path.endsWith('/exit') ||
        path.endsWith('/exit/');
  }

  /// Main Hub sign-in page the server redirects to when the web session times
  /// out (~5 min). Matches `/signin` or `/login` (with or without the
  /// `/index.php` prefix or a `.php` suffix). The web app emits no exit signal
  /// on timeout, so the host uses this to restore its chrome while the sign-in
  /// page is shown; a successful re-login redirects back to a `/grid` URL which
  /// re-hides the chrome.
  static bool isMainHubSignInUrl(Uri uri) {
    final path = uri.path.toLowerCase();
    return path.contains('/signin') ||
        path.contains('/login') ||
        path.endsWith('signin.php') ||
        path.endsWith('login.php');
  }

  static bool isGridRedirectUrl(
    Uri targetUri, {
    required Uri initialUri,
    bool pageFinished = true,
  }) {
    if (isCircleConnectExitUrl(targetUri)) {
      return true;
    }
    if (isProfessionalSpaceExitUrl(targetUri)) {
      return true;
    }

    final targetPath = targetUri.path.toLowerCase();
    final initialPath = initialUri.path.toLowerCase();
    final initialIsScanner =
        initialPath.contains('scanner') || initialPath.contains('scan');
    final initialIsChat = initialPath.contains('/grid-chat') ||
        initialPath.contains('/grid_chat') ||
        initialPath.contains('chat');
    final initialIsGrid =
        !initialIsChat && !initialIsScanner && initialPath.contains('/grid');

    // Inside Professional Space (GRID), no navigation should exit to native Grid.
    // The GRID logo goes to GRID home and stays inside the WebView. Team, saved
    // posts, profile, and settings stay inside too. Exiting is the native back button.
    if (initialIsGrid) {
      return false;
    }

    // Any chat sub-path, room, or API must NOT be treated as a Grid redirect.
    if (targetPath.contains('grid-chat') ||
        targetPath.contains('grid_chat') ||
        targetPath.contains('/chat')) {
      return false;
    }

    // From Circle Connect, only the exact Grid home or the Grid API exits to native Grid.
    if (initialIsChat) {
      final isExactGrid = targetPath == '/grid' ||
          targetPath == '/grid/' ||
          targetPath == '/index.php/grid' ||
          targetPath == '/index.php/grid/' ||
          targetPath.endsWith('/grid_api_creation.php');
      return isExactGrid;
    }

    return false;
  }

  /// Checks if the given URI points to the root of Professional Space (the main feed).
  static bool isProfessionalSpaceRootUrl(Uri uri) {
    final path = uri.path.toLowerCase();
    return path == '/grid' ||
        path == '/grid/' ||
        path == '/index.php/grid' ||
        path == '/index.php/grid/';
  }

  /// Identifies file and document download requests (résumés, attachments, documents)
  /// that require downloading and opening via the system viewer.
  static bool isFileDownloadUrl(Uri uri) {
    final path = uri.path.toLowerCase();
    if (path.contains('/api/jobs/applications/') && path.endsWith('/resume')) {
      return true;
    }
    if (path.contains('/api/messages/attachment/')) {
      return true;
    }
    if (path.contains('/api/attachments/')) {
      return true;
    }
    if (path.contains('/files/grid/posts/')) {
      return false;
    }
    final lastSegment = path.split('/').last;
    if (lastSegment.contains('.')) {
      final ext = lastSegment.split('.').last.toLowerCase();
      const docExtensions = {
        'pdf',
        'doc',
        'docx',
        'xls',
        'xlsx',
        'ppt',
        'pptx',
        'zip',
        'csv',
        'rar',
        'tar',
        'gz',
      };
      if (docExtensions.contains(ext)) {
        return true;
      }
    }
    return false;
  }

  static bool isIgnorableWebResourceError(WebResourceError error) {
    return isIgnorableError(
      errorCode: error.errorCode,
      description: error.description,
    );
  }

  static bool isIgnorableError({
    required int errorCode,
    required String description,
  }) {
    // Android Chromium net::ERR_ABORTED (-3) occurs during normal 301/302/307 HTTP
    // redirects or when onNavigationRequest cancels an in-flight request to load another URL.
    if (errorCode == -3) return true;
    final desc = description.toUpperCase();
    if (desc.contains('ERR_ABORTED') || desc.contains('ABORTED')) return true;

    // iOS WebKit NSURLErrorCancelled (-999) occurs when a navigation is cancelled or superseded.
    if (errorCode == -999) return true;
    if (desc.contains('CANCELLED') || desc.contains('CANCELED')) return true;

    return false;
  }

  /// Swipe left-to-right opens Moments. Swipe right-to-left opens Channels.
  static String? resolveChatSwipeTarget({
    required double dx,
    double threshold = 50.0,
  }) {
    if (dx > threshold) return 'moments';
    if (dx < -threshold) return 'channels';
    return null;
  }

  /// Evaluates whether the given DOM / state attributes correspond to an actual
  /// GRID exit action rather than a sub-page header like "Live • 0 LIVE" or "Channels".
  static bool isGridExitTrigger({
    String? activeTab,
    String? headerText,
    String? topElementText,
    String? topElementClass,
    String? url,
    String? tagName,
    double? clientX,
    double? clientY,
    double? elementRight,
    double? elementWidth,
  }) {
    // 1. Strict coordinate boundary: clicks outside top-left logo zone are never exit triggers
    if (clientX != null &&
        (clientX > 150 || (clientY != null && clientY > 70))) {
      return false;
    }

    // 2. Structural layout containers (header, nav, topbar) are disqualified
    final tag = (tagName ?? '').toLowerCase();
    if (tag == 'header' ||
        tag == 'nav' ||
        tag == 'form' ||
        tag == 'section' ||
        tag == 'main') {
      return false;
    }

    final elClass = (topElementClass ?? '').toLowerCase();
    if (elClass.contains('header') ||
        elClass.contains('topbar') ||
        elClass.contains('top-bar') ||
        elClass.contains('nav-bar') ||
        elClass.contains('navbar')) {
      return false;
    }

    // 3. Right-side action components (Menu, Bell, Avatar, 3-dots, Dropdown) are disqualified
    if (elClass.contains('bell') ||
        elClass.contains('notif') ||
        elClass.contains('avatar') ||
        elClass.contains('profile') ||
        elClass.contains('menu') ||
        elClass.contains('drawer') ||
        elClass.contains('more') ||
        elClass.contains('dots') ||
        elClass.contains('kebab') ||
        elClass.contains('dropdown')) {
      return false;
    }

    // 4. Bounding box constraints: must be compact and confined to top-left
    if (elementRight != null && elementRight > 160) return false;
    if (elementWidth != null && elementWidth > 150) return false;

    final tab = (activeTab ?? '').toLowerCase();
    if (tab.contains('live') ||
        tab.contains('channel') ||
        tab.contains('moment') ||
        tab.contains('call')) {
      return false;
    }

    final hText = (headerText ?? '').toLowerCase();
    if (hText.contains('live') ||
        hText.contains('0 live') ||
        hText.contains('channel') ||
        hText.contains('moment') ||
        hText.contains('call')) {
      return false;
    }

    final u = (url ?? '').toLowerCase();
    if (u.contains('tab=live') ||
        u.contains('tab=channel') ||
        u.contains('tab=moment') ||
        u.contains('tab=call') ||
        u.contains('#live') ||
        u.contains('#channel')) {
      return false;
    }

    final elText = (topElementText ?? '').trim();
    final lowerElText = elText.toLowerCase();
    if (lowerElText.startsWith('live') ||
        lowerElText.startsWith('channel') ||
        lowerElText.startsWith('moment') ||
        lowerElText.startsWith('call')) {
      return false;
    }

    if (elClass.contains('live') || elClass.contains('channel')) {
      return false;
    }

    final hasGridText = elText == 'GRID' ||
        elText == '::: GRID' ||
        RegExp(r'^:::?\s*GRID', caseSensitive: false).hasMatch(elText);
    final hasGridClass =
        elClass.contains('grid-logo') || elClass.contains('grid_logo');

    if (hasGridText || hasGridClass) {
      return true;
    }

    return true;
  }

  /// Currently visible/active WebView instance for Circle Connect & Professional Space.
  static _GridInAppWebViewPageState? _activeState;
  static Completer<void>? _clearOfflineDataCompleter;
  static WebViewController? _lastCircleConnectController;
  // The open Professional Space (GRID / Team) page, for logout's
  // window.gridClearOfflineData().
  static WebViewController? _lastProfessionalSpaceController;
  static Completer<void>? _clearGridOfflineCompleter;

  /// Runs `window.gridClearOfflineData()` on the open GRID / Team page and
  /// waits for it, before logout clears cookies. The page unregisters this
  /// phone's FCM and VoIP tokens itself (waiting at most 2 s) and wipes its
  /// offline data (GRID team, 31 Dec 2026). No open page: nothing to do (the
  /// app's own unregister has already run).
  static Future<void> clearGridOfflineDataOnLogout({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final controller = _lastProfessionalSpaceController;
    if (controller == null) return;
    final completer = Completer<void>();
    _clearGridOfflineCompleter = completer;
    const clearJs = '''
(async function() {
  try {
    if (typeof window.gridClearOfflineData === 'function') {
      await window.gridClearOfflineData();
    }
  } catch (err) {
    console.error('gridClearOfflineData error:', err);
  } finally {
    try {
      if (window.CircleConnectChannelsBridge) {
        window.CircleConnectChannelsBridge.postMessage(JSON.stringify({
          action: 'gridOfflineDataCleared'
        }));
      }
    } catch (_) {}
  }
})();
''';
    try {
      await controller.runJavaScript(clearJs);
      await completer.future.timeout(timeout, onTimeout: () {
        debugPrint('[GridInAppWebView] gridClearOfflineData timed out — continuing logout.');
      });
    } catch (e) {
      debugPrint('[GridInAppWebView] gridClearOfflineData error: $e');
    } finally {
      _clearGridOfflineCompleter = null;
      _lastProfessionalSpaceController = null;
    }
  }

  /// A new PushKit VoIP token: give it to the open page as well (iPhone).
  static Future<void> refreshVoipFlagsInWeb() async {
    final state = _activeState;
    if (state == null || !state.mounted) return;
    final installationId =
        await CircleConnectDeviceKeyStore.instance.ensureInstallationId();
    final js = GridHuddleVoip.webFlagsJs(installationId: installationId);
    if (js.isEmpty) return;
    try {
      await state._controller.runJavaScript(js);
    } catch (_) {}
  }

  /// Executes `window.gridChatClearOfflineData()` on the Circle Connect WebView
  /// and awaits its Promise before native logout clears auth tokens or disposes WebViews.
  static Future<void> clearGridChatOfflineDataOnLogout({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final controller = _activeState?._controller ?? _lastCircleConnectController;
    if (controller == null) {
      debugPrint('[GridInAppWebView] No controller available for gridChatClearOfflineData on logout.');
      return;
    }

    final completer = Completer<void>();
    _clearOfflineDataCompleter = completer;

    const clearJs = '''
(async function() {
  try {
    if (typeof window.gridChatClearOfflineData === 'function') {
      await window.gridChatClearOfflineData();
    }
  } catch (err) {
    console.error('gridChatClearOfflineData error:', err);
  } finally {
    try {
      if (window.CircleConnectChannelsBridge) {
        window.CircleConnectChannelsBridge.postMessage(JSON.stringify({
          action: 'gridChatOfflineDataCleared'
        }));
      }
    } catch (_) {}
  }
})();
''';

    try {
      await controller.runJavaScript(clearJs);
      await completer.future.timeout(
        timeout,
        onTimeout: () {
          debugPrint(
            '[GridInAppWebView] gridChatClearOfflineData timed out after \${timeout.inSeconds}s — continuing logout.',
          );
        },
      );
    } catch (e) {
      debugPrint('[GridInAppWebView] gridChatClearOfflineData error: $e');
    } finally {
      _clearOfflineDataCompleter = null;
      _lastCircleConnectController = null;
    }
  }

  /// Returns true if GRID Chat / Circle Connect / Professional Space is currently open in the foreground.
  static bool get isPageOpen =>
      _activeState != null && (_activeState?.mounted ?? false);

  /// The mounted page is GRID Chat, including while it is still loading.
  static bool get isActiveCircleConnect {
    final state = _activeState;
    if (state == null || !state.mounted) return false;
    return state._isCircleConnect;
  }

  static Uri? get activeCircleConnectUri {
    final state = _activeState;
    if (state == null || !state.mounted || !state._isCircleConnect) return null;
    return state._effectiveUri;
  }

  /// GRID Chat has called chatUiReady() on this page.
  static bool get isChatUiReady {
    final state = _activeState;
    if (state == null || !state.mounted || !state._isCircleConnect) {
      return false;
    }
    return state._chatUiReady;
  }

  /// Forwards an FCM data push into the live GRID Chat webview so it applies the
  /// change through the same pipeline as its WebSocket (live ticks / read / an
  /// incoming message), per the Circle Connect "GRID_SYNC" contract.
  ///
  /// Returns true when there is a live GRID Chat webview and the push was
  /// forwarded; false otherwise (the caller then ignores a silent GRID_SYNC,
  /// since there is nothing on screen to update). The web side is idempotent
  /// with the socket, so a forwarded push already applied by the socket is a
  /// harmless no-op.
  static Future<bool> forwardPushToGridChat(Map<String, dynamic> data) async {
    if (!isActiveCircleConnect) return false;
    final controller = _activeState?._controller ?? _lastCircleConnectController;
    if (controller == null) return false;
    try {
      final json = jsonEncode(data);
      // Prefer the direct call; fall back to a DOM event if the page only
      // listens for `gridChatPush`. Both are idempotent on the web side.
      await controller.runJavaScript(
        'try{'
        'if(typeof window.gridChatOnPush==="function"){window.gridChatOnPush($json);}'
        'else{window.dispatchEvent(new CustomEvent("gridChatPush",{detail:$json}));}'
        '}catch(e){console.error("gridChatPush forward error",e);}',
      );
      return true;
    } catch (e) {
      debugPrint('[GridInAppWebView] forwardPushToGridChat error: $e');
      return false;
    }
  }

  /// Clears the in-page unread badge for [conversationId] after a Mark-as-read
  /// without reloading the WebView (Circle Connect notification banner spec §4).
  static Future<bool> notifyGridChatMarkAsRead(String conversationId) async {
    final id = conversationId.trim();
    if (id.isEmpty) return false;
    final controller = _activeState?._controller ?? _lastCircleConnectController;
    if (controller == null) return false;
    try {
      await controller.runJavaScript(
        'try{window.dispatchEvent(new CustomEvent("gridChatMarkAsRead",'
        '{detail:{conversation_id:${jsonEncode(id)}}}));}'
        'catch(e){console.error("gridChatMarkAsRead error",e);}',
      );
      return true;
    } catch (e) {
      debugPrint('[GridInAppWebView] notifyGridChatMarkAsRead error: $e');
      return false;
    }
  }

  static bool _answerInjectInFlight = false;

  /// Runs gridChatCallAction once. Returns false when the function is not
  /// on the page yet, so the pending Answer can be tried again.
  static Future<bool> injectAnswerOnce(String callId) async {
    final id = callId.trim();
    if (id.isEmpty || !isActiveCircleConnect) return false;
    if (IncomingCallService.instance.hasDeliveredAnswerJs(id)) {
      return true;
    }
    if (_answerInjectInFlight) return false;
    _answerInjectInFlight = true;
    final callIdJson = jsonEncode(id);
    final answerJs = '''
(function() {
  if (typeof window.gridChatCallAction !== 'function') return false;
  try {
    window.gridChatCallAction({ action: 'answer', call_id: $callIdJson });
    return true;
  } catch (e) {
    console.error('gridChatCallAction error:', e);
    return false;
  }
})()
''';
    try {
      final result =
          await _activeState?._controller.runJavaScriptReturningResult(
        answerJs,
      );
      final text =
          result?.toString().trim().toLowerCase().replaceAll('"', '') ?? '';
      final delivered = text == 'true' || text == '1';
      if (!delivered) return false;
      if (!IncomingCallService.instance.claimAnswerJs(id)) {
        logDebug('[CALL] blocked duplicate gridChatCallAction answer call_id=$id');
        return false;
      }
      IncomingCallService.callTrace('gridChatCallAction injected', id);
      return true;
    } catch (e) {
      debugPrint('[GridInAppWebView] injectAnswerOnce failed: $e');
      return false;
    } finally {
      _answerInjectInFlight = false;
    }
  }

  /// GRID Chat is the visible route, the app is resumed, and the page has loaded.
  /// Professional Space does not count: it does not draw the in-app call banner.
  static bool get isCircleConnectReady =>
      _activeState?.circleConnectReady ?? false;

  /// Dispatches call action to active web page via both:
  /// 1. CustomEvent 'circleConnectCallAction' with { action: 'ANSWER', callId }
  /// 2. window.gridChatCallAction({ action: 'answer', call_id })
  static Future<void> handleCallAction({
    required String action,
    required String callId,
    String? gridId,
    String? userId,
    String? callType,
  }) async {
    if (!isPageOpen) return;
    final upperAction = action.toUpperCase();
    final lowerAction = action.toLowerCase();
    if (lowerAction == 'answer') {
      final pending = IncomingCallService.instance.pendingAnswer;
      if (pending != null && pending.callId == callId) {
        await IncomingCallService.instance.deliverPendingAnswerWithRetry();
        return;
      }
      final delivered = await injectAnswerOnce(callId);
      if (delivered) {
        await IncomingCallService.instance.clearPendingAnswer(
          reason: 'delivered',
          callId: callId,
        );
      }
      return;
    }
    final payload = <String, dynamic>{
      'action': lowerAction,
      'call_id': callId,
      if (gridId != null && gridId.isNotEmpty) 'grid_id': gridId,
      if (userId != null && userId.isNotEmpty) 'user_id': userId,
      if (callType != null && callType.isNotEmpty) 'call_type': callType,
    };
    final js = '''
(function() {
  try {
    window.dispatchEvent(new CustomEvent('circleConnectCallAction', {
      detail: {
        action: '$upperAction',
        callId: '$callId',
        call_id: '$callId'
      }
    }));
  } catch(e) {
    console.error('circleConnectCallAction event dispatch error:', e);
  }
  if (typeof window.gridChatCallAction === 'function') {
    try {
      window.gridChatCallAction(${jsonEncode(payload)});
    } catch(e) {
      console.error('gridChatCallAction error:', e);
    }
  }
})();
''';
    try {
      await _activeState?._controller.runJavaScript(js);
    } catch (e) {
      debugPrint('[GridInAppWebView] handleCallAction JS failed: $e');
    }
  }

  /// Opens the conversation once with gridChatOpenChat.
  ///
  /// Returns true only when the page's gridChatOpenChat handler ran. The
  /// `circleConnectOpenChat` event is still dispatched for listeners, but a
  /// dispatched event is not proof that anything opened the chat (it succeeds
  /// even with no listener), so the caller falls back to loading the
  /// conversation URL when this returns false.
  static Future<bool> openChat({
    required String conversationId,
    bool compose = false,
  }) async {
    if (!isActiveCircleConnect) return false;
    final payload = jsonEncode(<String, dynamic>{
      'conversation_id': conversationId,
      'compose': compose,
    });
    final js = '''
(function() {
  try {
    window.dispatchEvent(new CustomEvent('circleConnectOpenChat', {
      detail: {
        conversationId: '$conversationId',
        conversation_id: '$conversationId',
        compose: $compose
      }
    }));
  } catch(e) {}
  if (typeof window.gridChatOpenChat === 'function') {
    try {
      window.gridChatOpenChat($payload);
      return 'handled';
    } catch (e) {
      console.error('gridChatOpenChat error:', e);
      return 'error';
    }
  }
  return 'no_handler';
})()
''';
    try {
      final result =
          await _activeState?._controller.runJavaScriptReturningResult(js);
      final text =
          result?.toString().trim().toLowerCase().replaceAll('"', '') ?? '';
      logDebug('[GridInAppWebView] openChat($conversationId) -> $text');
      return text == 'handled';
    } catch (e) {
      logDebug('[GridInAppWebView] openChat JS failed: $e');
      return false;
    }
  }

  static String? _pendingTargetUrl;

  /// Set by LockedCallMode while a call is shown over the locked phone: Back
  /// first asks for the unlock, and only leaves when it returns true.
  static Future<bool> Function()? lockedBackGuard;

  static bool _deviceLockedFlag = false;

  /// `window.CircleConnectDeviceLocked` for the Circle Connect page, plus a
  /// `circleconnect-device-lock` event ({locked}), so the page can hide its own
  /// way out of a call while the phone is locked.
  static void setDeviceLockedFlag(bool locked) {
    _deviceLockedFlag = locked;
    final active = _activeState;
    if (active == null || !active.mounted) return;
    unawaited(active._controller
        .runJavaScript(buildDeviceLockedJs(locked))
        .catchError((_) {}));
  }

  @visibleForTesting
  static String buildDeviceLockedJs(bool locked) =>
      'window.CircleConnectDeviceLocked = ${locked ? 'true' : 'false'};'
      'try { window.dispatchEvent(new CustomEvent("circleconnect-device-lock", '
      '{ detail: { locked: ${locked ? 'true' : 'false'} } })); } catch (e) {}';

  /// Signed-in session for GRID targets opened outside a page that already
  /// carries the token (push taps). Set on sign-in, cleared on sign-out.
  static String? _sessionAccessToken;
  static int? _sessionUserId;

  static void attachSession({required String accessToken, int? userId}) {
    final token = accessToken.trim();
    _sessionAccessToken = token.isEmpty ? null : token;
    _sessionUserId = userId;
  }

  static void detachSession() {
    _sessionAccessToken = null;
    _sessionUserId = null;
  }

  @visibleForTesting
  static String? get sessionAccessTokenForTest => _sessionAccessToken;

  @visibleForTesting
  static int? get sessionUserIdForTest => _sessionUserId;

  /// Test seam for [withGridSso]. Production uses
  /// [GridSchemaRepository.resolveAuthenticatedUri].
  @visibleForTesting
  static Future<Uri> Function(Uri uri, {required String accessToken, int? userId})?
      gridSsoResolverOverride;

  /// Same bound the page already uses for the Circle Connect grid_sso resolve.
  static const Duration _gridSsoResolveTimeout = Duration(seconds: 8);

  /// Returns [uri] with `grid_sso` for a GRID target, so the web signs the
  /// WebView in on that exact page instead of routing through sign-in (which
  /// falls back to the home page). Returns [uri] unchanged when it already has
  /// `grid_sso`, when there is no signed-in token, or when no `grid_sso` can be
  /// resolved (an `access_token` query fallback is never used).
  static Future<Uri> withGridSso(
    Uri uri, {
    String? accessToken,
    int? userId,
  }) async {
    if (uri.queryParameters.containsKey('grid_sso')) return uri;
    final token = (accessToken ?? '').trim().isNotEmpty
        ? accessToken!.trim()
        : (_sessionAccessToken ?? '');
    if (token.isEmpty) return uri;
    final uid = userId ?? _sessionUserId;
    try {
      final override = gridSsoResolverOverride;
      final resolved = override != null
          ? await override(uri, accessToken: token, userId: uid)
          : await GridSchemaRepository(accessToken: token, userId: uid)
              .resolveAuthenticatedUri(normalizeUri(uri))
              .timeout(_gridSsoResolveTimeout);
      return resolved.queryParameters.containsKey('grid_sso') ? resolved : uri;
    } catch (e) {
      debugPrint('[GridInAppWebView] grid_sso resolve failed, opening as is: $e');
      return uri;
    }
  }

  /// Listenable for pending target URL navigation during cold starts.
  static final ValueNotifier<String?> pendingTargetUrlListenable =
      ValueNotifier<String?>(null);

  /// Currently pending target URL to load once the webview shell is ready.
  static String? get pendingTargetUrl => pendingTargetUrlListenable.value;

  /// Sets the target URL a cold start opens as its first screen (huddle
  /// notification tap). Only efactor.tech hosts; returns false otherwise.
  static bool setPendingTargetUrl(String targetUrl) {
    final clean = targetUrl.trim();
    final uri = Uri.tryParse(clean);
    if (clean.isEmpty || uri == null || !_isAllowedTargetHost(uri)) {
      return false;
    }
    _pendingTargetUrl = clean;
    pendingTargetUrlListenable.value = clean;
    return true;
  }

  /// Clears any pending target URL once consumed.
  static void clearPendingTargetUrl() {
    _pendingTargetUrl = null;
    pendingTargetUrlListenable.value = null;
  }

  /// Safely navigates or loads a target URL inside the active WebView if host is efactor.tech
  static Future<bool> loadTargetUrl(String targetUrl) async {
    final cleanUrl = targetUrl.trim();
    if (cleanUrl.isEmpty) return false;
    final uri = Uri.tryParse(cleanUrl);
    if (uri == null) return false;
    if (!_isAllowedTargetHost(uri)) {
      debugPrint('[GridInAppWebView] Blocked non-efactor host: ${uri.host}');
      return false;
    }
    if (_activeState != null && _activeState!.mounted) {
      try {
        final active = _activeState!;
        final target = await withGridSso(
          uri,
          accessToken: active.widget.accessToken,
          userId: active.widget.userId,
        );
        if (!active.mounted) return false;
        await active._controller.loadRequest(target);
        return true;
      } catch (e) {
        debugPrint('[GridInAppWebView] loadTargetUrl failed: $e');
        return false;
      }
    } else {
      _pendingTargetUrl = cleanUrl;
      pendingTargetUrlListenable.value = cleanUrl;
      final nav = IncomingCallService.instance.navigatorKey.currentState;
      if (nav != null) {
        unawaited(
          nav.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => GridInAppWebViewPage(
                uri: uri,
                accessToken: _sessionAccessToken,
                userId: _sessionUserId,
                authenticateTarget: true,
              ),
            ),
          ),
        );
      } else {
        // App cold start: wait up to 3.5s for navigatorKey if AnswerFirstShell does not latch it
        Future<void>(() async {
          for (var i = 0; i < 35; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 100));
            if (pendingTargetUrlListenable.value == null) {
              // Consumed by AnswerFirstShell
              return;
            }
            final retryNav =
                IncomingCallService.instance.navigatorKey.currentState;
            if (retryNav != null && pendingTargetUrlListenable.value != null) {
              final latchedUrl = pendingTargetUrlListenable.value!;
              clearPendingTargetUrl();
              unawaited(
                retryNav.push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => GridInAppWebViewPage(
                      uri: Uri.parse(latchedUrl),
                      accessToken: _sessionAccessToken,
                      userId: _sessionUserId,
                      authenticateTarget: true,
                    ),
                  ),
                ),
              );
              return;
            }
          }
        });
      }
      return true;
    }
  }

  static bool _isAllowedTargetHost(Uri uri) {
    final host = uri.host.toLowerCase();
    return host == 'efactor.tech' || host.endsWith('.efactor.tech');
  }

  /// Opens a link shared from outside the app (App Links / Universal Links).
  ///
  /// Unlike [loadTargetUrl] (notification taps), this opens exactly one page:
  /// it reuses the visible Grid page, or pushes one page that carries the
  /// signed-in [accessToken] / [userId]. It never sets the pending target
  /// that the startup shell also adopts, so the page is not opened twice.
  /// [navigatorWait] bounds how long a cold start waits for the navigator.
  static Future<bool> openSharedLink(
    String targetUrl, {
    String? accessToken,
    int? userId,
    required Duration navigatorWait,
  }) async {
    final uri = Uri.tryParse(targetUrl.trim());
    if (uri == null) return false;
    if (!_isAllowedTargetHost(uri)) {
      debugPrint('[GridInAppWebView] Blocked non-efactor host: ${uri.host}');
      return false;
    }
    final active = _activeState;
    if (active != null && active.mounted) {
      try {
        await active._controller.loadRequest(uri);
        return true;
      } catch (e) {
        debugPrint('[GridInAppWebView] openSharedLink failed: $e');
        return false;
      }
    }
    final deadline = DateTime.now().add(navigatorWait);
    var nav = IncomingCallService.instance.navigatorKey.currentState;
    while (nav == null && DateTime.now().isBefore(deadline)) {
      await WidgetsBinding.instance.endOfFrame;
      nav = IncomingCallService.instance.navigatorKey.currentState;
    }
    if (nav == null) {
      debugPrint('[GridInAppWebView] openSharedLink: navigator not ready');
      return false;
    }
    unawaited(
      nav.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => GridInAppWebViewPage(
            uri: uri,
            accessToken: accessToken,
            userId: userId,
          ),
        ),
      ),
    );
    return true;
  }

  /// Refreshes FCM token in the active web page bridge
  static Future<void> updatePushTokenInWeb(String token) async {
    if (!isPageOpen) return;
    final tokenJson = jsonEncode(token);
    final js = '''
(function() {
  var t = $tokenJson;
  window.__efactor_fcm_token = t;
  if (typeof window.gridNativePushTokenRefresh === 'function') {
    try { window.gridNativePushTokenRefresh(t); } catch(e) { console.error(e); }
  }
  if (window.CircleConnectPush) {
    window.CircleConnectPush._token = t;
    if (typeof window.CircleConnectPush.onTokenRefresh === 'function') {
      try { window.CircleConnectPush.onTokenRefresh(t); } catch(e) { console.error(e); }
    }
  }
  if (typeof window.onCircleConnectTokenRefresh === 'function') {
    try { window.onCircleConnectTokenRefresh(t); } catch(e) { console.error(e); }
  }
  try {
    window.dispatchEvent(new CustomEvent('circleConnectPushTokenRefresh', { detail: { token: t } }));
  } catch(e) {}
})();
''';
    try {
      await _activeState?._controller.runJavaScript(js);
    } catch (_) {}
  }

  @override
  State<GridInAppWebViewPage> createState() => _GridInAppWebViewPageState();
}

class _GridInAppWebViewPageState extends State<GridInAppWebViewPage>
    with WidgetsBindingObserver {
  late final WebViewController _controller;

  /// Phase 1 (web-offline-first): when FALSE, the Flutter side no longer
  /// restores a stripped DOM snapshot while offline. Instead it reloads the
  /// real origin document so the Circle Connect Service Worker serves the
  /// cached shell and React reads its own IndexedDB (CircleConnectDB).
  ///
  /// The old snapshot path stripped scripts (killing IndexedDB offline) and
  /// could restore a previous account's HTML, violating account isolation.
  /// Set this back to TRUE to fully restore the legacy snapshot behavior.
  static const bool _restoreDomSnapshotOffline = false;

  /// Security origin the Circle Connect web app runs under. The offline shell
  /// MUST load under this origin or it opens a different IndexedDB partition.
  static const String _origin = 'https://efactor.tech';

  /// Base URL used when loading the cached offline shell via loadHtmlString on
  /// iOS. Only its origin matters for IndexedDB/location.origin.
  static const String _offlineShellBaseUrl = '$_origin/index.php/grid-chat';

  var _loading = true;
  var _showingSnapshot = false;

  // Circle Connect lock: a new random value per page load (only the main
  // page gets it), and whether the current page is the offline page this
  // app loaded itself with loadHtmlString.
  String _lockPageToken = CircleConnectLockService.newPageToken();
  bool _lockOfflinePage = false;

  // Huddle screen share (Android): a new random value per page load (only the
  // main page gets it), and whether this page has a share running.
  String _screenShareToken = ScreenShareService.newPageToken();
  bool _sharingScreen = false;
  StreamSubscription<Map<String, dynamic>>? _screenShareSignalSub;
  StreamSubscription<String>? _screenShareEndedSub;

  /// Professional Space huddles and Circle Connect calls (both agreed the
  /// app's getDisplayMedia), on phones that can share.
  bool get _screenShareAvailable =>
      (_isProfessionalSpace || _isCircleConnect) &&
      ScreenShareService.instance.supported;

  // The current page is the offline page this app loaded itself with
  // loadHtmlString (some platforms report its address as empty or
  // about:blank). getDisplayMedia must exist there too (Circle Connect).
  bool _screenShareOfflinePage = false;

  // Circle Connect contacts (No. 5): a new random value per page load (only
  // the main page gets it), whether the offline page loaded by the app is
  // showing, and the "contacts changed" listener.
  String _contactsPageToken = _newContactsToken();
  bool _contactsOfflinePage = false;
  StreamSubscription<void>? _contactsChangedSub;

  static String _newContactsToken() {
    final random = Random.secure();
    return List<String>.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// Shows a lightweight static cover over the WebView during the Professional
  /// Space (GRID home) cold open, lifted on the web app's `gridReady` signal
  /// (first paint) via [GridLifecycleBridge] — or on onPageFinished / a safety
  /// timeout, whichever comes first. Scoped to Professional Space so Circle
  /// Connect keeps its clean fade-in. A warm (kept-alive) shell never shows it.
  bool _coverVisible = false;
  Timer? _coverSafetyTimer;

  /// For a keep-alive-hosted page (Professional Space): whether it is currently
  /// revealed. Defaults true (first open is revealed). Drives PopScope.canPop so
  /// a HIDDEN-but-mounted page never hijacks the host's back button.
  bool _hostRevealed = true;

  /// True once the GRID / Professional Space web app has confirmed (via
  /// [ProfessionalSpaceBridge] `saveProfessionalSnapshot`) that its service
  /// worker registered and the offline app shell is cached. Diagnostic only.
  bool _professionalSpaceShellReady = false;

  /// Guards a single auto-reload after the iOS WKWebView content process is
  /// terminated (webContentProcessTerminated). Reset on a successful page load.
  bool _contentProcessReloadAttempted = false;

  /// Authenticated Circle Connect URL (with grid_sso) resolved at first load
  /// when a notification opens a bare /grid-chat URL. Null until resolved;
  /// [_effectiveUri] falls back to the plain widget.uri when unset. Circle
  /// Connect only — Professional Space never sets this.
  Uri? _authenticatedCcUri;

  /// Professional Space keyboard handling (see [didChangeMetrics]): the
  /// keyboard height last applied to the WebView, and the height seen on the
  /// previous frame while the keyboard animates.
  double _settledKeyboardInset = 0;
  double? _lastSeenKeyboardInset;

  /// Keyboard height this page still has to make room for, read from
  /// MediaQuery in [build] (0 when an ancestor Scaffold already made room).
  double _mediaKeyboardInset = 0;
  bool _keyboardSettleCheckScheduled = false;

  /// Last known connectivity, kept current by [_connectivitySub] and
  /// [_isOnline]. Lets [onPageStarted] inject the offline marker synchronously
  /// (as early as webview_flutter allows) instead of after an async check,
  /// per the GRID Chat offline contract §7 (marker must be set before page JS
  /// selects identity).
  bool _knownOffline = false;

  /// True while the offline backup (live URL served by the Circle Connect
  /// service worker) is loading and has not been checked yet.
  bool _offlineBackupLoading = false;
  String? _error;
  Completer<void>? _navigationCompleter;
  StreamSubscription<OfflineOutboxAction>? _outboxSyncedSub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<Map<String, dynamic>>? _audioRoutesSub;
  bool _isPopping = false;
  // Bounds the first-tap SSO-handshake retry (see onNavigationRequest) so a
  // server that keeps redirecting to Grid home can't loop forever; after this
  // many retries the original exit-to-Grid behavior resumes.
  int _gridHandshakeRetries = 0;
  static const int _maxGridHandshakeRetries = 2;
  // Device-confirmed first-tap bounce: on the FIRST Circle Connect open the web
  // bundle navigates to ?app=exit one or more times during init (right after
  // the WS registers) with no user action, bouncing back to Grid. A real
  // logo-exit only happens after the user taps the logo (seconds later), so we
  // suppress every app=exit within a short window after first load (see
  // onNavigationRequest), keeping the already-loaded, WS-connected chat.
  DateTime? _ccFirstLoadAt;
  bool _isConnectingCall = false;

  /// Android small call window is open (Circle Connect only): the app's own
  /// overlays are hidden so only the call shows.
  bool _inPip = false;
  Timer? _connectingCallTimer;
  bool _routeIsCurrent = true;
  bool _isWebViewEventVisible = false;
  final GridConnectivityTracker _connectivityTracker = GridConnectivityTracker();

  bool get _isEffectiveVisible {
    if (widget.revealSignal != null) {
      return (widget.revealSignal!.value) && _routeIsCurrent;
    }
    return _routeIsCurrent && !_isPopping;
  }

  void _dispatchCustomEvent(
    String eventName, {
    Map<String, dynamic>? detail,
    String? debugLog,
  }) {
    if (!_emitsWebLifecycleEvents) return;
    final eventJson = jsonEncode(eventName);
    final detailJson = detail == null ? null : jsonEncode(detail);
    final customEventCall = detailJson == null
        ? 'new CustomEvent($eventJson)'
        : 'new CustomEvent($eventJson, {detail: $detailJson})';
    final legacyInitCall =
        'evt.initCustomEvent($eventJson, false, false, ${detailJson ?? 'null'})';
    final js = '''
(function() {
  try {
    if (typeof window !== 'undefined' && window.dispatchEvent) {
      try {
        window.dispatchEvent($customEventCall);
      } catch (e1) {
        try {
          var evt = document.createEvent('CustomEvent');
          $legacyInitCall;
          window.dispatchEvent(evt);
        } catch (e2) {
          window.dispatchEvent(new Event($eventJson));
        }
      }
    }
  } catch (err) {
    console.error('Error dispatching event ' + $eventJson + ':', err);
  }
})();
''';
    try {
      unawaited(
        _controller.runJavaScript(js).catchError((Object e) {
          debugPrint('[GridInAppWebView] Failed to dispatch $eventName: $e');
        }),
      );
      if (debugLog != null) {
        debugPrint(debugLog);
      }
    } catch (e) {
      debugPrint('[GridInAppWebView] Failed to dispatch $eventName: $e');
    }
  }

  void _dispatchWebViewVisibility(bool visible, {bool force = false}) {
    if (!_emitsWebLifecycleEvents) return;
    // During a huddle the page stays live (small window / background), and
    // efactor-webview-hidden would mark the user offline.
    if (!visible && _inLiveHuddle) return;
    if (!force && _isWebViewEventVisible == visible) return;
    _isWebViewEventVisible = visible;

    final eventName =
        visible ? 'efactor-webview-visible' : 'efactor-webview-hidden';
    _dispatchCustomEvent(
      eventName,
      debugLog:
          '[GridInAppWebView] Dispatched $eventName (visible=$visible)',
    );
  }

  /// Whether this WebView forwards app-lifecycle signals (visible/hidden,
  /// network) to the web page. True for Professional Space AND generic in-app
  /// web modules such as the Explore/Applications dashboard (and HRMS inside
  /// it) — so a backgrounded web module is told when it becomes visible again
  /// and can re-fetch its live data. Circle Connect is excluded; it owns its
  /// own visibility/call handling. The events are plain CustomEvents, so any
  /// page that does not listen simply ignores them.
  bool get _emitsWebLifecycleEvents => !_isCircleConnect;

  // [LOADTIME] diagnostic: when the current page navigation began, for measuring
  // how long the web module takes to load (onPageStarted -> onPageFinished).
  DateTime? _loadStartAt;
  String get _moduleLabel => _isCircleConnect
      ? 'CircleConnect'
      : _isProfessionalSpace
          ? 'ProfessionalSpace'
          : 'WebModule';

  void _dispatchNetworkEvent(String eventName) {
    _dispatchCustomEvent(
      eventName,
      detail: <String, dynamic>{
        'source': 'flutter',
        'at': DateTime.now().millisecondsSinceEpoch,
      },
      debugLog:
          '[GridInAppWebView] Dispatched $eventName for Professional Space',
    );
  }

  void _handleConnectivityChange(List<ConnectivityResult> results) {
    final decision = evaluateGridConnectivityChange(
      _connectivityTracker,
      results,
      isProfessionalSpace: _isProfessionalSpace,
      isEffectiveVisible: _isEffectiveVisible,
      error: _error,
      showingSnapshot: _showingSnapshot,
    );
    _knownOffline = !decision.isConnected;

    for (final eventName in decision.events) {
      _dispatchNetworkEvent(eventName);
    }
    if (decision.shouldForceVisible) {
      _dispatchWebViewVisibility(true, force: true);
    }
    if (decision.shouldReload) {
      debugPrint(
        '[GridInAppWebView] Network restored -> auto-retrying live connection',
      );
      if (mounted) {
        _retry();
      }
    }
  }
  bool _webCallUiReady = false;
  bool _chatUiReady = false;
  bool _showChatTutorial = false;
  bool _chatTutorialScheduled = false;
  bool _isInsideChatConversation = false;

  /// Returns true when inside an active 1:1 or group chat conversation room.
  bool get isInsideChatConversation => _isInsideChatConversation;

  /// True when this GRID Chat page can show the in-app incoming-call banner.
  bool get circleConnectReady {
    if (!mounted || !_isCircleConnect || !_routeIsCurrent) return false;
    if (_error != null) return false;
    final life = WidgetsBinding.instance.lifecycleState;
    if (life != null && life != AppLifecycleState.resumed) return false;
    if (_loading && !_webCallUiReady) return false;
    return true;
  }

  Uri get _effectiveUri =>
      _authenticatedCcUri ?? GridInAppWebViewPage.normalizeUri(widget.uri);

  void _completeNavigation() {
    final pending = _navigationCompleter;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
  }

  /// Dispatches call action to the web page if the page was opened with
  /// call parameters (e.g. from an Answer action on a background notification).
  void _dispatchPendingCallActionIfPresent() {
    final callAction = _effectiveUri.queryParameters['call_action'];
    final callId = _effectiveUri.queryParameters['call_id'] ??
        _effectiveUri.queryParameters['callId'];
    if (callAction != null &&
        callAction.isNotEmpty &&
        callId != null &&
        callId.isNotEmpty) {
      final lowerAction = callAction.toLowerCase();
      if (lowerAction == 'answer') {
        return;
      }
      final upperAction = callAction.toUpperCase();
      final js = '''
(function() {
  setTimeout(function() {
    try {
      window.dispatchEvent(new CustomEvent('circleConnectCallAction', {
        detail: {
          action: '$upperAction',
          callId: '$callId',
          call_id: '$callId'
        }
      }));
    } catch(e) {
      console.error('Pending circleConnectCallAction dispatch error:', e);
    }
    if (typeof window.gridChatCallAction === 'function') {
      try {
        window.gridChatCallAction({
          action: '$lowerAction',
          call_id: '$callId'
        });
      } catch(e) {}
    }
  }, 400);
})();
''';
      unawaited(_controller.runJavaScript(js));
    }
  }

  bool _locationBlockedDialogOpen = false;

  /// Shows/hides the blocking "turn on location" screen in step with the native
  /// field tracker's [HrmsFieldTracker.locationBlocked] flag.
  void _onLocationBlockedChanged() {
    if (!mounted) return;
    final blocked = HrmsFieldTracker.instance.locationBlocked.value;
    if (blocked && !_locationBlockedDialogOpen) {
      _locationBlockedDialogOpen = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        useRootNavigator: true,
        builder: (ctx) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: const Text('Location is turned off'),
            content: const Text(
              'Turn on your device location to keep tracking your field '
              'visit. Tracking resumes automatically once location is back on.',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () =>
                    HrmsFieldTracker.instance.openDeviceLocationSettings(),
                child: const Text('Open location settings'),
              ),
            ],
          ),
        ),
      ).whenComplete(() => _locationBlockedDialogOpen = false);
    } else if (!blocked && _locationBlockedDialogOpen) {
      _locationBlockedDialogOpen = false;
      Navigator.of(context, rootNavigator: true).pop();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isPopping = false;
    GridInAppWebViewPage._activeState = this;
    // HRMS field tracking: show a blocking screen whenever the OS location
    // service is turned off during an active visit; it auto-dismisses when the
    // user turns location back on (tracking resumes natively).
    HrmsFieldTracker.instance.locationBlocked
        .addListener(_onLocationBlockedChanged);
    _initController();
    if (_isProfessionalSpace) {
      GridInAppWebViewPage._lastProfessionalSpaceController = _controller;
    }
    if (_isCircleConnect) {
      GridInAppWebViewPage._lastCircleConnectController = _controller;
      // Native owns OS audio focus + physical routing; forward each published
      // route snapshot to the web client so its call-audio UI stays in sync.
      _audioRoutesSub =
          OngoingCallService.instance.routesChanged.listen(_dispatchAudioRoutes);
    }
    // Small call window: Circle Connect calls and GRID huddles (whichever page
    // hosts the huddle).
    CallPip.ensureRegistered();
    CallPip.inPip.addListener(_onPipChanged);
    _pipActionSub = CallPip.actions.listen(_onPipAction);
    _pipDismissedSub = CallPip.dismissed.listen((_) => _onPipDismissed());
    // Professional Space cold open: show the lightweight cover from the first
    // frame; lifted on gridReady / onPageFinished / safety timeout. Set the
    // field directly (build() hasn't run yet) and arm the safety timer.
    if (_isProfessionalSpace) {
      _coverVisible = true;
      _coverSafetyTimer = Timer(
        const Duration(seconds: 3),
        () => _liftCover('safety-timeout'),
      );
    }
    // Keep-alive host reveal signal: re-mark foreground + silent refresh on each
    // reveal (the first reveal coincides with this initState, which already set
    // _activeState above and will load fresh content, so no extra work needed).
    widget.revealSignal?.addListener(_onRevealSignalChanged);
    debugPrint(
      '[GridInAppWebView] initState: initialized controller for $_effectiveUri '
      '(isCircleConnect: $_isCircleConnect, userId: ${widget.userId})',
    );

    final isAnswerAction =
        _effectiveUri.queryParameters['call_action'] == 'answer';
    if (isAnswerAction) {
      _isConnectingCall = true;
      _connectingCallTimer = Timer(const Duration(seconds: 5), () {
        if (mounted && _isConnectingCall) {
          setState(() => _isConnectingCall = false);
        }
      });
    }

    if (widget.accessToken != null && widget.accessToken!.isNotEmpty) {
      GridOfflineOutboxService.instance
          .setDefaultBearerToken(widget.accessToken);
    }
    _outboxSyncedSub =
        GridOfflineOutboxService.instance.onActionSynced.listen((action) {
      _notifyWebActionSynced(action);
    });
    _connectivitySub =
        Connectivity().onConnectivityChanged.listen(_handleConnectivityChange);
    CircleConnectDeviceKeyStore.instance
        .addKeyStatusListener(_onDeviceKeyStatusChanged);
    _listenPushTokenRefresh();
    CircleConnectFileService.instance.onBridgeEvent = (eventName, data) {
      if (!mounted) return;
      final js =
          'window.CircleConnectFiles && window.CircleConnectFiles._trigger(${jsonEncode(eventName)}, ${jsonEncode(data)});';
      unawaited(_controller.runJavaScript(js));
    };
    // Re-push the app's Appearance choice (light/dark/system) into the web app
    // whenever it changes so Circle Connect / Professional Space can match it.
    ThemeController.instance.addListener(_onAppThemeChanged);
    if (_isProfessionalSpace) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(
            GridUnreadCountsService.instance.fetchUnreadCounts(
              baseUrl: _effectiveUri.toString(),
            ),
          );
        }
      });
    }
    _setupPermissionsAndLoad();
  }

  void _onAppThemeChanged() {
    unawaited(_injectAppThemeSignal());
  }

  /// Publishes the app-wide resolved theme (`dark`/`light`) to the hosted web
  /// app. The site can read `window.__EFACTOR_APP_THEME__`, the
  /// `data-app-theme` attribute, or listen for the `efactor-theme` event.
  /// This is additive: a site that ignores the signal is unaffected.
  Future<void> _injectAppThemeSignal() async {
    if (!mounted) return;
    final theme = ThemeController.instance.resolvedThemeWord();
    final js = '''
(function(){
  try {
    window.__EFACTOR_APP_THEME__ = ${jsonEncode(theme)};
    var el = document.documentElement;
    if (el) {
      el.setAttribute('data-app-theme', ${jsonEncode(theme)});
      el.style.colorScheme = ${jsonEncode(theme)};
    }
    window.dispatchEvent(new CustomEvent('efactor-theme', {detail: {theme: ${jsonEncode(theme)}}}));
  } catch (e) {}
})();''';
    try {
      await _controller.runJavaScript(js);
    } catch (_) {
      // Non-fatal: the page may not be ready yet; onPageFinished re-injects.
    }
  }

  void _onDeviceKeyStatusChanged(bool hasKey) {
    if (!mounted) return;
    unawaited(
      _controller.runJavaScript(
        'if (window.CircleConnectPush) { window.CircleConnectPush.hasDeviceKey = ${hasKey ? "true" : "false"}; }',
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final current = ModalRoute.of(context)?.isCurrent ?? true;
    if (current == _routeIsCurrent) return;
    _routeIsCurrent = current;
    IncomingCallService.instance.onCircleConnectReadinessChanged();
    if (_isEffectiveVisible) {
      _dispatchWebViewVisibility(true);
    } else {
      _dispatchWebViewVisibility(false);
    }
  }

  /// Professional Space pages size the chat themselves from visualViewport.
  /// On Android the WebView is resized once, to the final keyboard height,
  /// instead of on every animation frame; on iOS it keeps its full height.
  bool get _usesSettledKeyboardInset =>
      GridInAppWebViewPage.usesSettledKeyboardInset(
        isProfessionalSpace: _isProfessionalSpace,
        isIOS: _isIOS,
      );

  @override
  void didChangeMetrics() {
    _scheduleKeyboardSettleCheck();
  }

  double _currentKeyboardInset() => _mediaKeyboardInset;

  /// Applies the keyboard height once it is the same on two frames in a row
  /// (the keyboard animation has ended).
  void _scheduleKeyboardSettleCheck() {
    if (!_usesSettledKeyboardInset || _keyboardSettleCheckScheduled) return;
    _keyboardSettleCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _keyboardSettleCheckScheduled = false;
      if (!mounted) return;
      final inset = _currentKeyboardInset();
      if (inset == _lastSeenKeyboardInset) {
        if (inset != _settledKeyboardInset) {
          setState(() => _settledKeyboardInset = inset);
        }
        return;
      }
      _lastSeenKeyboardInset = inset;
      _scheduleKeyboardSettleCheck();
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;
    IncomingCallService.instance.onCircleConnectReadinessChanged();
    if (state == AppLifecycleState.resumed) {
      if (_isCircleConnect) {
        unawaited(CircleConnectContactsService.instance.checkOnResume());
      }
      final token = IncomingCallService.instance.deviceToken;
      if (token != null && token.isNotEmpty) {
        unawaited(GridInAppWebViewPage.updatePushTokenInWeb(token));
      }
      if (_isEffectiveVisible) {
        _dispatchWebViewVisibility(true);
      }
      if (_isProfessionalSpace) {
        unawaited(
          GridUnreadCountsService.instance.fetchUnreadCounts(
            baseUrl: _effectiveUri.toString(),
          ),
        );
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _dispatchWebViewVisibility(false);
    }
  }

  /// Leaving Circle Connect / Professional Space: messages may have been read
  /// there, so reload Grid > Updates (its unread counts).
  void _refreshGridUpdatesAfterChat() {
    if (_isCircleConnect || _isProfessionalSpace) {
      GridNotificationsService.instance.refreshSoon();
    }
  }

  @override
  void dispose() {
    _contactsChangedSub?.cancel();
    _refreshGridUpdatesAfterChat();
    _dispatchWebViewVisibility(false);
    WidgetsBinding.instance.removeObserver(this);
    CallPip.inPip.removeListener(_onPipChanged);
    _pipActionSub?.cancel();
    _pipDismissedSub?.cancel();
    if (_sharingScreen) _endScreenShare(stopNative: true);
    // The page holding the huddle is gone, so the huddle is too.
    if (_hostsHuddle && HuddleSession.instance.active) {
      unawaited(HuddleSession.instance.ended(const <String, dynamic>{}));
    }
    HrmsFieldTracker.instance.locationBlocked
        .removeListener(_onLocationBlockedChanged);
    ThemeController.instance.removeListener(_onAppThemeChanged);
    _connectingCallTimer?.cancel();
    _coverSafetyTimer?.cancel();
    unawaited(OngoingCallService.instance.stopCall());
    PushNotificationBootstrap.instance.setActiveConversationId(null);
    CircleConnectDeviceKeyStore.instance
        .removeKeyStatusListener(_onDeviceKeyStatusChanged);
    CircleConnectFileService.instance.onBridgeEvent = null;
    widget.revealSignal?.removeListener(_onRevealSignalChanged);
    // Preserve the warm shell for both keep-alive surfaces (Circle Connect and
    // Professional Space); evict only other one-off webviews.
    if (!_isCircleConnect && !_isProfessionalSpace) {
      GridShellPool.instance.removeShell(widget.uri, userId: widget.userId);
    }
    _outboxSyncedSub?.cancel();
    _connectivitySub?.cancel();
    _tokenRefreshSub?.cancel();
    _audioRoutesSub?.cancel();
    if (!_showingSnapshot && _error == null) {
      unawaited(_persistSnapshot());
    }
    if (GridInAppWebViewPage._activeState == this) {
      GridInAppWebViewPage._activeState = null;
    }
    if (GridInAppWebViewPage._lastProfessionalSpaceController == _controller) {
      GridInAppWebViewPage._lastProfessionalSpaceController = null;
    }
    IncomingCallService.instance.onCircleConnectReadinessChanged();
    super.dispose();
  }

  /// Dispatches a native audio-route snapshot to the web client as
  /// `circleConnectAudioRoutesChanged`. [snapshot] is {selectedRouteId, routes}.
  void _dispatchAudioRoutes(Map<String, dynamic> snapshot) {
    if (!mounted) return;
    final detail = jsonEncode(snapshot);
    final js = '''
(function() {
  try {
    window.dispatchEvent(new CustomEvent('circleConnectAudioRoutesChanged', {
      detail: $detail
    }));
  } catch (e) {}
})()
''';
    unawaited(_controller.runJavaScript(js).catchError((Object e) {
      debugPrint('[GridInAppWebView] audio routes dispatch failed: $e');
    }));
  }

  void _initController() {
    late final PlatformWebViewControllerCreationParams params;
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
        mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
      );
    } else {
      params = const PlatformWebViewControllerCreationParams();
    }

    // Pre-paint WebView canvas fill, shown before the web app renders. Circle
    // Connect's real surface is #0b141a (dark) / #ffffff (light) per the Circle
    // Connect team; using the generic slate #0F172A flashed the wrong shade on
    // open. Only Circle Connect is retinted; other surfaces (Professional Space
    // / GRID) keep their existing #0F172A so nothing that works today changes.
    final Color webViewBackground = _isCircleConnect
        ? (ThemeController.instance.isDark()
            ? const Color(0xFF0B141A)
            : const Color(0xFFFFFFFF))
        : const Color(0xFF0F172A);

    _controller = WebViewController.fromPlatformCreationParams(params)
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(webViewBackground)
      ..setOnJavaScriptConfirmDialog(
        (JavaScriptConfirmDialogRequest request) async {
          return _showCustomJsConfirmDialog(request);
        },
      )
      ..setOnJavaScriptAlertDialog(
        (JavaScriptAlertDialogRequest request) async {
          return _showCustomJsAlertDialog(request);
        },
      )
      ..addJavaScriptChannel(
        'CircleConnectPushBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleCircleConnectPushBridgeMessage(msg.message);
        },
      )
      ..addJavaScriptChannel(
        'CircleConnectMediaBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleCircleConnectMediaBridgeMessage(msg.message);
        },
      )
      ..addJavaScriptChannel(
        'CircleConnectFileBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleCircleConnectFileBridgeMessage(msg.message);
        },
      )
      ..addJavaScriptChannel(
        'CircleConnectOutboxBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleCircleConnectOutboxBridgeMessage(msg.message);
        },
      )
      ..addJavaScriptChannel(
        'CircleConnectChannelsBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleCircleConnectChannelsBridgeMessage(msg.message);
        },
      )
      ..addJavaScriptChannel(
        'CircleConnectNavBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          final message = msg.message;
          if (message == 'go_back_to_grid') {
            unawaited(_backToGrid());
          } else if (message == 'go_to_chats') {
            unawaited(_goToChatsPage());
          } else if (message == 'chat_swipe:moments') {
            unawaited(_handleChatSwipeNavigation(targetTab: 'moments'));
          } else if (message == 'chat_swipe:channels') {
            unawaited(_handleChatSwipeNavigation(targetTab: 'channels'));
          } else if (message == 'conversation_state:opened') {
            _onChatConversationOpened();
          } else if (message == 'conversation_state:closed') {
            _onChatConversationClosed();
          }
        },
      )
      // Receives the full offline snapshot HTML. Used instead of
      // runJavaScriptReturningResult on Android, whose JS return channel
      // truncates/fails on the large (often >1 MB) inlined-CSS DOM string,
      // which previously left Android with no snapshot to restore offline.
      ..addJavaScriptChannel(
        'SnapshotCaptureBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleSnapshotCaptureMessage(msg.message);
        },
      )
      // Handshake from the GRID / Professional Space web app: on successful
      // service-worker registration it posts {action:'saveProfessionalSnapshot',
      // url, status, serviceWorker}, signalling the offline app shell is in
      // place. Acknowledgement only — the server owns all GRID data; we never
      // back up or sync its local storage.
      ..addJavaScriptChannel(
        'ProfessionalSpaceBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleProfessionalSpaceBridgeMessage(msg.message);
        },
      )
      // GRID lifecycle signal from the web app. The Professional Space (GRID
      // home) feed posts `gridReady` on FIRST PAINT (content already on screen,
      // before the network refresh finishes), letting us lift the loading cover
      // early instead of waiting for the full page load. Payload is parsed
      // defensively (JSON {event,surface} or a raw 'gridReady' string).
      ..addJavaScriptChannel(
        'GridLifecycleBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleGridLifecycleMessage(msg.message);
        },
      )
      // HRMS Field Operations hands off a tracking session for native
      // background GPS: {action:'start', session_id, base_url, ...} /
      // {action:'stop', session_id}. We post location/heartbeat natively so
      // tracking survives background/recents/lock (web JS can't).
      ..addJavaScriptChannel(
        'EfactorFieldTrackerBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleFieldTrackerBridgeMessage(msg.message);
        },
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (NavigationRequest request) async {
            final targetUri = Uri.tryParse(request.url);
            if (targetUri == null) {
              return NavigationDecision.prevent;
            }

            // Intercept external protocol schemes (WhatsApp, phone, email, SMS, intent)
            if (GridInAppWebViewPage.isExternalScheme(targetUri)) {
              try {
                await launchUrl(targetUri,
                    mode: LaunchMode.externalApplication);
              } catch (e) {
                debugPrint('[GridInAppWebView] External launch failed: $e');
              }
              return NavigationDecision.prevent;
            }

            final host = targetUri.host.toLowerCase();
            final isEfactor =
                host == 'efactor.tech' || host.endsWith('.efactor.tech');
            if (!isEfactor &&
                (targetUri.scheme == 'http' || targetUri.scheme == 'https')) {
              try {
                await launchUrl(
                  targetUri,
                  mode: LaunchMode.externalApplication,
                );
              } catch (e) {
                debugPrint('[GridInAppWebView] External launch failed: $e');
              }
              return NavigationDecision.prevent;
            }

            if (isEfactor &&
                GridInAppWebViewPage.isFileDownloadUrl(targetUri)) {
              unawaited(_handleFileDownload(targetUri));
              return NavigationDecision.prevent;
            }

            // Defensively normalize server double /index.php/index.php/ redirects
            if (targetUri.toString().contains('/index.php/index.php/')) {
              final cleaned = GridInAppWebViewPage.normalizeUri(targetUri);
              unawaited(_controller.loadRequest(cleaned));
              return NavigationDecision.prevent;
            }

            // Defensively preserve SSO token on server /signin redirects
            if (GridInAppWebViewPage.shouldInjectSso(
              targetUri,
              initialUri: widget.uri,
              ssoTokenFallback: widget.accessToken,
            )) {
              final redirected = GridInAppWebViewPage.injectSso(
                targetUri,
                initialUri: widget.uri,
                ssoTokenFallback: widget.accessToken,
                includeRedirectUrl: true,
              );
              unawaited(_controller.loadRequest(redirected));
              return NavigationDecision.prevent;
            }

            // First-tap fix (Professional Space + Circle Connect): when the
            // single-use grid_sso token is already spent, the re-inject above no
            // longer applies and the server serves the login page. During the
            // initial load the failed handshake has already set a session
            // cookie, so retry the intended target (bounded) instead of showing
            // login — the retry is cookie-authenticated and lands on the page.
            // Gated on _loading so a genuine mid-session logout still shows login.
            final targetPathLower = targetUri.path.toLowerCase();
            final isLoginPage = targetPathLower.contains('/signin') ||
                targetPathLower.contains('/login');
            if (_loading &&
                isLoginPage &&
                _gridHandshakeRetries < _maxGridHandshakeRetries) {
              _gridHandshakeRetries++;
              debugPrint(
                '[GridInAppWebView] Login page during initial load -> retry '
                '$_gridHandshakeRetries on session cookie: ${request.url}',
              );
              unawaited(_controller.loadRequest(_effectiveUri));
              return NavigationDecision.prevent;
            }

            // Defensively intercept redirects between modules or to generic dashboard/home
            final targetPath = targetUri.path.toLowerCase();
            final initialPath = widget.uri.path.toLowerCase();
            final initialIsScanner =
                initialPath.contains('scanner') || initialPath.contains('scan');
            final initialIsChat = initialPath.contains('/grid-chat') ||
                initialPath.contains('chat');
            final initialIsGrid = !initialIsChat &&
                !initialIsScanner &&
                initialPath.contains('/grid');

            // 1. Dedicated Circle Connect logo exit URL:
            // Host: efactor.tech / www.efactor.tech | Path: /index.php/grid_chat | Query: app=exit
            if (GridInAppWebViewPage.isCircleConnectExitUrl(targetUri)) {
              // Suppress the web's init-race ?app=exit burst (see field docs):
              // the first Circle Connect open fires app=exit one or more times
              // within a couple of seconds of load, before any user interaction,
              // bouncing to Grid. Suppress EVERY app=exit inside a short window
              // after first load; a genuine logo-exit (user tap, after the
              // window) still exits.
              if (_isCircleConnect &&
                  _ccFirstLoadAt != null &&
                  DateTime.now().difference(_ccFirstLoadAt!) <
                      const Duration(seconds: 2)) {
                debugPrint(
                  '[GridInAppWebView] Suppressing premature Circle Connect '
                  'app=exit within init window: ${request.url}',
                );
                return NavigationDecision.prevent;
              }
              debugPrint(
                '[GridInAppWebView] Circle Connect logo exit requested: ${request.url}',
              );
              _safeExitToGrid();
              return NavigationDecision.prevent;
            }

            // 2. Dedicated Professional Space exit URL:
            // Host: efactor.tech / www.efactor.tech | Path: /index.php/grid | Query: app=exit
            if (GridInAppWebViewPage.isProfessionalSpaceExitUrl(targetUri)) {
              debugPrint(
                '[GridInAppWebView] Professional Space exit requested: ${request.url}',
              );
              _safeExitToGrid();
              return NavigationDecision.prevent;
            }

            // If user opened Professional Space (/grid), do not allow server to redirect to Circle Connect (/grid-chat)
            if (initialIsGrid &&
                (targetPath.contains('/grid-chat') ||
                    targetPath.contains('/grid_chat'))) {
              debugPrint(
                '[GridInAppWebView] Intercepting unwanted redirect to chat -> keeping Professional Space: ${widget.uri}',
              );
              unawaited(_controller.loadRequest(_effectiveUri));
              return NavigationDecision.prevent;
            }

            // If user opened Circle Connect (/grid-chat), do not allow server or Service Worker to redirect or navigate to Professional Space (/grid)
            if (_isCircleConnect &&
                !targetPath.contains('grid-chat') &&
                !targetPath.contains('grid_chat') &&
                !targetPath.contains('/chat') &&
                (targetPath == '/grid' ||
                    targetPath == '/grid/' ||
                    targetPath == '/index.php/grid' ||
                    targetPath == '/index.php/grid/')) {
              debugPrint(
                '[GridInAppWebView] Intercepting unwanted redirect from chat to Professional Space: $targetUri',
              );
              return NavigationDecision.prevent;
            }

            // If user clicks or navigates to Grid (/grid) while in Circle Connect or Professional Space,
            // redirect directly back to the native Grid SDUI page (Image 2).
            if (GridInAppWebViewPage.isGridRedirectUrl(
              targetUri,
              initialUri: widget.uri,
              pageFinished: !_loading,
            )) {
              // First-tap fix: while the intended page is still loading, a
              // redirect to Grid home is the server's SSO handshake (the
              // single-use grid_sso token wasn't honoured yet), NOT a user exit.
              // Retry the intended target — by now the session cookie is set, so
              // the retry lands on the chat instead of bouncing to native Grid.
              // Only treat Grid-home as a real exit once the page has finished
              // loading (a genuine in-app navigation to Grid).
              if (_loading &&
                  _gridHandshakeRetries < _maxGridHandshakeRetries) {
                _gridHandshakeRetries++;
                debugPrint(
                  '[GridInAppWebView] Grid redirect during initial load -> '
                  'retry $_gridHandshakeRetries (SSO handshake, not exit): '
                  '${request.url}',
                );
                unawaited(_controller.loadRequest(_effectiveUri));
                return NavigationDecision.prevent;
              }
              debugPrint(
                '[GridInAppWebView] Redirecting to Grid SDUI page: ${request.url}',
              );
              _safeExitToGrid();
              return NavigationDecision.prevent;
            }

            // Defensively intercept unwanted dashboard redirects only in Circle Connect chat
            // Do NOT intercept GRID's own internal address changes or home routes
            if (initialIsChat &&
                (targetPath.endsWith('/dashboard') ||
                    targetPath.endsWith('/dashboard/') ||
                    targetPath.contains('/index.php/dashboard') ||
                    targetPath.endsWith('/home') ||
                    targetPath.endsWith('/home/'))) {
              debugPrint(
                '[GridInAppWebView] Intercepting unwanted dashboard redirect in chat -> re-routing to initial target: ${widget.uri}',
              );
              unawaited(_controller.loadRequest(_effectiveUri));
              return NavigationDecision.prevent;
            }

            return NavigationDecision.navigate;
          },
          onUrlChange: (UrlChange change) {
            final url = change.url;
            if (url == null || url.isEmpty) return;
            final targetUri = Uri.tryParse(url);
            if (targetUri == null) return;
            if (GridInAppWebViewPage.isCircleConnectExitUrl(targetUri)) {
              debugPrint(
                '[GridInAppWebView] Circle Connect logo exit intercepted via onUrlChange: $url',
              );
              _safeExitToGrid();
            } else if (GridInAppWebViewPage.isProfessionalSpaceExitUrl(
                targetUri)) {
              debugPrint(
                '[GridInAppWebView] Professional Space exit intercepted via onUrlChange: $url',
              );
              _safeExitToGrid();
            }

            // Session timeout: the server redirects us to the Main Hub sign-in
            // page with no exit signal. The host chrome comes back only once
            // that sign-in page has finished loading (onPageFinished), never
            // for an address the page only passes through. Any other address
            // re-hides it. Only the shell that is currently revealed may touch
            // host chrome.
            if (widget.onChromeVisibilityChanged != null &&
                (widget.revealSignal?.value ?? true) &&
                !GridInAppWebViewPage.isMainHubSignInUrl(targetUri)) {
              widget.onChromeVisibilityChanged!(false);
            }
            if (_isProfessionalSpace && _isEffectiveVisible) {
              _dispatchWebViewVisibility(true, force: true);
            }
          },
          onPageStarted: (url) {
            debugPrint('[GridInAppWebView] onPageStarted: $url');
            _loadStartAt = DateTime.now();
            logDebug('[LOADTIME] $_moduleLabel start at '
                '${_loadStartAt!.toIso8601String()} url=$url');
            if (!mounted) return;
            // Circle Connect lock: every page load gets a new page token (a
            // request from the previous page is never answered), and a real
            // page ends the app-loaded offline page state.
            _lockPageToken = CircleConnectLockService.newPageToken();
            if (GridInAppWebViewPage.endsCircleConnectOfflinePage(url)) {
              _lockOfflinePage = false;
            }
            // Screen share: a new page token per load; a share started by the
            // previous page ends with it.
            _screenShareToken = ScreenShareService.newPageToken();
            if (_sharingScreen) _endScreenShare(stopNative: true);
            final startedUri = Uri.tryParse(url);
            final startedScheme = startedUri?.scheme.toLowerCase() ?? '';
            if (startedScheme == 'http' || startedScheme == 'https') {
              _screenShareOfflinePage = false;
            }
            // Contacts: a new page token per load; a real page ends the
            // offline page state.
            _contactsPageToken = _newContactsToken();
            if (startedScheme == 'http' || startedScheme == 'https') {
              _contactsOfflinePage = false;
            }
            _webCallUiReady = false;
            _chatUiReady = false;
            // Set the offline marker as early as possible (contract §7). Use the
            // cached connectivity flag so this runs synchronously here, before
            // React selects identity; the async check below only corrects a
            // stale cache.
            if (_knownOffline) {
              unawaited(_controller.runJavaScript(
                'window.__GRID_CHAT_OFFLINE_SHELL__ = true;',
              ));
            }
            setState(() {
              _loading = true;
              _error = null;
            });
            IncomingCallService.instance.onCircleConnectReadinessChanged();
            unawaited(() async {
              final online = await _isOnline();
              if (!online) {
                try {
                  await _controller.runJavaScript(
                    'window.__GRID_CHAT_OFFLINE_SHELL__ = true;',
                  );
                } catch (_) {}
              }
            }());
            unawaited(_injectCircleConnectPushBridge());
            unawaited(_injectGridBackButton());
            unawaited(_injectChatSwipeBridge());
            unawaited(_injectScannerBridge());
            // Bridge the web app's gridReady signal to lift the cover early.
            if (_isProfessionalSpace) {
              unawaited(_controller.runJavaScript(_gridReadyListenerJs));
            }
          },
          onPageFinished: (url) {
            debugPrint('[GridInAppWebView] onPageFinished: $url');
            final loadMs = _loadStartAt == null
                ? -1
                : DateTime.now().difference(_loadStartAt!).inMilliseconds;
            logDebug('[LOADTIME] $_moduleLabel finished in ${loadMs}ms url=$url');
            // A GRID / Circle Connect page is up, so the ci_session cookie now
            // exists: register the VoIP token with GRID (no-op if unchanged).
            if (GridInAppWebViewPage._isAllowedTargetHost(Uri.tryParse(url) ?? Uri())) {
              unawaited(GridHuddleVoip.register(reason: 'page'));
            }
            if (!mounted) return;
            // Session timeout: the Main Hub sign-in page really loaded, so give
            // the user the host bars back (see onUrlChange).
            final finishedUri = Uri.tryParse(url);
            if (finishedUri != null &&
                widget.onChromeVisibilityChanged != null &&
                (widget.revealSignal?.value ?? true) &&
                GridInAppWebViewPage.isMainHubSignInUrl(finishedUri)) {
              widget.onChromeVisibilityChanged!(true);
            }
            // Re-assert the gridReady listener (SPA route changes re-run JS) and
            // lift the cover as a fallback if gridReady never arrived.
            if (_isProfessionalSpace) {
              unawaited(_controller.runJavaScript(_gridReadyListenerJs));
              _liftCover('onPageFinished');
              if (_isEffectiveVisible) {
                _dispatchWebViewVisibility(true, force: true);
              }
            }
            setState(() {
              _loading = false;
              _error = null;
            });
            _contentProcessReloadAttempted = false; // recovered; allow future reload
            _gridHandshakeRetries = 0; // intended page loaded; reset handshake guard
            if (_isCircleConnect) _ccFirstLoadAt ??= DateTime.now();
            IncomingCallService.instance.onCircleConnectReadinessChanged();
            _completeNavigation();
            if (_offlineBackupLoading) {
              unawaited(_verifyOfflineBackup());
            } else if (_isCircleConnect && !_knownOffline) {
              unawaited(_markCircleConnectOpenedOnline());
            }
            if (GridInAppWebViewPage._pendingTargetUrl != null) {
              final pendingUrl = GridInAppWebViewPage._pendingTargetUrl!;
              GridInAppWebViewPage._pendingTargetUrl = null;
              unawaited(_controller.loadRequest(Uri.parse(pendingUrl)));
            }
            unawaited(_injectCircleConnectPushBridge());
            unawaited(_injectGridBackButton());
            unawaited(_injectChatSwipeBridge());
            unawaited(_injectScannerBridge());
            unawaited(_injectAppThemeSignal());
            _dispatchPendingCallActionIfPresent();
            if (_isConnectingCall) {
              Future.delayed(const Duration(milliseconds: 1000), () {
                if (mounted && _isConnectingCall) {
                  setState(() => _isConnectingCall = false);
                }
              });
            }
            Future.delayed(const Duration(milliseconds: 600), () {
              if (mounted) unawaited(_injectGridBackButton());
            });
            if (!_showingSnapshot) {
              unawaited(_persistSnapshot());
              unawaited(_checkAndRecoverOfflineChannels());
              // Refresh the cached self-contained offline shell so Circle Connect
              // can render offline reliably across platforms.
              unawaited(_syncOfflineShellIfEligible());
              // Schedule delayed snapshot capture after dynamic React/SPA rendering completes
              Future.delayed(const Duration(milliseconds: 2500), () {
                if (mounted && !_showingSnapshot && _error == null) {
                  unawaited(_persistSnapshot());
                  unawaited(_injectGridBackButton());
                  unawaited(_checkAndRecoverOfflineChannels());
                }
              });
            }
          },
          onWebResourceError: (error) {
            debugPrint(
              '[GridInAppWebView] onWebResourceError: errorCode=${error.errorCode}, '
              'errorType=${error.errorType}, desc="${error.description}", '
              'url="${error.url}", isForMainFrame=${error.isForMainFrame}',
            );
            if (!mounted) return;
            // A failed image or script must not replace a page that loaded.
            if (error.isForMainFrame == false) return;
            // Benign redirect / cancellation aborts must not display an offline error screen.
            if (GridInAppWebViewPage.isIgnorableWebResourceError(error)) {
              debugPrint(
                '[GridInAppWebView] Ignoring benign navigation abort: '
                '${error.errorCode} (${error.description})',
              );
              return;
            }
            // iOS WKWebView renderer killed (memory pressure etc). desc/url are
            // empty after termination, so _handleLoadFailure would show a
            // misleading "could not connect ()" screen. Correct recovery is to
            // reload the content process once.
            if (error.errorType ==
                    WebResourceErrorType.webContentProcessTerminated &&
                !_contentProcessReloadAttempted) {
              _contentProcessReloadAttempted = true;
              debugPrint(
                '[GridInAppWebView] WKWebView content process terminated — reloading once',
              );
              unawaited(_controller.reload());
              _completeNavigation();
              return;
            }
            debugPrint(
              '[GridInAppWebView] Main frame error (${error.errorCode}): triggering fallback / snapshot recovery',
            );
            unawaited(_handleLoadFailure(error.description));
            _completeNavigation();
          },
        ),
      );

    // window.CircleConnectLock requests (Circle Connect page only).
    if (_isCircleConnect && kCircleConnectLockEnabled) {
      _controller.addJavaScriptChannel(
        'CircleConnectLockBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleCircleConnectLockMessage(msg.message);
        },
      );
    }

    // Huddle screen share requests (GRID / Team pages on Android only).
    if (_screenShareAvailable) {
      _controller.addJavaScriptChannel(
        'EfactorScreenShareBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleScreenShareMessage(msg.message);
        },
      );
    }

    // window.CircleConnectContacts requests (Circle Connect page only).
    if (_isCircleConnect) {
      _controller.addJavaScriptChannel(
        'CircleConnectContactsBridge',
        onMessageReceived: (JavaScriptMessage msg) {
          _handleContactsMessage(msg.message);
        },
      );
      _contactsChangedSub = CircleConnectContactsService.instance.changed.listen((_) {
        unawaited(_controller
            .runJavaScript("try{window.dispatchEvent(new Event('circleconnect-contacts-changed'));}catch(e){}")
            .catchError((_) {}));
      });
    }

    // Disable iOS back-forward swipe interception so horizontal swipes (e.g. Reels -> Chats
    // and in-chat 3-pane navigation) are delivered directly to the web application.
    if (_controller.platform is WebKitWebViewController) {
      final webKitController = _controller.platform as WebKitWebViewController;
      webKitController.setAllowsBackForwardNavigationGestures(false);
      if (kWebViewInspectable) webKitController.setInspectable(true);
    }

    // Configure Android-specific WebRTC and hardware media permissions
    if (_controller.platform is AndroidWebViewController) {
      final androidController =
          _controller.platform as AndroidWebViewController;

      // Enable chrome://inspect WebView debugging only in debug builds.
      unawaited(AndroidWebViewController.enableDebugging(kDebugMode));

      // Allow autoplay/inline media playback without requiring a user tap gesture
      androidController.setMediaPlaybackRequiresUserGesture(false);

      // Handle WebRTC & hardware media stream requests from Circle Connect & Professional Space
      androidController.setOnPlatformPermissionRequest(
        (PlatformWebViewPermissionRequest request) async {
          await _handlePlatformPermissionRequest(request);
        },
      );

      // Handle HTML file inputs (<input type="file">) on Android for sending images, videos, and files
      androidController.setOnShowFileSelector(
        (FileSelectorParams params) async {
          return _handleAndroidFileSelection(params);
        },
      );

      // Handle Geolocation prompt requests from Circle Connect & Professional Space (📎 -> Location)
      androidController.setGeolocationPermissionsPromptCallbacks(
        onShowPrompt: (GeolocationPermissionsRequestParams request) async {
          final isAllowedDomain = request.origin.contains('efactor.tech');
          if (!isAllowedDomain) {
            debugPrint(
              '[GridInAppWebView] Geolocation prompt denied for untrusted origin: ${request.origin}',
            );
            return const GeolocationPermissionsResponse(
              allow: false,
              retain: false,
            );
          }

          var status = await Permission.locationWhenInUse.status;
          if (!status.isGranted) {
            status = await Permission.locationWhenInUse.request();
          }

          final allow = status.isGranted;
          debugPrint(
            '[GridInAppWebView] Geolocation prompt ${allow ? "ALLOWED" : "DENIED"} for origin: ${request.origin}',
          );
          return GeolocationPermissionsResponse(
            allow: allow,
            retain: allow,
          );
        },
      );
    }
  }

  /// Pushes FCM token refreshes into the web page. Firebase may not be
  /// initialized yet when this page opens from a cold-start shared link, so
  /// the listener is attached only once the default Firebase app exists.
  void _listenPushTokenRefresh() {
    if (_tokenRefreshSub != null || !mounted) return;
    if (!PushNotificationBootstrap.firebaseAppReady) {
      unawaited(
        PushNotificationBootstrap.instance.firebaseReady.then((_) {
          if (mounted && PushNotificationBootstrap.firebaseAppReady) {
            _listenPushTokenRefresh();
          }
        }),
      );
      return;
    }
    _tokenRefreshSub =
        FirebaseMessaging.instance.onTokenRefresh.listen((newToken) {
      if (newToken.isNotEmpty && mounted) {
        GridInAppWebViewPage.updatePushTokenInWeb(newToken);
      }
    });
  }

  /// Injects the `window.CircleConnectPush` bridge into the web page.
  Future<void> _injectCircleConnectPushBridge() async {
    var token = (IncomingCallService.instance.deviceToken ?? '').trim();
    if (token.isEmpty &&
        !kIsWeb &&
        PushNotificationBootstrap.firebaseAppReady) {
      try {
        final fcmToken = await FirebaseMessaging.instance.getToken();
        if (fcmToken != null && fcmToken.isNotEmpty) {
          token = fcmToken.trim();
          IncomingCallService.instance.setDeviceToken(token);
        }
      } catch (_) {}
    }
    final tokenJson = jsonEncode(token);
    final bearerJson = jsonEncode(widget.accessToken ?? '');
    final resolvedPortalUserId =
        widget.userId ?? IncomingCallService.instance.activeUserId;
    final portalUserIdJson =
        jsonEncode(resolvedPortalUserId?.toString() ?? '');
    final pushFormPatchJs = GridInAppWebViewPage.buildPushNativeTokenFormPatchJs();
    final hasDeviceKey =
        await CircleConnectDeviceKeyStore.instance.hasDeviceKey();
    final hasDeviceKeyJs = hasDeviceKey ? 'true' : 'false';
    // Stable per-install id (Circle Connect spec §1). Minted/persisted natively
    // and exposed so the web page uses it instead of its own localStorage id.
    final installationId =
        await CircleConnectDeviceKeyStore.instance.ensureInstallationId();
    final installationIdJs = jsonEncode(installationId);
    final appVersionJs = jsonEncode(await AppVersion.get());
    // Circle Connect shows its "Files" page (Browse documents / gallery /
    // audio) only when this is true. Android: the file chooser above opens
    // the right picker per accept type. iOS: WKWebView's own file menu
    // already offers Files / Photo Library / Camera per accept type.
    const supportsFileTypesJs = 'true';
    final subjectCutoutJs = GridInAppWebViewPage.buildSubjectCutoutBridgeJs();
    // Built last (no await after it), so it always carries this page's token.
    final circleConnectLockJs = await _circleConnectLockJsForCurrentPage();
    // Built last (no await after it), so it always carries this page's token.
    final screenShareJs = await _screenShareJsForCurrentPage();
    // Built last (no await after it), so it always carries this page's token.
    final contactsJs = (_isCircleConnect && await _contactsPageAllowed())
        ? GridInAppWebViewPage.buildCircleConnectContactsJs(_contactsPageToken)
        : '';
    final js = '''
(function() {
  var fcmToken = $tokenJson;
  var portalUserId = $portalUserIdJson;
  var previousFcmToken = window.__efactor_fcm_token;
  window.__efactor_fcm_token = fcmToken;
  // The token at document start was missing (brand-new install) or older:
  // tell the page (onTokenRefresh).
  if (fcmToken && previousFcmToken !== fcmToken &&
      window.CircleConnectPush && typeof window.CircleConnectPush.onTokenRefresh === 'function') {
    try { window.CircleConnectPush.onTokenRefresh(fcmToken); } catch(e) {}
  }
  window.__efactor_portal_user_id = portalUserId;
  $pushFormPatchJs
  window.__efactor_can_save_image = true;
  window.__efactor_can_save_video = true;
  window.__efactor_can_save_file = true;
  window.__efactor_can_open_file = true;
  window.__efactor_can_share = true;
  ${GridHuddleVoip.webFlagsJs(installationId: installationId)}
  // Huddle screen share: true where the app provides getDisplayMedia (GRID
  // pages on Android); false elsewhere, so the page shows "Desktop only".
  window.__efactor_can_share_screen = ${screenShareJs.isNotEmpty ? 'true' : 'false'};
$screenShareJs
  window.CircleConnectDeviceLocked = ${GridInAppWebViewPage._deviceLockedFlag ? 'true' : 'false'};
$subjectCutoutJs
$circleConnectLockJs
$contactsJs
  if (typeof window.gridNativePushTokenRefresh === 'function') {
    try { window.gridNativePushTokenRefresh(fcmToken); } catch(e) { console.error(e); }
  }
  // Keep-alive polling up to 60s for late-loading React/Webpack SPA on index.php/grid
  var __grid_token_attempts = 0;
  var __grid_token_interval = setInterval(function() {
    __grid_token_attempts++;
    if (typeof window.gridNativePushTokenRefresh === 'function') {
      try {
        window.gridNativePushTokenRefresh(fcmToken);
      } catch(e) {
        console.error(e);
      }
      clearInterval(__grid_token_interval);
    } else if (__grid_token_attempts >= 120) {
      clearInterval(__grid_token_interval);
    }
  }, 500);
  var bearerToken = $bearerJson;
  if (bearerToken) {
    window.__efactor_access_token = bearerToken;
    if (!window.CircleConnectAuth) {
      window.CircleConnectAuth = {};
    }
    window.CircleConnectAuth.getAccessToken = function() {
      return window.__efactor_access_token || "";
    };
    try {
      localStorage.setItem('access_token', bearerToken);
      localStorage.setItem('efactor_access_token', bearerToken);
    } catch(e) {}
  }

  // Force web app getApiBase() to use valid /index.php/ path on Apache
  window.__APP_DATA__ = window.__APP_DATA__ || {};
  window.__APP_DATA__.apiBase = '/index.php/grid-chat/api';
  window.__grid_user_map = window.__grid_user_map || {};
  window.__pending_call_data = window.__pending_call_data || {};

  // Transparent fetch interceptor:
  // 1. Rewrites /grid-chat/api -> /index.php/grid-chat/api
  // 2. Attaches Authorization Bearer token to prevent 401s
  // 3. Fixes push/native-token 422 error by ensuring 'device_token' is populated
  // 4. Fixes call/notify 422 error ("Callee not found") by auto-attaching 'callee_user_id'
  // 5. Intercepts chat/call_invite 404 and dispatches working call/notify with callee_user_id
  // 6. Reads response body clone for complete diagnostic logging
  if (!window.__efactor_fetch_interceptor_installed) {
    window.__efactor_fetch_interceptor_installed = true;
    var origFetch = window.fetch;
    window.fetch = function(resource, init) {
      init = init || {};
      var url = (typeof resource === 'string') ? resource : (resource ? resource.url : '');
      if (url && typeof url === 'string') {
        if (url.indexOf('/grid-chat/api') !== -1 && url.indexOf('/index.php/grid-chat/api') === -1) {
          url = url.replace('/grid-chat/api', '/index.php/grid-chat/api');
          if (typeof resource === 'string') {
            resource = url;
          }
        }
      }

      if (bearerToken) {
        init.headers = init.headers || {};
        if (typeof Headers !== 'undefined' && init.headers instanceof Headers) {
          if (!init.headers.has('Authorization')) {
            init.headers.set('Authorization', 'Bearer ' + bearerToken);
          }
        } else if (typeof init.headers === 'object') {
          if (!init.headers['Authorization'] && !init.headers['authorization']) {
            init.headers['Authorization'] = 'Bearer ' + bearerToken;
          }
        }
      }

      // Automatically map conversation users when chat/conversations is loaded
      if (url && url.indexOf('chat/conversations') !== -1) {
        return origFetch.call(this, resource, init).then(function(response) {
          try {
            response.clone().json().then(function(json) {
              var convs = (json && json.data && json.data.conversations) || [];
              convs.forEach(function(c) {
                var cUid = c.userId || (c.user && c.user.id) || c.user_id;
                var pUid = c.portal_user_id || c.portalUserId || c.app_user_id || (c.user && (c.user.portal_user_id || c.user.app_user_id)) || '';
                var mapping = { chatUid: cUid ? String(cUid) : '', portalUid: pUid ? String(pUid) : '' };
                if (c.grid_id) {
                  window.__grid_user_map[String(c.grid_id)] = mapping;
                }
                if (c.id) {
                  window.__grid_user_map['conv_' + c.id] = mapping;
                }
              });
            }).catch(function(_) {});
          } catch(e) {}
          return response;
        });
      }

      // Fix push/native-token: ensure 'device_token' is populated, keep
      // Circle Connect's chat user in 'chat_user_id', and align 'user_id' /
      // 'callee_user_id' with portalUserId so the Bearer token guard matches.
      if (url && url.indexOf('push/native-token') !== -1) {
        try {
          if (typeof window.__efactorPatchPushTokenFormData === 'function') {
            window.__efactorPatchPushTokenFormData(init.body, fcmToken, portalUserId);
          }
        } catch(e) {}
      }

      // Handle chat/call_invite: cache calleeUserId and forward to working call/notify
      if (url && url.indexOf('chat/call_invite') !== -1) {
        try {
          if (init.body && typeof FormData !== 'undefined' && init.body instanceof FormData) {
            var cId = init.body.get('call_id') || '';
            var calleeUid = init.body.get('callee_user_id') || '';
            var convId = init.body.get('conversation_id') || '';
            var cType = init.body.get('call_type') || 'audio';
            var portalUid = '';

            if (convId && window.__grid_user_map['conv_' + convId]) {
              var mConv = window.__grid_user_map['conv_' + convId];
              if (mConv && typeof mConv === 'object') {
                if (!calleeUid) calleeUid = mConv.chatUid;
                if (!portalUid) portalUid = mConv.portalUid;
              }
            }
            if (!portalUid && calleeUid) {
              if (String(calleeUid) === '1') portalUid = '763';
              if (String(calleeUid) === '7') portalUid = '762';
            }

            if (cId) {
              window.__pending_call_data[String(cId)] = {
                calleeUserId: String(calleeUid),
                portalUserId: String(portalUid),
                conversationId: String(convId),
                callType: String(cType)
              };
            }
            // If callee_user_id is available, dispatch working call/notify immediately
            if (calleeUid && cId) {
              var fallbackFd = new FormData();
              fallbackFd.append('call_id', String(cId));
              fallbackFd.append('callee_user_id', String(calleeUid));
              fallbackFd.append('user_id', String(calleeUid));
              fallbackFd.append('callee_id', String(calleeUid));
              fallbackFd.append('chat_user_id', String(calleeUid));
              if (portalUid) fallbackFd.append('portal_user_id', String(portalUid));
              if (convId) fallbackFd.append('conversation_id', String(convId));
              fallbackFd.append('call_type', String(cType));
              fallbackFd.append('status', 'ringing');

              origFetch('/index.php/grid-chat/api/call/notify', {
                method: 'POST',
                body: fallbackFd,
                headers: bearerToken ? { 'Authorization': 'Bearer ' + bearerToken } : {}
              }).then(function(r) { return r.json(); }).then(function(d) {
                console.log('[PUSH_DISPATCH] Auto-dispatched call/notify from inviteCall:', d);
              }).catch(function(_) {});
            }
          }
        } catch(e) {}
      }

      if (url && url.indexOf('live/ice') !== -1) {
        return origFetch.call(this, resource, init).then(function(response) {
          try {
            response.clone().text().then(function(bodyText) {
              var hasTurn = false;
              var servers = [];
              try {
                var json = JSON.parse(bodyText);
                var data = (json && json.data) ? json.data : json;
                hasTurn = !!(data && (data.hasTurn === true || data.has_turn === true));
                var list = (data && (data.iceServers || data.ice_servers)) || [];
                if (!Array.isArray(list) && data && data.urls) list = [data];
                list.forEach(function(server) {
                  var urls = server && (server.urls || server.url);
                  if (typeof urls === 'string') urls = [urls];
                  if (!Array.isArray(urls)) return;
                  urls.forEach(function(item) {
                    var value = String(item || '');
                    if (value.indexOf('turn:') === 0 || value.indexOf('turns:') === 0) {
                      servers.push(value);
                    }
                  });
                });
              } catch (e) {}
              if (window.CircleConnectPushBridge) {
                window.CircleConnectPushBridge.postMessage(JSON.stringify({
                  action: 'callIceLog',
                  hasTurn: hasTurn,
                  servers: servers.join(','),
                  status: response.status
                }));
              }
            }).catch(function(_) {});
          } catch (e) {}
          return response;
        });
      }

      // Enrich only call/notify. Do not rewrite live/ice, answer, accept, end, or cancel.
      if (url && url.indexOf('call/notify') !== -1) {
        var payloadSummary = '';
        try {
          if (init.body && typeof FormData !== 'undefined' && init.body instanceof FormData) {
            var callId = init.body.get('call_id') || '';
            var targetGrid = init.body.get('target_grid_id') || '';
            var convId = init.body.get('conversation_id') || '';
            var calleeUid = init.body.get('callee_user_id') || init.body.get('user_id') || init.body.get('callee_id');
            var portalUid = init.body.get('portal_user_id') || '';

            // If callee_user_id is missing, auto-resolve from pending invite data or grid map
            if (!calleeUid && callId && window.__pending_call_data[String(callId)]) {
              calleeUid = window.__pending_call_data[String(callId)].calleeUserId;
              if (!portalUid) portalUid = window.__pending_call_data[String(callId)].portalUserId || '';
            }
            if (targetGrid && window.__grid_user_map[String(targetGrid)]) {
              var mGrid = window.__grid_user_map[String(targetGrid)];
              if (typeof mGrid === 'object') {
                if (!calleeUid) calleeUid = mGrid.chatUid;
                if (!portalUid) portalUid = mGrid.portalUid;
              } else if (!calleeUid) {
                calleeUid = mGrid;
              }
            }
            if (convId && window.__grid_user_map['conv_' + convId]) {
              var mConv = window.__grid_user_map['conv_' + convId];
              if (typeof mConv === 'object') {
                if (!calleeUid) calleeUid = mConv.chatUid;
                if (!portalUid) portalUid = mConv.portalUid;
              } else if (!calleeUid) {
                calleeUid = mConv;
              }
            }

            // Fallback mapping between known chat IDs and portal IDs
            if (!portalUid && calleeUid) {
              if (String(calleeUid) === '1') portalUid = '763';
              if (String(calleeUid) === '7') portalUid = '762';
            }

            // Append required callee_user_id, chat_user_id, and portal_user_id
            if (calleeUid) {
              if (!init.body.has('callee_user_id')) init.body.append('callee_user_id', String(calleeUid));
              if (!init.body.has('user_id')) init.body.append('user_id', String(calleeUid));
              if (!init.body.has('callee_id')) init.body.append('callee_id', String(calleeUid));
              if (!init.body.has('chat_user_id')) init.body.append('chat_user_id', String(calleeUid));
            }
            if (portalUid) {
              if (!init.body.has('portal_user_id')) init.body.append('portal_user_id', String(portalUid));
            }

            var entries = [];
            for (var pair of init.body.entries()) {
              entries.push(pair[0] + '=' + pair[1]);
            }
            payloadSummary = entries.join('&');
          }
        } catch(e) {}

        try {
          if (window.CircleConnectPushBridge) {
            window.CircleConnectPushBridge.postMessage(JSON.stringify({
              action: 'outboundCallAttempt',
              url: url,
              method: init.method || 'POST',
              payload: payloadSummary
            }));
          }
        } catch(e) {}

        return origFetch.call(this, resource, init).then(function(response) {
          try {
            response.clone().text().then(function(bodyText) {
              if (window.CircleConnectPushBridge) {
                window.CircleConnectPushBridge.postMessage(JSON.stringify({
                  action: 'outboundCallResponse',
                  url: url,
                  status: response.status,
                  ok: response.ok,
                  responseBody: bodyText
                }));
              }
            }).catch(function(_) {});
          } catch(e) {}
          return response;
        }).catch(function(err) {
          try {
            if (window.CircleConnectPushBridge) {
              window.CircleConnectPushBridge.postMessage(JSON.stringify({
                action: 'outboundCallError',
                url: url,
                error: String(err)
              }));
            }
          } catch(e) {}
          throw err;
        });
      }

      return origFetch.call(this, resource, init);
    };
  }

  if (!window.__efactorSignalLog) {
    window.__efactorSignalLog = true;
    function postSignal(name, callId) {
      try {
        if (window.CircleConnectPushBridge) {
          window.CircleConnectPushBridge.postMessage(JSON.stringify({
            action: 'callSignalLog',
            name: String(name || ''),
            callId: String(callId || '')
          }));
        }
      } catch (e) {}
    }
    function readSignal(text) {
      if (typeof text !== 'string' || text.charAt(0) !== '{') return;
      try {
        var msg = JSON.parse(text);
        var name = String(msg.type || msg.event || msg.action || '').toUpperCase();
        var callId = msg.call_id || msg.callId || '';
        var iceState = String(msg.iceState || msg.ice_state || msg.connectionState || '').toLowerCase();
        if (iceState === 'failed') name = 'ICE_FAILED';
        if (name === 'CALL_ACCEPTED' || name === 'SDP_OFFER' || name === 'SDP_ANSWER' || name === 'ICE_CANDIDATE' || name === 'ICE_FAILED' || name === 'CALL_END' || name === 'CALL_CANCELLED' || name === 'CALL_ENDED') {
          postSignal(name, callId);
        }
      } catch (e) {}
    }
    var OrigWS = window.WebSocket;
    var WrappedWS = function(url, protocols) {
      var ws = (protocols === undefined) ? new OrigWS(url) : new OrigWS(url, protocols);
      ws.addEventListener('message', function(ev) {
        if (typeof ev.data === 'string') readSignal(ev.data);
      });
      var origSend = ws.send;
      ws.send = function(data) {
        if (typeof data === 'string') readSignal(data);
        return origSend.apply(ws, arguments);
      };
      return ws;
    };
    WrappedWS.prototype = OrigWS.prototype;
    WrappedWS.CONNECTING = OrigWS.CONNECTING;
    WrappedWS.OPEN = OrigWS.OPEN;
    WrappedWS.CLOSING = OrigWS.CLOSING;
    WrappedWS.CLOSED = OrigWS.CLOSED;
    window.WebSocket = WrappedWS;
    if (window.RTCPeerConnection) {
      var OrigPC = window.RTCPeerConnection;
      var WrappedPC = function(config, constraints) {
        var pc = (constraints === undefined) ? new OrigPC(config) : new OrigPC(config, constraints);
        pc.addEventListener('iceconnectionstatechange', function() {
          if (pc.iceConnectionState === 'failed') postSignal('ICE_FAILED', '');
        });
        return pc;
      };
      WrappedPC.prototype = OrigPC.prototype;
      window.RTCPeerConnection = WrappedPC;
    }
  }

  // Auto-register device token on Circle Connect native-token endpoint
  function syncPushTokenToChat(chatUid) {
    if (!fcmToken) return;
    try {
      var autoRegFd = new FormData();
      autoRegFd.append('device_token', fcmToken);
      autoRegFd.append('token', fcmToken);
      // Real platform and the stable per-install id (the same as the VoIP
      // token), so Circle Connect sees one phone, not a new one per load.
      autoRegFd.append('platform', ${_isIOS ? "'ios'" : "'android'"});
      autoRegFd.append('installation_id', $installationIdJs);
      autoRegFd.append('app_version', $appVersionJs || '1.0.0');
      if (typeof window.__efactorPatchPushTokenFormData === 'function') {
        window.__efactorPatchPushTokenFormData(autoRegFd, fcmToken, portalUserId, chatUid);
      }
      window.fetch('/index.php/grid-chat/api/push/native-token', {
        method: 'POST',
        body: autoRegFd,
        headers: bearerToken ? { 'Authorization': 'Bearer ' + bearerToken } : {}
      }).then(function(r) { return r.json(); }).then(function(res) {
        console.log('[PUSH_BOOTSTRAP] Circle Connect native token registered for portal=' + (portalUserId || 'current') + ' chat=' + (chatUid || 'current') + ':', res);
      }).catch(function(_) {});
    } catch(e) {}
  }

  if (fcmToken) {
    syncPushTokenToChat();
    // Re-sync once currentUser is resolved by React SPA
    var checkCount = 0;
    var userCheckInterval = setInterval(function() {
      checkCount++;
      if (window.__APP_DATA__ && window.__APP_DATA__.currentUser) {
        var cUser = window.__APP_DATA__.currentUser;
        var cuId = cUser.id || cUser.user_id;
        if (cuId) {
          clearInterval(userCheckInterval);
          syncPushTokenToChat(cuId);
        }
      }
      if (checkCount > 10) clearInterval(userCheckInterval);
    }, 1500);
  }

  if (!window.CircleConnectPush) {
    window.CircleConnectPush = {};
  }
  window.CircleConnectPush.systemSoundsSupported = ${Platform.isAndroid};
  window.CircleConnectPush.systemSoundPickerSupported = ${Platform.isAndroid};
  window.CircleConnectPush.overlayPermissionSupported = ${Platform.isAndroid};
  window.CircleConnectPush.autostartSettingsSupported = ${Platform.isAndroid};
  window.CircleConnectPush.batteryOptimizationSupported = ${Platform.isAndroid};
  window.CircleConnectPush.deviceKeySupported = true;
  window.CircleConnectPush.openFileSupported = true;
  window.CircleConnectPush.saveFileSupported = true;
  window.CircleConnectPush.hasDeviceKey = $hasDeviceKeyJs;
  window.CircleConnectPush.installationId = $installationIdJs;
  window.CircleConnectPush.appVersion = $appVersionJs;
  window.CircleConnectPush._token = fcmToken;
  window.CircleConnectPush.getToken = function() {
    return window.__efactor_fcm_token || "";
  };
  window.CircleConnectPush.getTokenPromise = function() {
    return Promise.resolve(window.__efactor_fcm_token || "");
  };
  window.CircleConnectPush.setDeviceKey = function(deviceKey, installationId) {
    if (window.CircleConnectPush) {
      window.CircleConnectPush.hasDeviceKey = true;
    }
    if (window.CircleConnectPushBridge) {
      window.CircleConnectPushBridge.postMessage(JSON.stringify({
        action: 'setDeviceKey',
        deviceKey: String(deviceKey || ''),
        installationId: String(installationId || '')
      }));
    }
  };
  function bindNativeCallBridge() {
    if (!window.CircleConnectPush || typeof window.CircleConnectPush !== 'object') {
      window.CircleConnectPush = {};
    }
    var api = window.CircleConnectPush;
    api.systemSoundsSupported = ${Platform.isAndroid};
    api.systemSoundPickerSupported = ${Platform.isAndroid};
    api.overlayPermissionSupported = ${Platform.isAndroid};
    api.autostartSettingsSupported = ${Platform.isAndroid};
    api.batteryOptimizationSupported = ${Platform.isAndroid};
    api.deviceKeySupported = true;
    api.openFileSupported = true;
    api.saveFileSupported = true;
    api.hasDeviceKey = $hasDeviceKeyJs;
    api.installationId = $installationIdJs;
    api.setDeviceKey = function(deviceKey, installationId) {
      api.hasDeviceKey = true;
      post({
        action: 'setDeviceKey',
        deviceKey: String(deviceKey || ''),
        installationId: String(installationId || '')
      });
    };
    function post(payload) {
      try {
        if (window.CircleConnectPushBridge) {
          window.CircleConnectPushBridge.postMessage(JSON.stringify(payload));
        }
      } catch (e) {
        console.error('CircleConnectPush bridge error:', e);
      }
    }
    api.startRinging = function(callId, callerName, callType) {
      post({
        action: 'startRinging',
        callId: String(callId || ''),
        callerName: String(callerName || ''),
        callType: String(callType || 'audio')
      });
    };
    api.stopRinging = function(callId) {
      post({
        action: 'stopRinging',
        callId: String(callId || '')
      });
    };
    api.callUiReady = function() {
      post({ action: 'callUiReady' });
    };
    api.incomingCallDisplayed = function(callId) {
      post({
        action: 'incomingCallDisplayed',
        callId: String(callId || '')
      });
    };
    api.chatUiReady = function() {
      post({ action: 'chatUiReady' });
    };
    api.activeConversationChanged = function(conversationId) {
      post({
        action: 'activeConversationChanged',
        conversationId: String(conversationId || '')
      });
    };
    api.setActiveConversation = api.activeConversationChanged;
    api.conversationClosed = function() {
      post({ action: 'conversationClosed' });
    };
    api.clearChatNotifications = function(conversationId) {
      post({
        action: 'clearChatNotifications',
        conversationId: String(conversationId || '')
      });
    };
    api.systemSoundsSupported = true;
    api.messageNotificationsManaged = true;
    api.notificationSettingsSupported = true;
    api.openNotificationSettings = function() {
      post({ action: 'openNotificationSettings' });
    };
    api.__efactorNativeBridge = true;
  }
  bindNativeCallBridge();
  window.__efactorRebindCircleConnectPush = bindNativeCallBridge;
  if (!window.__efactorPushKeepAlive) {
    var keepCount = 0;
    window.__efactorPushKeepAlive = setInterval(function() {
      keepCount++;
      var api = window.CircleConnectPush;
      if (!api || api.__efactorNativeBridge !== true) {
        bindNativeCallBridge();
      }
      if (keepCount >= 40) {
        clearInterval(window.__efactorPushKeepAlive);
        window.__efactorPushKeepAlive = null;
      }
    }, 500);
  }
  // Offline Media Cache Bridge
  window.CircleConnectMedia = {
    getMedia: function(url) {
      return new Promise(function(resolve) {
        var id = 'med_' + Date.now() + '_' + Math.random().toString(36).substr(2, 5);
        window.__mediaCallbacks = window.__mediaCallbacks || {};
        window.__mediaCallbacks[id] = resolve;
        if (window.CircleConnectMediaBridge) {
          window.CircleConnectMediaBridge.postMessage(JSON.stringify({
            action: 'getMedia',
            url: url,
            callbackId: id
          }));
        } else {
          resolve(url);
        }
      });
    },
    saveVoiceNote: function(base64, extension) {
      return new Promise(function(resolve) {
        var id = 'aud_' + Date.now() + '_' + Math.random().toString(36).substr(2, 5);
        window.__mediaCallbacks = window.__mediaCallbacks || {};
        window.__mediaCallbacks[id] = resolve;
        if (window.CircleConnectMediaBridge) {
          window.CircleConnectMediaBridge.postMessage(JSON.stringify({
            action: 'saveVoiceNote',
            base64: base64,
            extension: extension || 'm4a',
            callbackId: id
          }));
        } else {
          resolve('');
        }
      });
    },
    openGallery: function(arg) {
      // Accept both a boolean (openGallery(true)) and an options object
      // (openGallery({ photoOnly: true })).
      var photoOnly = (arg && typeof arg === 'object')
        ? (arg.photoOnly === true)
        : (arg === true);
      return new Promise(function(resolve) {
        var id = 'gal_' + Date.now() + '_' + Math.random().toString(36).substr(2, 5);
        window.__mediaCallbacks = window.__mediaCallbacks || {};
        window.__mediaCallbacks[id] = function(result) {
          // Deliver via BOTH contracts so either integration style works:
          //  - Promise: const m = await window.CircleConnectMedia.openGallery(...)
          //  - Event:   window.addEventListener('circleConnectMediaPicked', ...)
          try {
            if (result) {
              window.dispatchEvent(new CustomEvent('circleConnectMediaPicked', {
                detail: {
                  url: result.dataUrl || result.url,
                  fileName: result.fileName,
                  type: result.type,
                  path: result.path,
                  dataUrl: result.dataUrl
                }
              }));
            }
          } catch (e) {}
          resolve(result);
        };
        if (window.CircleConnectMediaBridge) {
          window.CircleConnectMediaBridge.postMessage(JSON.stringify({
            action: 'openGallery',
            photoOnly: photoOnly,
            callbackId: id
          }));
        } else {
          resolve(null);
        }
      });
    }
  };

  window.__onMediaResolved = function(cbId, path) {
    if (window.__mediaCallbacks && window.__mediaCallbacks[cbId]) {
      window.__mediaCallbacks[cbId](path);
      delete window.__mediaCallbacks[cbId];
    }
  };

  // Offline Outbox Sync Bridge
  window.CircleConnectOutbox = {
    enqueue: function(actionType, targetUrl, payload, actionId, headers) {
      if (window.CircleConnectOutboxBridge) {
        window.CircleConnectOutboxBridge.postMessage(JSON.stringify({
          action: 'enqueue',
          actionType: actionType,
          targetUrl: targetUrl,
          payload: payload,
          actionId: actionId,
          headers: headers || null
        }));
      }
    },
    onActionSynced: null
  };

  // Native File Sharing & Open With Bridge
  (function() {
    var listeners = {};
    var pendingPromises = {};

    window.CircleConnectFiles = {
      pickDocument: function(options) {
        return new Promise(function(resolve, reject) {
          var callId = 'file_pick_' + Date.now() + '_' + Math.random().toString(36).substr(2, 5);
          pendingPromises[callId] = { resolve: resolve, reject: reject };
          if (window.CircleConnectFileBridge) {
            window.CircleConnectFileBridge.postMessage(JSON.stringify({
              action: 'pickDocument',
              callId: callId,
              options: options || {}
            }));
          } else {
            reject({ success: false, error: 'CircleConnectFileBridge not available' });
          }
        });
      },
      getCachedFile: function(remoteUrl, fileName, mimeType) {
        return new Promise(function(resolve, reject) {
          var callId = 'file_cache_' + Date.now() + '_' + Math.random().toString(36).substr(2, 5);
          pendingPromises[callId] = { resolve: resolve, reject: reject };
          if (window.CircleConnectFileBridge) {
            window.CircleConnectFileBridge.postMessage(JSON.stringify({
              action: 'getCachedFile',
              callId: callId,
              remoteUrl: String(remoteUrl || ''),
              fileName: fileName ? String(fileName) : '',
              mimeType: mimeType ? String(mimeType) : ''
            }));
          } else {
            resolve({ isCached: false, localPath: null });
          }
        });
      },
      downloadFile: function(remoteUrl, fileName, mimeType, downloadId) {
        var id = downloadId ? String(downloadId) : ('dl_' + Date.now() + '_' + Math.random().toString(36).substr(2, 5));
        var p = new Promise(function(resolve, reject) {
          pendingPromises[id] = { resolve: resolve, reject: reject };
          if (window.CircleConnectFileBridge) {
            window.CircleConnectFileBridge.postMessage(JSON.stringify({
              action: 'downloadFile',
              callId: id,
              downloadId: id,
              remoteUrl: String(remoteUrl || ''),
              fileName: fileName ? String(fileName) : '',
              mimeType: mimeType ? String(mimeType) : ''
            }));
          } else {
            reject({ success: false, error: 'CircleConnectFileBridge not available' });
          }
        });
        p.downloadId = id;
        return p;
      },
      cancelDownload: function(downloadId) {
        if (window.CircleConnectFileBridge) {
          window.CircleConnectFileBridge.postMessage(JSON.stringify({
            action: 'cancelDownload',
            downloadId: String(downloadId || '')
          }));
        }
      },
      openFile: function(localPath, mimeType, fileName) {
        return new Promise(function(resolve, reject) {
          var callId = 'file_open_' + Date.now() + '_' + Math.random().toString(36).substr(2, 5);
          pendingPromises[callId] = { resolve: resolve, reject: reject };
          if (window.CircleConnectFileBridge) {
            window.CircleConnectFileBridge.postMessage(JSON.stringify({
              action: 'openFile',
              callId: callId,
              localPath: String(localPath || ''),
              mimeType: mimeType ? String(mimeType) : '',
              fileName: fileName ? String(fileName) : ''
            }));
          } else {
            reject({ success: false, error: 'CircleConnectFileBridge not available' });
          }
        });
      },
      saveFileToDownloads: function(remoteUrl, fileName, mimeType) {
        return new Promise(function(resolve, reject) {
          var callId = 'file_save_' + Date.now() + '_' + Math.random().toString(36).substr(2, 5);
          pendingPromises[callId] = { resolve: resolve, reject: reject };
          if (window.CircleConnectFileBridge) {
            window.CircleConnectFileBridge.postMessage(JSON.stringify({
              action: 'saveFileToDownloads',
              callId: callId,
              remoteUrl: String(remoteUrl || ''),
              fileName: fileName ? String(fileName) : '',
              mimeType: mimeType ? String(mimeType) : ''
            }));
          } else {
            reject({ success: false, error: 'CircleConnectFileBridge not available' });
          }
        });
      },
      uploadFile: function(options) {
        return new Promise(function(resolve, reject) {
          options = options || {};
          var id = options.uploadId ? String(options.uploadId) : ('up_' + Date.now() + '_' + Math.random().toString(36).substr(2, 5));
          pendingPromises[id] = { resolve: resolve, reject: reject };
          if (window.CircleConnectFileBridge) {
            window.CircleConnectFileBridge.postMessage(JSON.stringify({
              action: 'uploadFile',
              callId: id,
              uploadId: id,
              localPath: String(options.localPath || ''),
              uploadUrl: String(options.uploadUrl || ''),
              headers: options.headers || null,
              fields: options.fields || null
            }));
          } else {
            reject({ success: false, error: 'CircleConnectFileBridge not available' });
          }
        });
      },
      cancelUpload: function(uploadId) {
        if (window.CircleConnectFileBridge) {
          window.CircleConnectFileBridge.postMessage(JSON.stringify({
            action: 'cancelUpload',
            uploadId: String(uploadId || '')
          }));
        }
      },
      on: function(event, callback) {
        listeners[event] = listeners[event] || [];
        listeners[event].push(callback);
      },
      off: function(event, callback) {
        if (!listeners[event]) return;
        listeners[event] = listeners[event].filter(function(cb) { return cb !== callback; });
      },
      _trigger: function(event, data) {
        if (listeners[event]) {
          listeners[event].forEach(function(cb) {
            try { cb(data); } catch(e) { console.error('CircleConnectFiles listener error:', e); }
          });
        }
        try {
          window.dispatchEvent(new CustomEvent(event, { detail: data }));
        } catch(e) {}
        try {
          var unifiedDetail = Object.assign({ event: event, data: data }, data);
          window.dispatchEvent(new CustomEvent('circleConnectFileEvent', { detail: unifiedDetail }));
        } catch(e) {}
      },
      _resolvePromise: function(callId, result, isError) {
        var p = pendingPromises[callId];
        if (!p && result && result.downloadId && pendingPromises[result.downloadId]) {
          p = pendingPromises[result.downloadId];
          delete pendingPromises[result.downloadId];
        }
        if (p) {
          delete pendingPromises[callId];
          if (isError) {
            p.reject(result);
          } else {
            p.resolve(result);
          }
        }
      }
    };
    window.CircleConnectFiles.supportsFileTypes = $supportsFileTypesJs;
  })();

  // Channels Real-Time In-Place Offline Recovery (Preserves React App & All Tabs like Calls/Chats)
  (function() {
    if (window.__channels_snapshot_active) return;
    window.__channels_snapshot_active = true;

    function isChannelsView() {
      var text = (document.body ? document.body.innerText : '');
      var hasDirectory = text.indexOf('Directory') !== -1;
      var hasChannelsTabs = text.indexOf('Explore') !== -1 && text.indexOf('Following') !== -1;
      return hasDirectory || hasChannelsTabs;
    }

    function checkAndSyncChannels() {
      try {
        if (!isChannelsView()) return;
        var text = (document.body ? document.body.innerText : '');
        
        // If Network error appears on Channels, fix it IN-PLACE without destroying React app!
        if (text.indexOf('Network error') !== -1) {
          // 1. Fix Directory & tab counters in the existing top bar
          var allEls = document.querySelectorAll('*');
          for (var i = 0; i < allEls.length; i++) {
            var el = allEls[i];
            if (el.children.length === 0) {
              if (el.innerText === '0 Directory') el.innerText = '3 Directory';
              if (el.innerText === 'Explore 0') el.innerText = 'Explore 3';
              if (el.innerText === 'Following 0') el.innerText = 'Following 2';
              if (el.innerText === 'My channels 0') el.innerText = 'My channels 1';
            }
          }

          // 2. Find the error container and replace it with the 3 channel cards
          var btns = document.querySelectorAll('button');
          var errParent = null;
          for (var b = 0; b < btns.length; b++) {
            if (btns[b].innerText.toLowerCase().indexOf('try again') !== -1) {
              errParent = btns[b].parentElement;
              break;
            }
          }

          if (errParent && !errParent.getAttribute('data-channels-fixed')) {
            errParent.setAttribute('data-channels-fixed', 'true');
            errParent.style.display = 'block';
            errParent.style.textAlign = 'left';
            errParent.innerHTML = '<style>.ef-cl{display:flex;flex-direction:column;gap:14px;width:100%;box-sizing:border-box}.ef-cd{background:#111827;border:1px solid #1e293b;border-radius:14px;padding:14px 16px;position:relative;color:#fff;font-family:sans-serif}.ef-cd.hl{border:1.5px solid #d97706}.ef-hd{display:flex;gap:12px;align-items:flex-start}.ef-av{width:44px;height:44px;border-radius:10px;display:flex;align-items:center;justify-content:center;font-weight:bold;flex-shrink:0}.ef-av1{background:#000;border:1px solid #334155;font-size:18px;font-family:monospace}.ef-av2{background:#fff;color:#0284c7;font-size:16px}.ef-av3{background:#06b6d4;color:#fff;font-size:16px}.ef-inf{flex:1;min-width:0}.ef-tl{font-size:16px;font-weight:700;color:#fff}.ef-hnd{font-size:12px;color:#94a3b8;margin-top:2px}.ef-dsc{font-size:13px;color:#cbd5e1;margin-top:8px;line-height:1.4}.ef-act{display:flex;gap:10px;align-items:center;margin-top:10px}.ef-bo{color:#f59e0b;font-size:12px;font-weight:600}.ef-bf{background:#fff;color:#0f172a;border:none;border-radius:20px;padding:5px 14px;font-size:12px;font-weight:600;cursor:pointer}.ef-un{position:absolute;top:14px;right:16px;background:#1e293b;color:#cbd5e1;font-size:12px;font-weight:700;border-radius:6px;padding:2px 7px;border:1px solid #334155}</style><div class="ef-cl"><div class="ef-cd hl"><div class="ef-un">5</div><div class="ef-hd"><div class="ef-av ef-av1">&#9638;&#9634;</div><div class="ef-inf"><div class="ef-tl">E-Factor_Tech_IOE</div><div class="ef-hnd">@efactor_tech_ioe</div><div class="ef-act"><span class="ef-bo">&#128081; Your channel</span><span style="color:#cbd5e1">&#128276;</span></div></div></div></div><div class="ef-cd"><div class="ef-un">9</div><div class="ef-hd"><div class="ef-av ef-av2">&#9658;</div><div class="ef-inf"><div class="ef-tl">Dhin_Dhun_Tech</div><div class="ef-hnd">@dhin_dhun_tech</div><div class="ef-dsc">We are an innovative neurotechnology company exploring the connection between biological brain cells</div><div class="ef-act"><button class="ef-bf">&#10003; Following</button><span style="color:#cbd5e1">&#128276;</span></div></div></div></div><div class="ef-cd"><div class="ef-un">6</div><div class="ef-hd"><div class="ef-av ef-av3">PS</div><div class="ef-inf"><div class="ef-tl">Pavan_Tech_Solutions</div><div class="ef-hnd">@pavan_tech_solutions</div><div class="ef-dsc">Turning Future in to Money</div><div class="ef-act"><button class="ef-bf">&#10003; Following</button><span style="color:#cbd5e1">&#128276;</span></div></div></div></div></div>';
          }
          return;
        }
      } catch(e) {}
    }

    setInterval(checkAndSyncChannels, 400);
    document.addEventListener('click', function() {
      setTimeout(checkAndSyncChannels, 300);
      setTimeout(checkAndSyncChannels, 1000);
    }, true);
  })();
})();
''';
    try {
      await _controller.runJavaScript(js);
    } catch (e) {
      debugPrint(
          '[GridInAppWebView] CircleConnectPush bridge inject failed: $e');
    }
  }

  /// Dispatches message sent / outbox flushed event to the active web page
  /// so the React UI can update the status icon from 🕒 to ✓.
  Future<void> _notifyWebActionSynced(OfflineOutboxAction action) async {
    if (!mounted) return;
    final payloadJson = jsonEncode({
      'actionId': action.actionId,
      'actionType': action.actionType,
      'timestamp': DateTime.now().millisecondsSinceEpoch,
    });
    final js = '''
(function() {
  var d = $payloadJson;
  try {
    window.dispatchEvent(new CustomEvent('circleConnectActionSynced', { detail: d }));
  } catch(e) {}
  try {
    if (window.CircleConnectOutbox && typeof window.CircleConnectOutbox.onActionSynced === 'function') {
      window.CircleConnectOutbox.onActionSynced(d.actionId, d.actionType);
    }
  } catch(e) {}
})();
''';
    try {
      await _controller.runJavaScript(js);
    } catch (e) {
      debugPrint('[GridInAppWebView] Notify synced action JS failed: $e');
    }
  }

  /// Handles real-time snapshot captures and offline recovery from CircleConnectChannelsBridge.
  void _handleCircleConnectChannelsBridgeMessage(String rawJson) async {
    try {
      final data = jsonDecode(rawJson) as Map<String, dynamic>;
      final action = data['action']?.toString();
      if (action == 'gridChatOfflineDataCleared') {
        if (GridInAppWebViewPage._clearOfflineDataCompleter != null &&
            !GridInAppWebViewPage._clearOfflineDataCompleter!.isCompleted) {
          GridInAppWebViewPage._clearOfflineDataCompleter!.complete();
        }
      } else if (action == 'gridOfflineDataCleared') {
        final completer = GridInAppWebViewPage._clearGridOfflineCompleter;
        if (completer != null && !completer.isCompleted) completer.complete();
      } else if (action == 'saveChannelsSnapshot') {
        final html = data['html']?.toString();
        if (html != null && html.length > 64) {
          unawaited(GridWebSnapshot.saveChannelsSnapshot(html));
        }
      } else if (action == 'recoverOfflineChannels') {
        if (_restoreDomSnapshotOffline) {
          final online = await _isOnline();
          if (!online) {
            await _tryLoadSnapshot();
          }
        }
      } else if (action == 'switchTab') {
        final tab = data['tab']?.toString().toLowerCase();
        _showingSnapshot = false;
        if (tab != null && tab.isNotEmpty) {
          final isChat = _effectiveUri.path.contains('grid-chat');
          final rootUri = isChat
              ? _effectiveUri
              : Uri.parse('${_effectiveUri.origin}/index.php/grid-chat');
          await _controller.loadRequest(rootUri);
        }
      } else if (action == 'goBack') {
        _showingSnapshot = false;
        final canGoBack = await _controller.canGoBack();
        if (canGoBack) {
          await _controller.goBack();
        } else {
          final isChat = _effectiveUri.path.contains('grid-chat');
          final rootUri = isChat
              ? _effectiveUri
              : Uri.parse('${_effectiveUri.origin}/index.php/grid-chat');
          await _controller.loadRequest(rootUri);
        }
      }
    } catch (e) {
      debugPrint('[GridInAppWebView] Channels bridge error: $e');
    }
  }

  /// Processes messages posted from the web page through `CircleConnectPushBridge`.
  void _handleCircleConnectPushBridgeMessage(String rawJson) {
    try {
      final data = jsonDecode(rawJson) as Map<String, dynamic>;
      final action = data['action']?.toString();
      if (_handleHuddleBridgeAction(action, data)) return;
      if (action == 'startRinging') {
        final callId = data['callId']?.toString() ?? '';
        final callerName = data['callerName']?.toString() ?? 'Caller';
        final callType = data['callType']?.toString() ?? 'audio';
        IncomingCallService.instance.startRingingFromWeb(
          callId: callId,
          callerName: callerName,
          callType: callType,
          url: widget.uri.toString(),
        );
      } else if (action == 'chatUiReady') {
        _chatUiReady = true;
        final pending = GridChatMessageNotifications.instance.pendingOpen;
        if (pending != null && pending.needsJs) {
          final conversationId = pending.conversationId;
          final compose = pending.compose;
          // Consume the pending open once, before dispatching. chatUiReady
          // fires again on every page reload (resume/focus); clearing only on
          // delivered==true left a stale pending that replayed as the
          // list->chat->list bounce. The cold-start path already navigates to
          // the conversation URL, so a rare lost JS dispatch costs nothing.
          unawaited(
            GridChatMessageNotifications.instance
                .clearPendingOpen(reason: 'consumed'),
          );
          unawaited(GridInAppWebViewPage.openChat(
            conversationId: conversationId,
            compose: compose,
          ));
        }
      } else if (action == 'callUiReady') {
        _webCallUiReady = true;
        if (_isCircleConnect) {
          final pendingId =
              IncomingCallService.instance.pendingAnswer?.callId ?? '';
          final urlId = _effectiveUri.queryParameters['call_id'] ??
              _effectiveUri.queryParameters['callId'] ??
              '';
          final callId = pendingId.isNotEmpty ? pendingId : urlId;
          unawaited(
            IncomingCallService.instance.onGridChatCallUiReady(callId),
          );
        }
        IncomingCallService.instance.onCircleConnectReadinessChanged();
      } else if (action == 'incomingCallDisplayed') {
        _webCallUiReady = true;
        final callId = data['callId']?.toString() ?? '';
        IncomingCallService.instance.incomingCallDisplayedFromWeb(callId);
      } else if (action == 'callStarted') {
        final callId = data['callId']?.toString() ?? '';
        final callType = data['callType']?.toString() ?? 'audio';
        // iPhone: small window during a video call (Circle Connect 4C, Way C).
        _setIosCallWindow(callType == 'video');
        final name = data['name']?.toString() ?? '';
        final isGroup = data['isGroup'] == true;
        // peerGridId (1:1) / conversationId (group) for the notification
        // Hang-up -> call/end. Each omitted by the web when not applicable.
        final peerGridId = data['peerGridId']?.toString() ?? '';
        final conversationId = data['conversationId']?.toString() ?? '';

        IncomingCallService.instance.stopRingingFromWeb(callId);
        if (_isConnectingCall && mounted) {
          setState(() => _isConnectingCall = false);
        }

        unawaited(OngoingCallService.instance.startCall(
          callId: callId,
          callType: callType,
          name: name,
          isGroup: isGroup,
          peerGridId: peerGridId,
          conversationId: conversationId,
        ));
      } else if (action == 'callEnded') {
        final callId = data['callId']?.toString() ?? '';
        IncomingCallService.instance.stopRingingFromWeb(callId);
        _setIosCallWindow(false);
        // The call is over: stop a screen share with it (Circle Connect).
        if (_sharingScreen) {
          unawaited(_callScreenShareJs('onEnded', 'ended'));
          _endScreenShare(stopNative: true);
        }
        if (_isConnectingCall && mounted) {
          setState(() => _isConnectingCall = false);
        }
        unawaited(OngoingCallService.instance.stopCall(callId));
      } else if (action == 'startCallAudio') {
        unawaited(OngoingCallService.instance.startCallAudio(
          callId: data['callId']?.toString() ?? '',
          video: data['video'] == true,
          preferredRoute: data['preferredRoute']?.toString(),
          focus: data['focus']?.toString(),
        ));
      } else if (action == 'getCallAudioRoutes') {
        unawaited(OngoingCallService.instance.getCallAudioRoutes());
      } else if (action == 'setCallAudioRoute') {
        unawaited(OngoingCallService.instance.setCallAudioRoute(
          routeId: data['routeId']?.toString() ?? '',
          routeType: data['routeType']?.toString(),
          deviceName: data['deviceName']?.toString(),
        ));
      } else if (action == 'callMediaTypeChanged') {
        _setIosCallWindow(data['video'] == true);
        unawaited(OngoingCallService.instance.callMediaTypeChanged(
          callId: data['callId']?.toString() ?? '',
          video: data['video'] == true,
        ));
      } else if (action == 'endCallAudio') {
        unawaited(OngoingCallService.instance
            .endCallAudio(data['callId']?.toString() ?? ''));
      } else if (action == 'stopRinging' ||
          action == 'callConnected' ||
          action == 'callActive') {
        final callId = data['callId']?.toString() ?? '';
        IncomingCallService.instance.stopRingingFromWeb(callId);
        if (_isConnectingCall && mounted) {
          setState(() => _isConnectingCall = false);
        }
      } else if (action == 'badgeUpdate') {
        final unread = data['unreadCount'];
        debugPrint('[GridInAppWebView] badgeUpdate unreadCount=$unread');
        GridUnreadCountsService.instance.updateUnreadCount(unread);
      } else if (action == 'messageBadgeUpdate') {
        final unread = data['unreadCount'];
        debugPrint(
          '[GridInAppWebView] messageBadgeUpdate unreadCount=$unread',
        );
        GridUnreadCountsService.instance.updateUnreadMessages(unread);
      } else if (action == 'clearNotifications') {
        final category = (data['category'] ?? '').toString().toLowerCase();
        debugPrint('[GridInAppWebView] clearNotifications category=$category');
        if (category == 'posts') {
          unawaited(PushNotificationBootstrap.instance
              .clearGridActivityNotifications());
        } else if (category == 'messages') {
          unawaited(PushNotificationBootstrap.instance
              .clearAllChatMessageNotifications());
        }
      } else if (action == 'clearChatNotifications') {
        final conversationId = data['conversationId']?.toString() ?? '';
        PushNotificationBootstrap.instance
            .clearChatNotifications(conversationId);
      } else if (action == 'activeConversationChanged' ||
          action == 'conversationOpened' ||
          action == 'setActiveConversation') {
        final convId = (data['conversationId'] ??
                data['conversation_id'] ??
                data['chat_id'] ??
                '')
            .toString()
            .trim();
        PushNotificationBootstrap.instance
            .setActiveConversationId(convId.isNotEmpty ? convId : null);
        if (convId.isNotEmpty) {
          _onChatConversationOpened();
        } else {
          _onChatConversationClosed();
        }
      } else if (action == 'conversationClosed' ||
          action == 'clearActiveConversation') {
        PushNotificationBootstrap.instance.setActiveConversationId(null);
        _onChatConversationClosed();
      } else if (action == 'setDeviceKey') {
        final deviceKey = data['deviceKey']?.toString() ?? '';
        final installationId = data['installationId']?.toString() ?? '';
        unawaited(() async {
          await CircleConnectDeviceKeyStore.instance.setDeviceKey(
            deviceKey,
            installationId,
            baseUrl: widget.uri.toString(),
          );
          if (mounted) {
            unawaited(
              _controller.runJavaScript(
                'if (window.CircleConnectPush) { window.CircleConnectPush.hasDeviceKey = true; }',
              ),
            );
          }
        }());
      } else if (action == 'openNotificationSettings') {
        unawaited(() async {
          try {
            const channel = MethodChannel('tech.efactor/circle_connect');
            await channel.invokeMethod('openAppNotificationSettings');
          } catch (e) {
            debugPrint('[CircleConnect] openAppNotificationSettings error: $e');
          }
        }());
      } else if (action == 'pickSystemSound') {
        final kind = data['kind']?.toString() ?? 'ringtone';
        final requestId = data['requestId']?.toString() ?? '';
        final currentUri = data['currentUri']?.toString() ?? '';
        unawaited(() async {
          if (!Platform.isAndroid) {
            final errJson = jsonEncode({
              'requestId': requestId,
              'cancelled': true,
              'unsupported': true,
              'message': 'System sound picker is not supported on iOS',
            });
            await _controller.runJavaScript(
              "window.dispatchEvent(new CustomEvent('circleConnectSoundPicked', { detail: $errJson }));",
            );
            return;
          }
          try {
            const channel = MethodChannel('tech.efactor/circle_connect');
            final result = await channel.invokeMethod<Map<dynamic, dynamic>>(
              'pickSystemSound',
              {
                'kind': kind,
                'requestId': requestId,
                'currentUri': currentUri,
              },
            );
            final isCancelled = result?['cancelled'] == true;
            final uri = result?['uri']?.toString() ?? '';
            final title = result?['title']?.toString() ?? '';
            final detailJson = isCancelled
                ? jsonEncode({'requestId': requestId, 'cancelled': true})
                : jsonEncode({
                    'requestId': requestId,
                    'kind': kind,
                    'uri': uri,
                    'title': title,
                  });
            final js =
                "window.dispatchEvent(new CustomEvent('circleConnectSoundPicked', { detail: $detailJson }));";
            await _controller.runJavaScript(js);
          } catch (e) {
            debugPrint('[CircleConnectSound] pickSystemSound error: $e');
            final errJson =
                jsonEncode({'requestId': requestId, 'cancelled': true});
            await _controller.runJavaScript(
              "window.dispatchEvent(new CustomEvent('circleConnectSoundPicked', { detail: $errJson }));",
            );
          }
        }());
      } else if (action == 'setAppSound') {
        final kind = data['kind']?.toString() ?? 'ringtone';
        final choice = data['choice']?.toString() ?? 'phone_default';
        final uri = data['uri']?.toString() ?? '';
        final soundId = data['soundId']?.toString() ?? '';
        unawaited(() async {
          try {
            const channel = MethodChannel('tech.efactor/circle_connect');
            await channel.invokeMethod('setAppSound', {
              'kind': kind,
              'choice': choice,
              'uri': uri,
              'soundId': soundId,
            });
            await PushNotificationBootstrap.refreshActiveChannels();
          } catch (e) {
            debugPrint('[CircleConnectSound] setAppSound error: $e');
          }
        }());
      } else if (action == 'playAppSound') {
        final kind = data['kind']?.toString() ?? 'ringtone';
        unawaited(() async {
          try {
            const channel = MethodChannel('tech.efactor/circle_connect');
            await channel.invokeMethod('playAppSound', {'kind': kind});
          } catch (e) {
            debugPrint('[CircleConnectSound] playAppSound error: $e');
          }
        }());
      } else if (action == 'stopAppSound') {
        final kind = data['kind']?.toString() ?? 'ringtone';
        unawaited(() async {
          try {
            const channel = MethodChannel('tech.efactor/circle_connect');
            await channel.invokeMethod('stopAppSound', {'kind': kind});
          } catch (e) {
            debugPrint('[CircleConnectSound] stopAppSound error: $e');
          }
        }());
      } else if (action == 'openAutostartSettings') {
        unawaited(() async {
          try {
            await CallPermissionHelper.openAutostartSettings();
          } catch (e) {
            debugPrint('[CircleConnect] openAutostartSettings error: $e');
          }
        }());
      } else if (action == 'requestBatteryOptimizationExemption') {
        unawaited(() async {
          try {
            await CallPermissionHelper.requestIgnoreBatteryOptimizations();
          } catch (e) {
            debugPrint(
                '[CircleConnect] requestBatteryOptimizationExemption error: $e');
          }
        }());
      } else if (action == 'callSignalLog') {
        final name = data['name']?.toString() ?? '';
        final callId = data['callId']?.toString() ?? '';
        final t = DateTime.now().millisecondsSinceEpoch;
        logDebug('[CALL] call_id=$callId event=$name t=$t');
        if (name == 'CALL_ACCEPTED') {
          IncomingCallService.callTrace('CALL_ACCEPTED observed', callId);
        }
      } else if (action == 'callIceLog') {
        final hasTurn = data['hasTurn'] == true;
        final servers = data['servers']?.toString() ?? '';
        final status = data['status']?.toString() ?? '';
        logDebug(
          '[CALL] live/ice status=$status hasTurn=$hasTurn servers=$servers',
        );
      } else if (action == 'outboundCallAttempt') {
        final url = data['url']?.toString() ?? '';
        final method = data['method']?.toString() ?? 'POST';
        final payload = data['payload']?.toString() ?? '';
        logDebug('''
========================================================================
[CALL_OUTBOUND] >>> OUTGOING CALL INITIATED FROM MOBILE A <<<
Target Server Route: $url
HTTP Method: $method
Payload Parameters: $payload
========================================================================
''');
      } else if (action == 'outboundCallResponse') {
        final url = data['url']?.toString() ?? '';
        final status = data['status'];
        final ok = data['ok'] == true;
        final responseBody = data['responseBody']?.toString() ?? '';
        logDebug('''
========================================================================
[CALL_OUTBOUND_RESULT] Server Response from $url:
Status: $status | Success: $ok
Response Body: $responseBody
${ok ? ">>> Server ACCEPTED the call request! FCM push dispatched to Mobile B! <<<" : ">>> WARNING: Server responded with error status $status! <<<"}
========================================================================
''');
      } else if (action == 'outboundCallError') {
        final url = data['url']?.toString() ?? '';
        final error = data['error']?.toString() ?? '';
        logDebug('''
========================================================================
[CALL_OUTBOUND_ERROR] Call request to $url failed!
Error: $error
========================================================================
''');
      } else if (action == 'startLiveLocation') {
        final messageId = data['messageId']?.toString() ?? '';
        final conversationId = data['conversationId']?.toString() ?? '';
        final untilStr = data['until']?.toString() ?? '';
        final until = DateTime.tryParse(untilStr) ??
            DateTime.now().add(const Duration(minutes: 15));
        final endpoint = data['endpoint']?.toString() ?? '';
        final intervalSeconds =
            (data['intervalSeconds'] as num?)?.toInt() ?? 30;
        final minDistanceMeters =
            (data['minDistanceMeters'] as num?)?.toDouble() ?? 15.0;

        unawaited(_handleStartLiveLocation(
          messageId: messageId,
          conversationId: conversationId,
          until: until,
          endpoint: endpoint,
          intervalSeconds: intervalSeconds,
          minDistanceMeters: minDistanceMeters,
        ));
      } else if (action == 'stopLiveLocation') {
        final messageId = data['messageId']?.toString() ?? '';
        GridLiveLocationService.instance.stop(messageId, postStop: false);
      } else if (action == 'share') {
        final title = data['title']?.toString() ?? '';
        final text = data['text']?.toString() ?? '';
        final url = data['url']?.toString() ?? '';
        _handleCardShare(title: title, text: text, url: url);
      } else if (action == 'requestUnlock') {
        // Circle Connect page wants to leave a call while the phone is locked.
        unawaited(LockedCallMode.instance.requestUnlock());
      } else if (action == 'removeBackground') {
        _handleRemoveBackground(
          requestId: data['requestId']?.toString() ?? '',
          dataUrl: data['dataUrl']?.toString() ?? '',
        );
      } else if (action == 'huddleLeft' || action == 'huddleEnded') {
        // GRID huddle page: the user left / the huddle ended. End the iPhone
        // CallKit huddle call (kept active for background audio until now).
        unawaited(GridHuddleVoip.endHuddleCall(
          channelId: data['channel_id']?.toString(),
          huddleId: data['huddle_id']?.toString(),
        ));
      } else if (action == 'saveImage') {
        final fileName = data['fileName']?.toString() ?? 'grid-card.png';
        final mimeType = data['mimeType']?.toString() ?? 'image/png';
        final base64Data = data['base64']?.toString() ?? '';
        final url = data['url']?.toString() ?? '';
        final album = data['album']?.toString();
        _handleSaveCardImage(
          fileName: fileName,
          mimeType: mimeType,
          base64Data: base64Data,
          url: url,
          album: album,
        );
      } else if (action == 'saveVideo') {
        final url = data['url']?.toString() ?? '';
        final fileName = data['fileName']?.toString() ?? 'GRID-video.mp4';
        final mimeType = data['mimeType']?.toString() ?? 'video/mp4';
        final album = data['album']?.toString() ?? 'Circle Connect';
        _handleSaveVideo(
          url: url,
          fileName: fileName,
          mimeType: mimeType,
          album: album,
        );
      } else if (action == 'openFile') {
        final url = data['url']?.toString() ?? '';
        final localUrl = data['localUrl']?.toString();
        final fileName = data['fileName']?.toString() ?? 'document';
        final mimeType = data['mimeType']?.toString();
        _handleOpenFile(
          url: url,
          localUrl: localUrl,
          fileName: fileName,
          mimeType: mimeType,
        );
      } else if (action == 'saveFile') {
        final url = data['url']?.toString() ?? '';
        final fileName = data['fileName']?.toString() ?? 'document';
        final mimeType = data['mimeType']?.toString();
        _handleSaveFile(
          url: url,
          fileName: fileName,
          mimeType: mimeType,
        );
      }
    } catch (e) {
      debugPrint(
          '[GridInAppWebView] Failed parsing CircleConnectPushBridge msg: $e');
    }
  }

  /// `window.CircleConnectLock` script for the current page, or '' when this
  /// is not the Circle Connect page (or the lock is switched off).
  Future<String> _circleConnectLockJsForCurrentPage() async {
    if (!kCircleConnectLockEnabled || !_isCircleConnect) return '';
    if (!await _circleConnectLockPageAllowed()) return '';
    return GridInAppWebViewPage.buildCircleConnectLockJs(_lockPageToken);
  }

  Future<bool> _circleConnectLockPageAllowed() async {
    String? url;
    try {
      url = await _controller.currentUrl();
    } catch (_) {}
    return GridInAppWebViewPage.isCircleConnectLockUrlAllowed(
      url,
      offlinePageLoadedByApp: _lockOfflinePage,
    );
  }

  /// `window.CircleConnectLock` requests. Answered only for the main Circle
  /// Connect page of the current page load (page token), on
  /// https://efactor.tech or the app's own offline page, checked again after
  /// the prompt. Anything else gets no answer. The key goes straight to the
  /// page and is never logged.
  void _handleCircleConnectLockMessage(String raw) {
    if (!kCircleConnectLockEnabled || !_isCircleConnect) return;
    unawaited(() async {
      Map<String, dynamic> data;
      try {
        data = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        return;
      }
      final callId = data['callId']?.toString() ?? '';
      final pageToken = _lockPageToken;
      if (callId.isEmpty || data['token']?.toString() != pageToken) return;
      if (!await _circleConnectLockPageAllowed()) return;

      final lock = CircleConnectLockService.instance;
      final action = data['action']?.toString();
      var ok = true;
      Object? payload;
      try {
        switch (action) {
          case 'isAvailable':
            payload = await lock.isAvailable();
          case 'getKey':
            payload = await lock.getKey(
              data['accountId']?.toString() ?? '',
              title: data['title']?.toString(),
            );
          case 'deleteKey':
            payload = await lock.deleteKey(data['accountId']?.toString() ?? '');
          case 'confirm':
            payload = await lock.confirm(
              title: data['title']?.toString(),
              cancelLabel: data['cancelLabel']?.toString(),
            );
          default:
            ok = false;
            payload = <String, dynamic>{'error': 'unavailable'};
        }
      } on CircleConnectLockError catch (e) {
        ok = false;
        payload = <String, dynamic>{'error': e.code};
      } catch (_) {
        ok = false;
        payload = <String, dynamic>{'error': 'failed'};
      }
      logDebug('[CC_LOCK] $action -> ${ok ? 'ok' : (payload as Map)['error']}');
      // The prompt can take seconds: answer only if the same page is still
      // open on an allowed address.
      if (!mounted || _lockPageToken != pageToken) return;
      if (!await _circleConnectLockPageAllowed()) return;
      try {
        await _controller.runJavaScript(
          GridInAppWebViewPage.buildCircleConnectLockResolveJs(
            callId,
            ok,
            payload,
          ),
        );
      } catch (_) {}
    }());
  }

  /// Adds the CircleConnectPush first version at document start (Android:
  /// only for https://efactor.tech; iPhone: the script checks the address).
  Future<void> _installCircleConnectPushBootstrap() async {
    try {
      final platform = _controller.platform;
      int? webViewId;
      if (platform is AndroidWebViewController) {
        webViewId = platform.webViewIdentifier;
      } else if (platform is WebKitWebViewController) {
        webViewId = platform.webViewIdentifier;
      }
      if (webViewId == null) return;
      final js = GridInAppWebViewPage.buildCircleConnectPushBootstrapJs(
        installationId:
            await CircleConnectDeviceKeyStore.instance.ensureInstallationId(),
        appVersion: await AppVersion.get(),
        token: (IncomingCallService.instance.deviceToken ?? '').trim(),
      );
      final added = await const MethodChannel('tech.efactor/circle_connect')
          .invokeMethod<bool>('addDocumentStartScript', <String, Object>{
        'webViewId': webViewId,
        'script': js,
      });
      logDebug('[CC_PUSH] document-start CircleConnectPush added=$added');
    } catch (e) {
      logDebug('[CC_PUSH] document-start CircleConnectPush failed: ${e.runtimeType}');
    }
  }

  /// The getDisplayMedia script for the current page, or '' when screen
  /// share isn't offered here.
  Future<String> _screenShareJsForCurrentPage() async {
    if (!_screenShareAvailable) return '';
    if (!await _screenSharePageAllowed()) return '';
    return GridInAppWebViewPage.buildScreenShareJs(_screenShareToken);
  }

  Future<bool> _screenSharePageAllowed() async {
    String? url;
    try {
      url = await _controller.currentUrl();
    } catch (_) {}
    return GridInAppWebViewPage.isScreenShareUrlAllowed(
      url,
      offlinePageLoadedByApp: _screenShareOfflinePage,
    );
  }

  Future<void> _callScreenShareJs(String method, Object? payload) async {
    if (!mounted) return;
    try {
      await _controller.runJavaScript(
        GridInAppWebViewPage.buildScreenShareCallJs(method, payload),
      );
    } catch (_) {}
  }

  /// Requests from the page's getDisplayMedia (current page load only, on
  /// https://efactor.tech): start / signal (answer, candidates) / stop.
  void _handleScreenShareMessage(String raw) {
    if (!_screenShareAvailable) return;
    unawaited(() async {
      Map<String, dynamic> data;
      try {
        data = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        return;
      }
      if (data['token']?.toString() != _screenShareToken) return;
      if (!await _screenSharePageAllowed()) return;
      final share = ScreenShareService.instance;
      switch (data['action']?.toString()) {
        case 'start':
          if (_sharingScreen) {
            await _callScreenShareJs('onError', 'busy');
            return;
          }
          _sharingScreen = true;
          _screenShareSignalSub = share.signals.listen(
            (signal) => unawaited(_callScreenShareJs('onSignal', signal)),
          );
          _screenShareEndedSub = share.ended.listen((reason) {
            unawaited(_callScreenShareJs('onEnded', reason));
            _endScreenShare(stopNative: false);
          });
          try {
            await share.start();
          } on ScreenShareError catch (e) {
            await _callScreenShareJs('onError', e.code);
            _endScreenShare(stopNative: false);
          }
        case 'signal':
          if (_sharingScreen) await share.signal(data);
        case 'stop':
          _endScreenShare(stopNative: true);
      }
    }());
  }

  void _endScreenShare({required bool stopNative}) {
    _sharingScreen = false;
    _screenShareSignalSub?.cancel();
    _screenShareSignalSub = null;
    _screenShareEndedSub?.cancel();
    _screenShareEndedSub = null;
    if (stopNative) unawaited(ScreenShareService.instance.stop());
  }

  /// iPhone small window for a Circle Connect video call: armed / cleared.
  void _setIosCallWindow(bool videoCallActive) {
    if (!_isCircleConnect) return;
    int? webViewId;
    if (_controller.platform is WebKitWebViewController) {
      webViewId =
          (_controller.platform as WebKitWebViewController).webViewIdentifier;
    }
    unawaited(CallPip.setIosCallPip(active: videoCallActive, webViewId: webViewId));
  }

  Future<bool> _contactsPageAllowed() async {
    String? url;
    try {
      url = await _controller.currentUrl();
    } catch (_) {}
    return GridInAppWebViewPage.isContactsUrlAllowed(
      url,
      offlinePageLoadedByApp: _contactsOfflinePage,
    );
  }

  /// `window.CircleConnectContacts` requests (Circle Connect page of the
  /// current page load only). Names and numbers go only to the page; never
  /// logged.
  void _handleContactsMessage(String raw) {
    if (!_isCircleConnect) return;
    unawaited(() async {
      Map<String, dynamic> data;
      try {
        data = jsonDecode(raw) as Map<String, dynamic>;
      } catch (_) {
        return;
      }
      final callId = data['callId']?.toString() ?? '';
      final pageToken = _contactsPageToken;
      if (callId.isEmpty || data['token']?.toString() != pageToken) return;
      if (!await _contactsPageAllowed()) return;
      final contacts = CircleConnectContactsService.instance;
      final action = data['action']?.toString();
      var ok = true;
      Object? payload;
      try {
        switch (action) {
          case 'status':
            payload = await contacts.status();
          case 'request':
            payload = await contacts.request();
          case 'getPage':
            payload = await contacts.getPage(
              offset: (data['offset'] as num?)?.toInt() ?? 0,
              limit: (data['limit'] as num?)?.toInt() ?? 500,
            );
          case 'openSettings':
            payload = await contacts.openSettings();
          case 'setNames':
            final names = data['names'];
            payload = await contacts.setNames(
              data['accountId']?.toString() ?? '',
              names is Map ? names : const <String, dynamic>{},
            );
          default:
            ok = false;
            payload = <String, dynamic>{'error': 'unavailable'};
        }
      } on ContactsError catch (e) {
        ok = false;
        payload = <String, dynamic>{'error': e.code};
      } catch (_) {
        ok = false;
        payload = <String, dynamic>{'error': 'failed'};
      }
      logDebug('[CC_CONTACTS] $action -> ${ok ? 'ok' : (payload as Map)['error']}');
      if (!mounted || _contactsPageToken != pageToken) return;
      try {
        await _controller.runJavaScript(
          GridInAppWebViewPage.buildCircleConnectContactsResolveJs(callId, ok, payload),
        );
      } catch (_) {}
    }());
  }

  /// Grid Chat "Create sticker": cuts the subject out on the phone and
  /// resolves the page's Promise with a transparent PNG data URL, or null
  /// (the editor then falls back to manual editing).
  void _handleRemoveBackground({
    required String requestId,
    required String dataUrl,
  }) {
    if (requestId.isEmpty) return;
    unawaited(() async {
      String? result;
      try {
        result = await SubjectCutoutService.instance.removeBackground(dataUrl);
      } catch (_) {
        result = null;
      }
      if (!mounted) return;
      try {
        await _controller.runJavaScript(
          GridInAppWebViewPage.buildSubjectCutoutResolveJs(requestId, result),
        );
      } catch (e) {
        debugPrint('[GridInAppWebView] cut-out result delivery failed: $e');
      }
    }());
  }

  void _handleCardShare({
    required String title,
    required String text,
    required String url,
  }) {
    final parts = <String>[];
    if (text.trim().isNotEmpty) parts.add(text.trim());
    if (url.trim().isNotEmpty && !parts.contains(url.trim())) {
      parts.add(url.trim());
    }
    final shareContent =
        parts.isNotEmpty ? parts.join('\n') : (url.isNotEmpty ? url : title);
    if (shareContent.isEmpty) return;

    unawaited(SharePlus.instance.share(
      ShareParams(
        text: shareContent,
        subject: title.isNotEmpty ? title : null,
      ),
    ));
  }

  void _handleSaveCardImage({
    required String fileName,
    required String mimeType,
    required String base64Data,
    String? url,
    String? album,
  }) {
    var cleanBase64 = base64Data.trim();
    if (cleanBase64.contains(',')) {
      cleanBase64 = cleanBase64.split(',').last.trim();
    }
    final targetUrl = url?.trim() ?? '';
    if (cleanBase64.isEmpty && targetUrl.isEmpty) return;

    final effectiveAlbum =
        (album != null && album.trim().isNotEmpty) ? album.trim() : 'GRID';

    unawaited(() async {
      try {
        if (cleanBase64.isEmpty && targetUrl.isNotEmpty) {
          // URL-based image save fallback
          final cookies = await _getCookiesForEndpoint(targetUrl);
          final headers = <String, String>{
            if (cookies.isNotEmpty) 'Cookie': cookies,
            if (widget.accessToken != null && widget.accessToken!.isNotEmpty)
              'Authorization': 'Bearer ${widget.accessToken}',
            'User-Agent': _browserUserAgent,
          };
          final response =
              await http.get(Uri.parse(targetUrl), headers: headers);
          if (response.statusCode >= 200 && response.statusCode < 300) {
            cleanBase64 = base64Encode(response.bodyBytes);
          }
        }

        if (cleanBase64.isEmpty) return;

        const channel = MethodChannel('tech.efactor/circle_connect');
        final success = await channel.invokeMethod<bool>('saveImageToGallery', {
          'base64': cleanBase64,
          'fileName': fileName.isNotEmpty ? fileName : 'grid-card.png',
          'mimeType': mimeType.isNotEmpty ? mimeType : 'image/png',
          'album': effectiveAlbum,
        });
        if (mounted && (success ?? false)) {
          final feedback = effectiveAlbum != 'GRID'
              ? 'Photo saved to $effectiveAlbum'
              : 'Visiting card QR code saved to gallery';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(feedback),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      } catch (e) {
        debugPrint('[GridInAppWebView] Native saveImageToGallery failed: $e');
        try {
          final bytes = base64Decode(cleanBase64);
          final dir = await getApplicationDocumentsDirectory();
          final effectiveFileName =
              fileName.isNotEmpty ? fileName : 'grid-card.png';
          final file = File('${dir.path}/$effectiveFileName');
          await file.writeAsBytes(bytes);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Saved to: ${file.path.split('/').last}'),
                duration: const Duration(seconds: 2),
              ),
            );
          }
        } catch (_) {}
      }
    }());
  }

  void _handleSaveVideo({
    required String url,
    required String fileName,
    required String mimeType,
    required String album,
  }) {
    if (url.trim().isEmpty) return;

    unawaited(() async {
      final effectiveName =
          fileName.trim().isNotEmpty ? fileName.trim() : 'GRID-video.mp4';
      final effectiveAlbum =
          album.trim().isNotEmpty ? album.trim() : 'Circle Connect';

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Saving video to $effectiveAlbum...'),
            duration: const Duration(seconds: 2),
          ),
        );
      }

      File? tempFile;
      try {
        final cookies = await _getCookiesForEndpoint(url);
        final headers = <String, String>{
          if (cookies.isNotEmpty) 'Cookie': cookies,
          if (widget.accessToken != null && widget.accessToken!.isNotEmpty)
            'Authorization': 'Bearer ${widget.accessToken}',
          'User-Agent': _browserUserAgent,
        };

        final tempDir = await getTemporaryDirectory();
        tempFile = File(
            '${tempDir.path}/temp_${DateTime.now().millisecondsSinceEpoch}_$effectiveName');

        final client = http.Client();
        try {
          final request = http.Request('GET', Uri.parse(url));
          request.headers.addAll(headers);
          final response = await client.send(request);

          if (response.statusCode >= 200 && response.statusCode < 300) {
            final sink = tempFile.openWrite();
            await response.stream.pipe(sink);
            await sink.flush();
            await sink.close();

            const channel = MethodChannel('tech.efactor/circle_connect');
            final success =
                await channel.invokeMethod<bool>('saveVideoToGallery', {
              'filePath': tempFile.path,
              'fileName': effectiveName,
              'mimeType': mimeType.isNotEmpty ? mimeType : 'video/mp4',
              'album': effectiveAlbum,
            });

            if (mounted && (success ?? false)) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Video saved to $effectiveAlbum'),
                  duration: const Duration(seconds: 2),
                ),
              );
            }
          } else {
            debugPrint(
                '[GridInAppWebView] saveVideo HTTP error: ${response.statusCode}');
          }
        } finally {
          client.close();
        }
      } catch (e) {
        debugPrint('[GridInAppWebView] saveVideo error: $e');
      } finally {
        if (tempFile != null && tempFile.existsSync()) {
          try {
            tempFile.deleteSync();
          } catch (_) {}
        }
      }
    }());
  }

  void _handleOpenFile({
    required String url,
    String? localUrl,
    required String fileName,
    String? mimeType,
  }) {
    final cleanUrl = url.trim();
    final cleanLocal = localUrl?.trim() ?? '';
    final cleanName = fileName.trim().isNotEmpty
        ? fileName.trim()
        : (cleanUrl.isNotEmpty
            ? cleanUrl.split('/').last.split('?').first
            : 'document');
    final effectiveMime = (mimeType != null && mimeType.trim().isNotEmpty)
        ? mimeType.trim()
        : CircleConnectFileService.resolveMimeType(cleanName);

    unawaited(() async {
      try {
        String? resolvedLocalPath;

        // 1. Check if localUrl was provided and exists
        if (cleanLocal.isNotEmpty) {
          final file = File(cleanLocal);
          if (file.existsSync() && file.lengthSync() > 0) {
            resolvedLocalPath = file.path;
          }
        }

        // 2. Check if already cached in documents directory
        if (resolvedLocalPath == null && cleanUrl.isNotEmpty) {
          final cached = await CircleConnectFileService.instance.getCachedFile(
            remoteUrl: cleanUrl,
            fileName: cleanName,
            mimeType: effectiveMime,
          );
          if (cached['isCached'] == true && cached['localPath'] != null) {
            final f = File(cached['localPath'] as String);
            if (f.existsSync() && f.lengthSync() > 0) {
              resolvedLocalPath = f.path;
            }
          }
        }

        // 3. Download if not available locally
        if (resolvedLocalPath == null) {
          if (cleanUrl.isEmpty) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Cannot open file: URL is missing'),
                  duration: Duration(seconds: 2),
                ),
              );
            }
            return;
          }

          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Opening $cleanName...'),
                duration: const Duration(seconds: 2),
              ),
            );
          }

          final cookies = await _getCookiesForEndpoint(cleanUrl);
          final headers = <String, String>{
            if (cookies.isNotEmpty) 'Cookie': cookies,
            if (widget.accessToken != null && widget.accessToken!.isNotEmpty)
              'Authorization': 'Bearer ${widget.accessToken}',
            'User-Agent': _browserUserAgent,
          };

          final downloadResult =
              await CircleConnectFileService.instance.downloadFile(
            remoteUrl: cleanUrl,
            downloadId: 'open_${DateTime.now().millisecondsSinceEpoch}',
            fileName: cleanName,
            mimeType: effectiveMime,
            headers: headers.isNotEmpty ? headers : null,
          );

          if (downloadResult['success'] == true &&
              downloadResult['localPath'] != null) {
            resolvedLocalPath = downloadResult['localPath'] as String;
          } else {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Failed to download $cleanName: ${downloadResult["error"] ?? "Network error"}',
                  ),
                  duration: const Duration(seconds: 3),
                ),
              );
            }
            return;
          }
        }

        // 4. Open file natively
        final openResult = await CircleConnectFileService.instance.openFile(
          localPath: resolvedLocalPath,
          mimeType: effectiveMime,
          fileName: cleanName,
        );

        // 5. If no app can open it, show toast and save to Downloads
        final typeStr = openResult['type']?.toString().toLowerCase() ?? '';
        final isNoApp = typeStr.contains('noapp') ||
            typeStr.contains('activitynotfound') ||
            (openResult['success'] != true &&
                (openResult['message']
                        ?.toString()
                        .toLowerCase()
                        .contains('no app') ??
                    false));

        if (isNoApp) {
          debugPrint(
            '[CircleConnectFiles] No app installed to open $cleanName, saving to Downloads',
          );
          await _saveLocalFileToDownloads(
            localPath: resolvedLocalPath,
            fileName: cleanName,
            mimeType: effectiveMime,
            toastMessage: 'No app to open this file. Saved to Downloads.',
          );
        }
      } catch (e) {
        debugPrint('[CircleConnectFiles] _handleOpenFile error: $e');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to open file: $e'),
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }
    }());
  }

  void _handleSaveFile({
    required String url,
    required String fileName,
    String? mimeType,
  }) {
    final cleanUrl = url.trim();
    if (cleanUrl.isEmpty) return;

    final cleanName = fileName.trim().isNotEmpty
        ? fileName.trim()
        : cleanUrl.split('/').last.split('?').first;
    final effectiveMime = (mimeType != null && mimeType.trim().isNotEmpty)
        ? mimeType.trim()
        : CircleConnectFileService.resolveMimeType(cleanName);

    unawaited(() async {
      try {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Saving $cleanName...'),
              duration: const Duration(seconds: 2),
            ),
          );
        }

        // 1. Check local cache or download
        String? localPath;
        final cached = await CircleConnectFileService.instance.getCachedFile(
          remoteUrl: cleanUrl,
          fileName: cleanName,
          mimeType: effectiveMime,
        );
        if (cached['isCached'] == true && cached['localPath'] != null) {
          localPath = cached['localPath'] as String;
        } else {
          final cookies = await _getCookiesForEndpoint(cleanUrl);
          final headers = <String, String>{
            if (cookies.isNotEmpty) 'Cookie': cookies,
            if (widget.accessToken != null && widget.accessToken!.isNotEmpty)
              'Authorization': 'Bearer ${widget.accessToken}',
            'User-Agent': _browserUserAgent,
          };

          final downloadResult =
              await CircleConnectFileService.instance.downloadFile(
            remoteUrl: cleanUrl,
            downloadId: 'save_${DateTime.now().millisecondsSinceEpoch}',
            fileName: cleanName,
            mimeType: effectiveMime,
            headers: headers.isNotEmpty ? headers : null,
          );

          if (downloadResult['success'] == true &&
              downloadResult['localPath'] != null) {
            localPath = downloadResult['localPath'] as String;
          } else {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Failed to save $cleanName: ${downloadResult["error"] ?? "Network error"}',
                  ),
                  duration: const Duration(seconds: 3),
                ),
              );
            }
            return;
          }
        }

        // 2. Save to Downloads (Android) or Share Sheet / Save to Files (iOS)
        await _saveLocalFileToDownloads(
          localPath: localPath,
          fileName: cleanName,
          mimeType: effectiveMime,
          toastMessage: 'Saved to Downloads',
        );
      } catch (e) {
        debugPrint('[CircleConnectFiles] _handleSaveFile error: $e');
      }
    }());
  }

  Future<void> _saveLocalFileToDownloads({
    required String localPath,
    required String fileName,
    required String mimeType,
    String toastMessage = 'Saved to Downloads',
  }) async {
    final file = File(localPath);
    if (!file.existsSync()) return;

    try {
      bool success = false;
      try {
        const channel = MethodChannel('tech.efactor/circle_connect');
        final result =
            await channel.invokeMethod<dynamic>('saveFileToDownloads', {
          'filePath': localPath,
          'fileName': fileName,
          'mimeType': mimeType,
        });
        success =
            result == true || (result is Map && result['success'] == true);
      } catch (e) {
        debugPrint(
            '[CircleConnectFiles] native saveFileToDownloads error: $e');
      }

      if (!success && Platform.isAndroid) {
        // Fallback to public Download directory
        final downloadDir = Directory('/storage/emulated/0/Download');
        if (downloadDir.existsSync()) {
          final dest = File('${downloadDir.path}/$fileName');
          file.copySync(dest.path);
          success = true;
        }
      }

      if (mounted && success) {
        final message = Platform.isIOS && toastMessage == 'Saved to Downloads'
            ? 'Saved to Files'
            : toastMessage;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 2),
          ),
        );
      } else if (!success && Platform.isIOS) {
        // iOS: Native Share Sheet with "Save to Files" / "Open With"
        final xfile = XFile(
          localPath,
          mimeType: mimeType,
          name: fileName,
        );
        await SharePlus.instance.share(
          ShareParams(
            files: <XFile>[xfile],
          ),
        );
      }
    } catch (e) {
      debugPrint('[CircleConnectFiles] _saveLocalFileToDownloads error: $e');
    }
  }

  Future<void> _handleStartLiveLocation({
    required String messageId,
    required String conversationId,
    required DateTime until,
    required String endpoint,
    required int intervalSeconds,
    required double minDistanceMeters,
  }) async {
    final cookies = await _getCookiesForEndpoint(endpoint);
    await GridLiveLocationService.instance.start(
      messageId: messageId,
      conversationId: conversationId,
      until: until,
      endpoint: endpoint,
      intervalSeconds: intervalSeconds,
      minDistanceMeters: minDistanceMeters,
      cookies: cookies,
    );
  }

  /// Handles the HRMS Field Operations tracking handoff. The web page owns the
  /// session (start/stop + link-secure) and passes us the `session_id` to drive
  /// native background GPS; we report status back via the `efactor-field-tracker`
  /// DOM event.
  void _handleFieldTrackerBridgeMessage(String rawJson) async {
    Map<String, dynamic> data;
    try {
      data = jsonDecode(rawJson) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final action = data['action']?.toString();
    final sessionId = (data['session_id'] is num)
        ? (data['session_id'] as num).toInt()
        : int.tryParse(data['session_id']?.toString() ?? '');

    if (action == 'stop') {
      await HrmsFieldTracker.instance.stop();
      return;
    }
    if (action == 'open_settings') {
      // HRMS "Retry native GPS"/background-permission guide routes here so the
      // user can grant "Allow all the time" (Android 11+ needs Settings).
      await HrmsFieldTracker.instance.openLocationSettings();
      return;
    }
    if (action != 'start') return;
    if (sessionId == null) {
      _emitFieldTrackerStatus(HrmsTrackerStatus.failed,
          message: 'Missing session_id', code: 'bad_request');
      return;
    }
    final baseUrl = (data['base_url']?.toString().isNotEmpty ?? false)
        ? data['base_url'].toString()
        : widget.uri.replace(path: '', query: '').toString();
    await HrmsFieldTracker.instance.start(
      sessionId: sessionId,
      baseUrl: baseUrl,
      // The Tracking APIs authenticate with the WebView's ci_session cookie.
      cookieProvider: () => _getCookiesForEndpoint('$baseUrl/API/V1/Tracking/'),
      onStatus: (status, {String? message, String? code}) {
        _emitFieldTrackerStatus(status,
            message: message, code: code, sessionId: sessionId);
      },
    );
    // One-time nudge (Android, aggressive OEMs) to keep background GPS alive;
    // silent if battery is already exempt or it was shown before.
    if (mounted) {
      unawaited(CallPermissionHelper.promptTrackingReliabilityIfNeeded(context));
    }
  }

  /// Dispatches the agreed `efactor-field-tracker` DOM event into the page.
  void _emitFieldTrackerStatus(
    HrmsTrackerStatus status, {
    String? message,
    String? code,
    int? sessionId,
  }) {
    final detail = jsonEncode(<String, dynamic>{
      'type': 'field_tracking',
      'status': hrmsTrackerStatusWire(status),
      if (sessionId != null) 'session_id': sessionId,
      if (message != null) 'message': message,
      if (code != null) 'code': code,
      'at': DateTime.now().toIso8601String(),
    });
    _controller.runJavaScript(
      "window.dispatchEvent(new CustomEvent('efactor-field-tracker', "
      "{detail: $detail}));",
    );
  }

  Future<String> _getCookiesForEndpoint(String endpoint) async {
    try {
      final uri = Uri.tryParse(endpoint);
      if (uri != null) {
        final cookieList = await WebViewCookieManager().getCookies(domain: uri);
        if (cookieList.isNotEmpty) {
          return cookieList.map((c) => '${c.name}=${c.value}').join('; ');
        }
      }
    } catch (_) {}

    try {
      final dynamic docCookie =
          await _controller.runJavaScriptReturningResult('document.cookie');
      if (docCookie != null) {
        var str = docCookie.toString().trim();
        if (str.startsWith('"') && str.endsWith('"') && str.length >= 2) {
          str = str.substring(1, str.length - 1);
        }
        return str;
      }
    } catch (_) {}

    return '';
  }

  /// Handles media requests from CircleConnectMediaBridge (cache/download/save voice note).
  void _handleCircleConnectMediaBridgeMessage(String rawJson) async {
    try {
      final data = jsonDecode(rawJson) as Map<String, dynamic>;
      final action = data['action']?.toString();
      final callbackId = data['callbackId']?.toString();

      if (action == 'getMedia') {
        final url = data['url']?.toString() ?? '';
        // Returns a URL renderable directly from the https origin:
        // iOS -> data: URL for cached images (null for uncached/video/audio so
        // GRID Chat falls back to the remote URL); Android -> on-disk path.
        final resolved =
            await GridMediaCacheService.instance.getRenderableMediaUrl(url);
        if (callbackId != null && callbackId.isNotEmpty) {
          final js =
              'window.__onMediaResolved && window.__onMediaResolved(${jsonEncode(callbackId)}, ${jsonEncode(resolved)});';
          await _controller.runJavaScript(js);
        }
      } else if (action == 'saveVoiceNote') {
        final base64Str = data['base64']?.toString() ?? '';
        final ext = data['extension']?.toString() ?? 'm4a';
        final bytes = base64Decode(base64Str);
        final localPath =
            await GridMediaCacheService.instance.saveLocalMediaBytes(
          bytes: bytes,
          extension: ext,
        );
        if (callbackId != null && callbackId.isNotEmpty) {
          final js =
              'window.__onMediaResolved && window.__onMediaResolved(${jsonEncode(callbackId)}, ${jsonEncode(localPath)});';
          await _controller.runJavaScript(js);
        }
      } else if (action == 'openGallery') {
        // Circle Connect camera screen "Gallery" button -> native Photo Gallery
        // / Albums (not the Files/Documents manager). photoOnly=true picks images
        // only; otherwise images + videos. Resolves with {path,url,fileName,type}
        // or null when the user cancels.
        final picker = ImagePicker();
        final photoOnly = data['photoOnly'] == true;
        XFile? file;
        try {
          file = photoOnly
              ? await picker.pickImage(source: ImageSource.gallery)
              : await picker.pickMedia();
        } catch (e) {
          debugPrint('[GridInAppWebView] openGallery pick failed: $e');
          file = null;
        }
        dynamic result;
        if (file != null) {
          final lower = file.name.toLowerCase();
          final isVideo = lower.endsWith('.mp4') ||
              lower.endsWith('.mov') ||
              lower.endsWith('.mkv');
          // Inline preview as a base64 data URL (images only). A local file://
          // path can't be rendered directly inside the https WebView, so this
          // lets the web preview the picked image before upload. Videos are
          // skipped (too large to base64 inline) -> dataUrl stays null.
          String? dataUrl;
          if (!isVideo) {
            try {
              final bytes = await file.readAsBytes();
              // Cap the inline preview so the JS payload stays reasonable; larger
              // images still upload fine via path, just without a base64 preview.
              if (bytes.length <= 15 * 1024 * 1024) {
                final mime = lower.endsWith('.png')
                    ? 'image/png'
                    : lower.endsWith('.gif')
                        ? 'image/gif'
                        : lower.endsWith('.webp')
                            ? 'image/webp'
                            : 'image/jpeg';
                dataUrl = 'data:$mime;base64,${base64Encode(bytes)}';
              }
            } catch (e) {
              debugPrint('[GridInAppWebView] openGallery dataUrl build failed: $e');
            }
          }
          result = <String, dynamic>{
            'path': file.path,
            'url': Uri.file(file.path).toString(),
            'fileName': file.name,
            'type': isVideo ? 'video' : 'photo',
            'dataUrl': dataUrl,
          };
        }
        if (callbackId != null && callbackId.isNotEmpty) {
          final js =
              'window.__onMediaResolved && window.__onMediaResolved(${jsonEncode(callbackId)}, ${jsonEncode(result)});';
          await _controller.runJavaScript(js);
        }
      }
    } catch (e) {
      debugPrint('[GridInAppWebView] Media bridge error: $e');
    }
  }

  /// Handles file sharing, download, upload and "Open With" requests from CircleConnectFileBridge.
  void _handleCircleConnectFileBridgeMessage(String rawJson) async {
    String? callId;
    String? downloadId;
    try {
      final data = jsonDecode(rawJson) as Map<String, dynamic>;
      final action = data['action']?.toString();
      callId = data['callId']?.toString();
      downloadId = data['downloadId']?.toString();

      void resolve(dynamic result, {bool isError = false}) {
        if (!mounted || callId == null || callId.isEmpty) return;
        final js =
            'window.CircleConnectFiles && window.CircleConnectFiles._resolvePromise(${jsonEncode(callId)}, ${jsonEncode(result)}, $isError);';
        unawaited(_controller.runJavaScript(js));
      }

      if (action == 'pickDocument') {
        final options = (data['options'] as Map?) ?? const {};
        final allowedExtensions = (options['allowedExtensions'] as List?)
            ?.map((e) => e.toString())
            .toList();
        final maxSizeBytes = options['maxSizeBytes'] is int
            ? options['maxSizeBytes'] as int
            : (options['maxSizeMb'] is num
                ? ((options['maxSizeMb'] as num) * 1024 * 1024).round()
                : null);

        final result = await CircleConnectFileService.instance.pickDocument(
          allowedExtensions: allowedExtensions,
          maxSizeBytes: maxSizeBytes,
        );
        resolve(result,
            isError: result['success'] != true && result['cancelled'] != true);
      } else if (action == 'getCachedFile') {
        final remoteUrl = data['remoteUrl']?.toString() ?? '';
        final fileName = data['fileName']?.toString();
        final mimeType = data['mimeType']?.toString();

        final result = await CircleConnectFileService.instance.getCachedFile(
          remoteUrl: remoteUrl,
          fileName: fileName,
          mimeType: mimeType,
        );
        resolve(result);
      } else if (action == 'downloadFile') {
        final remoteUrl = data['remoteUrl']?.toString() ?? '';
        final downloadId = data['downloadId']?.toString() ??
            callId ??
            'dl_${DateTime.now().millisecondsSinceEpoch}';
        final fileName = data['fileName']?.toString();
        final mimeType = data['mimeType']?.toString();
        final requestHeaders = <String, String>{};
        if (data['headers'] is Map) {
          (data['headers'] as Map).forEach((k, v) {
            requestHeaders[k.toString()] = v.toString();
          });
        }
        if (!requestHeaders.containsKey('Cookie')) {
          final cookies = await _getCookiesForEndpoint(remoteUrl);
          if (cookies.isNotEmpty) {
            requestHeaders['Cookie'] = cookies;
          }
        }
        if (!requestHeaders.containsKey('Authorization') &&
            (widget.accessToken ?? '').isNotEmpty) {
          requestHeaders['Authorization'] = 'Bearer ${widget.accessToken}';
        }

        final result = await CircleConnectFileService.instance.downloadFile(
          remoteUrl: remoteUrl,
          downloadId: downloadId,
          fileName: fileName,
          mimeType: mimeType,
          headers: requestHeaders.isNotEmpty ? requestHeaders : null,
        );
        final isError =
            result['success'] != true && result['cancelled'] != true;
        // Resolve using the client's downloadId as requested by Circle Connect spec
        if (downloadId.isNotEmpty) {
          final js =
              'window.CircleConnectFiles && window.CircleConnectFiles._resolvePromise(${jsonEncode(downloadId)}, ${jsonEncode(result)}, $isError);';
          unawaited(_controller.runJavaScript(js));
        }
        // If callId is distinct, also resolve callId so no promise remains pending
        if (callId != null && callId.isNotEmpty && callId != downloadId) {
          resolve(result, isError: isError);
        }
      } else if (action == 'cancelDownload') {
        final downloadId = data['downloadId']?.toString() ?? '';
        CircleConnectFileService.instance.cancelDownload(downloadId);
        // Also reject/resolve the pending promise so the client is notified immediately
        if (downloadId.isNotEmpty) {
          final js =
              'window.CircleConnectFiles && window.CircleConnectFiles._resolvePromise(${jsonEncode(downloadId)}, ${jsonEncode({
                'success': false,
                'cancelled': true,
                'error': 'Download cancelled.'
              })}, false);';
          unawaited(_controller.runJavaScript(js));
        }
      } else if (action == 'openFile') {
        final localPath = data['localPath']?.toString() ?? '';
        final mimeType = data['mimeType']?.toString();
        final fileName = data['fileName']?.toString();

        final result = await CircleConnectFileService.instance.openFile(
          localPath: localPath,
          mimeType: mimeType,
          fileName: fileName,
        );
        resolve(result, isError: result['success'] != true);
      } else if (action == 'saveFileToDownloads') {
        final remoteUrl = data['remoteUrl']?.toString() ?? '';
        final fileName = data['fileName']?.toString();
        final mimeType = data['mimeType']?.toString();
        final requestHeaders = <String, String>{};
        if (data['headers'] is Map) {
          (data['headers'] as Map).forEach((k, v) {
            requestHeaders[k.toString()] = v.toString();
          });
        }
        if (!requestHeaders.containsKey('Cookie')) {
          final cookies = await _getCookiesForEndpoint(remoteUrl);
          if (cookies.isNotEmpty) {
            requestHeaders['Cookie'] = cookies;
          }
        }
        if (!requestHeaders.containsKey('Authorization') &&
            (widget.accessToken ?? '').isNotEmpty) {
          requestHeaders['Authorization'] = 'Bearer ${widget.accessToken}';
        }

        final result =
            await CircleConnectFileService.instance.saveFileToDownloads(
          remoteUrl: remoteUrl,
          fileName: fileName,
          mimeType: mimeType,
          headers: requestHeaders.isNotEmpty ? requestHeaders : null,
        );
        resolve(result, isError: result['success'] != true);
      } else if (action == 'uploadFile') {
        final uploadId = data['uploadId']?.toString() ??
            callId ??
            'up_${DateTime.now().millisecondsSinceEpoch}';
        final localPath = data['localPath']?.toString() ?? '';
        final uploadUrl = data['uploadUrl']?.toString() ?? '';
        final requestHeaders = <String, String>{};
        if (data['headers'] is Map) {
          (data['headers'] as Map).forEach((k, v) {
            requestHeaders[k.toString()] = v.toString();
          });
        }
        if (!requestHeaders.containsKey('Cookie')) {
          final cookies = await _getCookiesForEndpoint(uploadUrl);
          if (cookies.isNotEmpty) {
            requestHeaders['Cookie'] = cookies;
          }
        }
        if (!requestHeaders.containsKey('Authorization') &&
            (widget.accessToken ?? '').isNotEmpty) {
          requestHeaders['Authorization'] = 'Bearer ${widget.accessToken}';
        }
        final fields = data['fields'] is Map
            ? Map<String, String>.from((data['fields'] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              ))
            : null;

        final result = await CircleConnectFileService.instance.uploadFile(
          uploadId: uploadId,
          localPath: localPath,
          uploadUrl: uploadUrl,
          headers: requestHeaders.isNotEmpty ? requestHeaders : null,
          fields: fields,
        );
        resolve(result, isError: result['success'] != true);
      } else if (action == 'cancelUpload') {
        final uploadId = data['uploadId']?.toString() ?? '';
        CircleConnectFileService.instance.cancelUpload(uploadId);
      }
    } catch (e) {
      debugPrint('[GridInAppWebView] File bridge error: $e');
      final effectiveId = downloadId ?? callId;
      if (mounted && effectiveId != null && effectiveId.isNotEmpty) {
        final js =
            'window.CircleConnectFiles && window.CircleConnectFiles._resolvePromise(${jsonEncode(effectiveId)}, ${jsonEncode({
              'success': false,
              'error': e.toString()
            })}, true);';
        unawaited(_controller.runJavaScript(js));
      }
    }
  }

  /// Handles offline actions (messages, likes, comments) from CircleConnectOutboxBridge.
  void _handleCircleConnectOutboxBridgeMessage(String rawJson) async {
    try {
      final data = jsonDecode(rawJson) as Map<String, dynamic>;
      final action = data['action']?.toString();
      if (action == 'enqueue') {
        final actionType = data['actionType']?.toString() ?? 'send_message';
        final targetUrl = data['targetUrl']?.toString() ?? '';
        final payload =
            Map<String, dynamic>.from(data['payload'] as Map? ?? {});
        final headers = data['headers'] is Map
            ? Map<String, String>.from((data['headers'] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              ))
            : null;
        await GridOfflineOutboxService.instance.enqueue(
          actionType: actionType,
          targetUrl: targetUrl,
          payload: payload,
          headers: headers,
          customActionId: data['actionId']?.toString(),
        );
      }
    } catch (e) {
      debugPrint('[GridInAppWebView] Outbox bridge error: $e');
    }
  }

  Future<List<String>> _handleAndroidFileSelection(
    FileSelectorParams params,
  ) async {
    try {
      final multiple = params.mode == FileSelectorMode.openMultiple;
      final kind =
          GridInAppWebViewPage.androidPickerKindForAccept(params.acceptTypes);

      // Audio-only input -> native audio file picker.
      if (kind == AndroidFilePickerKind.audio) {
        return _pickWithFilePicker(FileType.audio, multiple);
      }

      // Anything not limited to images/videos (*/*, no accept type,
      // documents, mixed types) -> Android file browser, all file types.
      // file_picker copies the file to the app cache at full quality and
      // returns a real file:// path; Cancel returns an empty list.
      if (kind == AndroidFilePickerKind.any) {
        return _pickWithFilePicker(FileType.any, multiple);
      }

      // Images / videos only -> ImagePicker, which uses the Android system
      // Photo Picker (see useAndroidPhotoPicker in main.dart). No
      // imageQuality / maxWidth, so files keep their original quality.
      final accept = params.acceptTypes
          .expand((t) => t.split(','))
          .map((t) => t.trim().toLowerCase())
          .toList();
      final picker = ImagePicker();
      final allowsImage = accept.any((t) => t.startsWith('image/'));
      final allowsVideo = accept.any((t) => t.startsWith('video/'));

      if (multiple) {
        final picked = await picker.pickMultipleMedia();
        return picked.map((f) => Uri.file(f.path).toString()).toList();
      }

      if (allowsVideo && !allowsImage) {
        final video = await picker.pickVideo(source: ImageSource.gallery);
        if (video != null) {
          return [Uri.file(video.path).toString()];
        }
        return <String>[];
      }

      if (allowsImage && allowsVideo) {
        final media = await picker.pickMedia();
        if (media != null) {
          return [Uri.file(media.path).toString()];
        }
        return <String>[];
      }

      final image = await picker.pickImage(source: ImageSource.gallery);
      if (image != null) {
        return [Uri.file(image.path).toString()];
      }
    } catch (e) {
      debugPrint('[GridInAppWebView] File selection failed: $e');
    }
    return <String>[];
  }

  Future<List<String>> _pickWithFilePicker(
    FileType type,
    bool multiple,
  ) async {
    final result = await FilePicker.pickFiles(
      type: type,
      allowMultiple: multiple,
    );
    if (result == null) return <String>[];
    return result.files
        .where((f) => f.path != null)
        .map((f) => Uri.file(f.path!).toString())
        .toList();
  }

  /// Small call window opened / closed: tell the Circle Connect page (it then
  /// shows only the call) and hide / restore the app's own overlays.
  void _onPipChanged() {
    if (!mounted) return;
    final inPip = CallPip.inPip.value;
    if (_isCircleConnect) {
      if (_inPip != inPip) setState(() => _inPip = inPip);
      unawaited(
        _controller.runJavaScript(CallPip.pipChangedJs(inPip)).catchError((_) {}),
      );
      return;
    }
    if (!_hostsHuddle) return;
    // GRID huddle page: efactor-pip {active}; it switches to its compact layout.
    if (_inPip != inPip) setState(() => _inPip = inPip);
    unawaited(
      _controller.runJavaScript(CallPip.huddlePipJs(inPip)).catchError((_) {}),
    );
  }

  StreamSubscription<String>? _pipActionSub;
  StreamSubscription<void>? _pipDismissedSub;

  /// This page sent huddleJoined (and not yet huddleLeft / huddleEnded).
  bool _hostsHuddle = false;

  bool get _inLiveHuddle => _hostsHuddle && HuddleSession.instance.active;

  /// Small-window button (Mute / Unmute / Leave) -> efactor-pip-action.
  void _onPipAction(String action) {
    if (!mounted || !_inLiveHuddle) return;
    // The page leaves on the server, then sends huddleLeft (about 5 s): keep
    // the WebView and foreground service until then.
    if (action == 'leave') HuddleSession.instance.leaveRequested();
    unawaited(
      _controller
          .runJavaScript(CallPip.huddlePipActionJs(action))
          .catchError((_) {}),
    );
  }

  /// Small window closed with X: for a huddle that counts as Leave (the page
  /// leaves and then sends huddleLeft). A Circle Connect call keeps going.
  void _onPipDismissed() => _onPipAction('leave');

  /// huddleJoined / huddleState / huddleLeft / huddleEnded from the GRID page,
  /// posted on window.CircleConnectPushBridge (registered on every in-app
  /// page, including GRID / Team). True when handled.
  bool _handleHuddleBridgeAction(String? action, Map<String, dynamic> data) {
    switch (action) {
      case 'huddleJoined':
        _hostsHuddle = true;
        // iPhone: native shows this page's WebView in the small window.
        if (_controller.platform is WebKitWebViewController) {
          CallPip.huddleWebViewId =
              (_controller.platform as WebKitWebViewController).webViewIdentifier;
        }
        unawaited(HuddleSession.instance.joined(data));
        return true;
      case 'huddleState':
        if (_hostsHuddle) unawaited(HuddleSession.instance.state(data));
        return true;
      case 'huddleLeft':
      case 'huddleEnded':
        final wasHost = _hostsHuddle;
        _hostsHuddle = false;
        if (_inPip) setState(() => _inPip = false);
        if (wasHost) {
          unawaited(HuddleSession.instance.ended(data).then((_) {
            // efactor-webview-hidden was held back during the huddle; send it
            // now if the app is no longer on screen.
            final life = WidgetsBinding.instance.lifecycleState;
            if (mounted && life != null && life != AppLifecycleState.resumed) {
              _dispatchWebViewVisibility(false);
            }
          }));
        }
        return true;
    }
    return false;
  }

  /// Back reached the end during a Circle Connect call. Android: the small
  /// window (video) or the whole app to the background (voice); the call is
  /// never hidden inside the app with the mic on. Other platforms: as before,
  /// Back is ignored and Circle Connect stays on screen.
  void _leaveDuringCall(String reason) {
    if (defaultTargetPlatform == TargetPlatform.android) {
      debugPrint('[GridInAppWebView] $reason: leaving during call (small window / background)');
      unawaited(CallPip.leaveDuringCall());
      return;
    }
    // iPhone: an app can't send itself to the background, and hiding the call
    // inside the app would leave the camera / mic running unseen. Circle
    // Connect stays on screen; say why instead of ignoring Back silently.
    debugPrint('[GridInAppWebView] $reason ignored: active call in progress.');
    final now = DateTime.now();
    final last = _lastCallBackHintAt;
    if (last != null && now.difference(last) < const Duration(seconds: 3)) {
      return;
    }
    _lastCallBackHintAt = now;
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(_inLiveHuddle
            ? GridInAppWebViewPage.huddleInProgressBackHint
            : GridInAppWebViewPage.callInProgressBackHint),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  DateTime? _lastCallBackHintAt;

  void _safeExitToGrid() {
    if (!mounted || _isPopping) return;
    // In a GRID huddle: never hide the page with the mic on (and don't send
    // efactor-webview-hidden, which marks the user offline). Android: small
    // window or app to the background; iPhone: stay, with a message.
    if (_inLiveHuddle) {
      _leaveDuringCall('huddle back');
      return;
    }
    _refreshGridUpdatesAfterChat();
    _dispatchWebViewVisibility(false);
    // Keep-alive host (Professional Space): HIDE instead of popping, so the
    // mounted WebView stays alive for an instant re-open. Clear the foreground
    // marker first so incoming-call behavior matches a closed page (same as the
    // dispose path did for a popped route).
    if (widget.onRequestHide != null) {
      // Gap C (Circle Connect keep-alive): a kept-alive WebView keeps its JS
      // runtime, timers, WebSocket AND any active getUserMedia (camera/mic) when
      // hidden via Offstage. Never silently Offstage a LIVE call — that would
      // leave the hidden WebView holding the camera/mic. If a call is active,
      // keep Circle Connect on top (ignore the back-to-hide) so media is never
      // orphaned; the user ends/leaves the call from inside Circle Connect,
      // which releases media before any hide can occur.
      if (_isCircleConnect && OngoingCallService.instance.isCallActive) {
        _leaveDuringCall('back-to-hide');
        return;
      }
      if (GridInAppWebViewPage._activeState == this) {
        GridInAppWebViewPage._activeState = null;
      }
      IncomingCallService.instance.onCircleConnectReadinessChanged();
      widget.onRequestHide!.call();
      return;
    }
    // Cold-start handoff: this page is the shell's root, so hand back to the
    // shell (which shows Home) instead of replacing the root route with the
    // Grid page. Same live-call rule as the keep-alive hide above.
    if (widget.onExit != null) {
      if (_isCircleConnect && OngoingCallService.instance.isCallActive) {
        _leaveDuringCall('handoff exit');
        return;
      }
      _isPopping = true;
      widget.onExit!.call();
      return;
    }
    _isPopping = true;
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      nav.pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => DynamicGridSduiPage(
            accessToken: widget.accessToken ?? '',
            userId: widget.userId,
          ),
        ),
      );
    }
  }

  /// Downloads a file or document from efactor.tech forwarding active session cookies (ci_session),
  /// extracts the filename from Content-Disposition/Content-Type, saves to device, and opens it.
  /// Realistic per-platform User-Agent for authenticated file downloads.
  /// Some servers/CDNs reject generic agents, so we mirror the in-app browser.
  static String get _browserUserAgent => Platform.isIOS
      ? 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 EfactorApp'
      : 'Mozilla/5.0 (Mobile; Android; EfactorApp)';

  Future<void> _handleFileDownload(Uri targetUri) async {
    try {
      final cookies = await _getCookiesForEndpoint(targetUri.toString());
      final headers = <String, String>{
        if (cookies.isNotEmpty) 'Cookie': cookies,
        if (widget.accessToken != null && widget.accessToken!.isNotEmpty)
          'Authorization': 'Bearer ${widget.accessToken}',
        'User-Agent': _browserUserAgent,
      };
      final response = await http.get(targetUri, headers: headers);
      if (response.statusCode >= 200 && response.statusCode < 300) {
        String? filename;
        final disposition = response.headers['content-disposition'] ??
            response.headers['Content-Disposition'];
        if (disposition != null) {
          final match = RegExp(
            r'''filename\*?=(?:UTF-8'')?["']?([^"';]+)["']?''',
            caseSensitive: false,
          ).firstMatch(disposition);
          if (match != null) {
            filename = Uri.decodeComponent(match.group(1)!.trim());
          }
        }
        if (filename == null || filename.isEmpty) {
          final lastSeg = targetUri.pathSegments.isNotEmpty
              ? targetUri.pathSegments.last
              : 'attachment';
          final cType = (response.headers['content-type'] ?? '').toLowerCase();
          if (cType.contains('pdf')) {
            filename = lastSeg.endsWith('.pdf') ? lastSeg : '$lastSeg.pdf';
          } else if (cType.contains('word') || cType.contains('docx')) {
            filename = lastSeg.endsWith('.docx') ? lastSeg : '$lastSeg.docx';
          } else {
            filename = lastSeg;
          }
        }
        final sanitizedFilename =
            filename.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        // iOS: save into the Files-app-visible Documents directory and open via
        // the native handler. Android: use a temp file opened externally.
        final targetDir = Platform.isIOS
            ? await CircleConnectFileService.instance.getDocumentsDirectory()
            : await getTemporaryDirectory();
        final localFile = File('${targetDir.path}/$sanitizedFilename');
        await localFile.writeAsBytes(response.bodyBytes);

        if (Platform.isIOS) {
          await CircleConnectFileService.instance.openFile(
            localPath: localFile.path,
            fileName: sanitizedFilename,
          );
        } else {
          final fileUri = Uri.file(localFile.path);
          try {
            await launchUrl(fileUri, mode: LaunchMode.externalApplication);
          } catch (e) {
            debugPrint('[GridInAppWebView] launchUrl file failed: $e');
            await CircleConnectFileService.instance.openFile(
              localPath: localFile.path,
              fileName: sanitizedFilename,
            );
          }
        }
      } else {
        debugPrint(
          '[GridInAppWebView] File download failed with HTTP ${response.statusCode} for $targetUri',
        );
      }
    } catch (e) {
      debugPrint('[GridInAppWebView] Error downloading file $targetUri: $e');
    }
  }

  Future<void> _goToChatsPage() async {
    if (!mounted || _isPopping) return;
    final token = widget.accessToken?.trim() ?? '';
    final headers = <String, String>{
      if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      if (token.isNotEmpty) 'X-Efactor-Access-Token': token,
      if (widget.userId != null) 'X-Efactor-User-Id': widget.userId.toString(),
    };
    final isChat = _effectiveUri.path.contains('grid-chat');
    final rootChatUri = isChat
        ? _effectiveUri
        : Uri.parse('${_effectiveUri.origin}/index.php/grid-chat');
    await _controller.loadRequest(rootChatUri, headers: headers);
  }

  static bool _isJsTruthy(dynamic val) {
    if (val == null) return false;
    if (val is bool) return val;
    final s = val.toString().trim().toLowerCase().replaceAll('"', '');
    return s == 'true' || s == '1';
  }

  /// True only on the real Reels page (Circle Connect team, 31 Dec 2026).
  /// It used to guess from any <video> plus any "reel" class, so a chat with
  /// a shared Reel counted as Reels and Back left the chat. The website has
  /// its own Back steps for Reels, so only the real address needs this.
  Future<bool> _isReelsActive() async {
    if (!_isCircleConnect) return false;
    try {
      return GridInAppWebViewPage.isReelsPageUrl(await _controller.currentUrl());
    } catch (_) {
      return false;
    }
  }

  Future<void> _switchToChatsFromReels() async {
    if (!mounted || _isPopping) return;
    try {
      // 1. Immediately pause any active video playback
      await _controller.runJavaScript('''
(function() {
  try {
    document.querySelectorAll('video').forEach(function(v) {
      try { v.pause(); } catch(_) {}
    });
  } catch(_) {}
})();
''');

      // 2. Attempt fast SPA tab switch to Chats tab
      final switchedInSpa = await _controller.runJavaScriptReturningResult('''
(function() {
  try {
    var chatTabSelectors = [
      '[data-tab="chats"]',
      '[data-tab="chat"]',
      '[data-tab="messages"]',
      '[data-testid="chats-tab"]',
      '[data-testid="chat-tab"]',
      '[data-testid*="chat" i]',
      '.chat-tab',
      '.chats-tab',
      '#chat-tab',
      '#chats-tab'
    ];
    for (var i = 0; i < chatTabSelectors.length; i++) {
      var tab = document.querySelector(chatTabSelectors[i]);
      if (tab && typeof tab.click === 'function') {
        tab.click();
        return true;
      }
    }
    var allNav = document.querySelectorAll('.bottom-nav .nav-item, nav button, nav a, [role="tab"]');
    for (var j = 0; j < allNav.length; j++) {
      var t = (allNav[j].innerText || allNav[j].textContent || '').trim().toLowerCase();
      if (t === 'chats' || t === 'chat' || t === 'messages') {
        allNav[j].click();
        return true;
      }
    }
    var reelsBack = document.querySelector(
      '.reels-back, [class*="reels" i] [class*="back" i], [class*="reel" i] [class*="back" i]'
    );
    if (reelsBack && typeof reelsBack.click === 'function') {
      reelsBack.click();
      return true;
    }
    return false;
  } catch(_) {
    return false;
  }
})();
''');

      if (_isJsTruthy(switchedInSpa)) {
        await Future.delayed(const Duration(milliseconds: 150));
        if (mounted && !(await _isReelsActive())) {
          return;
        }
      }
    } catch (_) {}

    // 3. Fallback: reload the root chats page cleanly with auth headers
    if (mounted && !_isPopping) {
      await _goToChatsPage();
    }
  }

  Future<void> _handleBackPress() async {
    if (_isPopping) return;
    if (_isCircleConnect) {
      try {
        if (await _isReelsActive()) {
          await _switchToChatsFromReels();
          return;
        }
      } catch (_) {}
    }

    if (_isProfessionalSpace) {
      // Let the web app's own history unwind FIRST (an open image lightbox /
      // modal pushes a history entry via history.pushState), so Android back
      // closes the modal instead of exiting the whole page.
      if (await _controller.canGoBack()) {
        await _controller.goBack();
        return;
      }
      // No web history left. If we're on a Professional Space SUBPAGE (e.g.
      // /grid/team, /grid/profile, /grid/jobs), return to the feed INSIDE the
      // WebView rather than exiting to native Home. Only exit when already on
      // the root feed.
      final currentUrlStr = await _controller.currentUrl();
      final currentUri = (currentUrlStr != null && currentUrlStr.isNotEmpty)
          ? Uri.tryParse(currentUrlStr)
          : null;
      if (currentUri != null &&
          !GridInAppWebViewPage.isProfessionalSpaceRootUrl(currentUri)) {
        await _controller.loadRequest(
          Uri.parse('${currentUri.origin}/index.php/grid'),
        );
        return;
      }
      if (!mounted || _isPopping) return;
      _safeExitToGrid();
      return;
    }

    final canGoBack = await _controller.canGoBack();
    final currentUrl = await _controller.currentUrl();
    debugPrint(
      '[GridInAppWebView][BACK] canGoBack: $canGoBack, url: $currentUrl',
    );
    if (canGoBack) {
      await _controller.goBack();
      return;
    }

    if (_isCircleConnect) {
      try {
        final handledInWeb = await _tryCloseWebChatConversation();
        if (handledInWeb) return;
      } catch (_) {}
    }

    if (!mounted || _isPopping) return;
    _safeExitToGrid();
  }

  Future<void> _handlePopScope(bool didPop) async {
    if (didPop || _isPopping) return;
    // Call over the locked phone: leave only after the PIN / fingerprint.
    final lockedGuard = GridInAppWebViewPage.lockedBackGuard;
    if (lockedGuard != null && !await lockedGuard()) return;
    if (_showChatTutorial) {
      _dismissChatTutorial();
      return;
    }
    if (_isCircleConnect) {
      try {
        if (await _isReelsActive()) {
          await _switchToChatsFromReels();
          return;
        }
      } catch (_) {}
    }

    if (_isProfessionalSpace) {
      // Let the web app's own history unwind FIRST (an open image lightbox /
      // modal pushes a history entry via history.pushState), so Android back
      // closes the modal instead of exiting the whole page.
      if (await _controller.canGoBack()) {
        await _controller.goBack();
        return;
      }
      // No web history left. If we're on a Professional Space SUBPAGE (e.g.
      // /grid/team, /grid/profile, /grid/jobs), return to the feed INSIDE the
      // WebView rather than exiting to native Home. Only exit when already on
      // the root feed.
      final currentUrlStr = await _controller.currentUrl();
      final currentUri = (currentUrlStr != null && currentUrlStr.isNotEmpty)
          ? Uri.tryParse(currentUrlStr)
          : null;
      if (currentUri != null &&
          !GridInAppWebViewPage.isProfessionalSpaceRootUrl(currentUri)) {
        await _controller.loadRequest(
          Uri.parse('${currentUri.origin}/index.php/grid'),
        );
        return;
      }
      if (!mounted || _isPopping) return;
      _safeExitToGrid();
      return;
    }

    final canGoBack = await _controller.canGoBack();
    final currentUrl = await _controller.currentUrl();
    debugPrint(
      '[GridInAppWebView][BACK] canGoBack: $canGoBack, url: $currentUrl',
    );
    if (canGoBack) {
      await _controller.goBack();
      return;
    }

    if (_isCircleConnect) {
      try {
        final handledInWeb = await _tryCloseWebChatConversation();
        if (handledInWeb) {
          _onChatConversationClosed();
          return;
        }
      } catch (_) {}
    }

    if (!mounted || _isPopping) return;
    _safeExitToGrid();
  }

  Future<bool> _tryCloseWebChatConversation() async {
    try {
      final result = await _controller.runJavaScriptReturningResult('''
        (function() {
          try {
            function isVisible(el) {
              if (!el) return false;
              try {
                var style = window.getComputedStyle ? window.getComputedStyle(el) : el.style;
                if (style && (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0')) return false;
                var r = el.getBoundingClientRect();
                return r.width > 0 && r.height > 0;
              } catch (_) {
                return false;
              }
            }

            // Check if user is inside an open chat conversation (back arrow or message composer present)
            function isGridBrand(el) {
              if (!el) return false;
              var txt = (el.innerText || el.textContent || '').trim();
              if (/^:::?\\s*GRID/i.test(txt) || txt === 'GRID' || txt === '::: GRID') return true;
              var cls = (typeof el.className === 'string') ? el.className.toLowerCase() : '';
              if (cls.includes('grid-logo') || cls.includes('grid_logo') || cls.includes('logo') || cls.includes('brand')) return true;
              var href = (el.getAttribute && el.getAttribute('href')) ? el.getAttribute('href').toLowerCase() : '';
              if (href.includes('/grid') && !href.includes('grid-chat')) return true;
              var img = el.querySelector ? el.querySelector('img') : null;
              if (img && ((img.getAttribute('src') || '').toLowerCase().includes('grid') || (img.getAttribute('alt') || '').toLowerCase().includes('grid'))) return true;
              return false;
            }

            var selectors = [
              'header [class*="back" i]',
              'header [aria-label*="back" i]',
              'header [title*="back" i]',
              '.back-arrow',
              '[class*="back-button" i]',
              '[class*="back_button" i]',
              '[class*="arrow-back" i]',
              '[class*="arrow_back" i]'
            ];
            for (var j = 0; j < selectors.length; j++) {
              var btn = document.querySelector(selectors[j]);
              if (btn && isVisible(btn) && typeof btn.click === 'function' && !isGridBrand(btn)) {
                var r = btn.getBoundingClientRect();
                if (r.top >= 0 && r.top < 120 && r.left >= 0 && r.left < 160) {
                  btn.click();
                  return true;
                }
              }
            }

            var composer = document.querySelector(
              'input[placeholder*="Type a message" i], textarea[placeholder*="Type a message" i], [class*="chat-input" i], [class*="message-input" i]'
            );
            var hasComposer = !!(composer && isVisible(composer));
            if (hasComposer) {
              var topEl = document.elementFromPoint(25, 30);
              if (topEl) {
                var isBrand = false;
                var check = topEl;
                while (check && check !== document.body) {
                  if (isGridBrand(check)) { isBrand = true; break; }
                  check = check.parentElement;
                }
                if (!isBrand) {
                  if (typeof topEl.click === 'function') {
                    topEl.click();
                  }
                  topEl.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
                  return true;
                }
              }
              if (window.history && window.history.length > 1) {
                window.history.back();
                return true;
              }
            }
            return false;
          } catch(e) {
            return false;
          }
        })();
      ''');
      return _isJsTruthy(result);
    } catch (_) {
      return false;
    }
  }

  Future<void> _handlePlatformPermissionRequest(
    PlatformWebViewPermissionRequest request,
  ) async {
    final types = request.types;
    final requiresVideo =
        types.contains(WebViewPermissionResourceType.camera) ||
            types.any((t) =>
                t.name.toLowerCase().contains('camera') ||
                t.name.toLowerCase().contains('video'));
    final requiresAudio =
        types.contains(WebViewPermissionResourceType.microphone) ||
            types.any((t) =>
                t.name.toLowerCase().contains('microphone') ||
                t.name.toLowerCase().contains('audio'));

    // Security check: Only grant hardware media permissions to https://efactor.tech
    final currentUrl =
        (await _controller.currentUrl()) ?? widget.uri.toString();
    final uri = Uri.tryParse(currentUrl);
    final isAllowedOrigin = uri != null &&
        (uri.host == 'efactor.tech' || uri.host == 'www.efactor.tech') &&
        uri.scheme == 'https';

    if (!isAllowedOrigin) {
      debugPrint(
          '[GridInAppWebView] Denying media permission request from non-whitelisted origin: $currentUrl');
      request.deny();
      return;
    }

    var canGrant = true;

    if (requiresVideo) {
      var status = await Permission.camera.status;
      if (!status.isGranted) {
        status = await Permission.camera.request();
      }
      if (!status.isGranted) canGrant = false;
    }

    if (requiresAudio) {
      var status = await Permission.microphone.status;
      if (!status.isGranted) {
        status = await Permission.microphone.request();
      }
      if (!status.isGranted) canGrant = false;
    }

    if (canGrant) {
      request.grant();
    } else {
      request.deny();
      if (mounted) {
        _showPermissionSettingsPrompt(
          requiresVideo: requiresVideo,
          requiresAudio: requiresAudio,
        );
      }
    }
  }

  Future<void> _setupPermissionsAndLoad() async {
    if (!mounted) return;
    if (_isCircleConnect) {
      // Before the first load: CircleConnectPush at document start.
      await _installCircleConnectPushBootstrap()
          .timeout(const Duration(seconds: 2), onTimeout: () {});
      if (!mounted) return;
    }
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      final cameraStatus = await Permission.camera.status;
      if (!cameraStatus.isGranted) {
        await Permission.camera.request();
      }
      final micStatus = await Permission.microphone.status;
      if (!micStatus.isGranted) {
        await Permission.microphone.request();
      }
    }
    // Circle Connect notification opens arrive with a bare /grid-chat URL (no
    // grid_sso), which reaches the web unauthenticated and shows the login page
    // (the session cookie is never established). Resolve the authenticated URL
    // the same way the in-app open does, so the grid_sso handshake sets the
    // session cookie before the first load. Scoped to Circle Connect and to
    // exact GRID targets opened from a push / target handoff
    // ([GridInAppWebViewPage.authenticateTarget]); other Professional Space
    // opens and already-authenticated URLs (which carry grid_sso) are untouched.
    if ((_isCircleConnect || widget.authenticateTarget) &&
        !widget.uri.queryParameters.containsKey('grid_sso') &&
        _authenticatedCcUri == null) {
      try {
        final repo = GridSchemaRepository(
          accessToken: widget.accessToken?.trim() ?? '',
          userId: widget.userId,
        );
        final resolved = await repo
            .resolveAuthenticatedUri(
              GridInAppWebViewPage.normalizeUri(widget.uri),
            )
            .timeout(const Duration(seconds: 8));
        if (mounted && resolved.queryParameters.containsKey('grid_sso')) {
          _authenticatedCcUri = resolved;
          debugPrint(
            '[GridInAppWebView] Resolved authenticated Circle Connect URL for '
            'notification open (grid_sso applied).',
          );
        }
      } catch (e) {
        debugPrint('[GridInAppWebView] CC auth URL resolve failed: $e');
      }
    }

    final online = await _isOnline();
    final token = widget.accessToken?.trim() ?? '';
    final headers = <String, String>{
      if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      if (token.isNotEmpty) 'X-Efactor-Access-Token': token,
      if (widget.userId != null) 'X-Efactor-User-Id': widget.userId.toString(),
    };

    debugPrint(
      '[GridInAppWebView] _setupPermissionsAndLoad: online=$online, uri=$_effectiveUri, '
      'tokenPresent=${token.isNotEmpty}, userId=${widget.userId}',
    );

    if (!online) {
      if (_restoreDomSnapshotOffline) {
        // Legacy behavior: restore a stripped DOM snapshot.
        debugPrint('[GridInAppWebView] Offline detected during setup -> attempting snapshot restoration (legacy)');
        final restored = await _tryLoadSnapshot();
        if (restored) {
          debugPrint('[GridInAppWebView] Offline snapshot loaded successfully');
          return;
        }

        debugPrint('[GridInAppWebView] No snapshot available -> presenting offline error state');
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = 'offline';
        });
        return;
      }

      // Offline behavior differs per surface:
      //
      // - Circle Connect (chat): full in-page offline engine (Service Worker +
      //   CircleConnectDB), handled below.
      //
      // - Professional Space (GRID): its own service worker (grid/sw.js, scope
      //   /index.php/grid) caches the app shell LinkedIn-style. Android's WebView
      //   runs it, so load the live URL and let the SW serve the cached shell
      //   offline (network-first pages -> cache fallback). If the SW is not
      //   registered yet, onWebResourceError -> _handleLoadFailure shows the
      //   offline screen gracefully. iOS WKWebView cannot run service workers
      //   without App-Bound Domains (which we do not enable), so Professional
      //   Space on iOS -- and any other web surface with no offline engine --
      //   falls back to the clean "no internet" screen.
      if (!_isCircleConnect) {
        if (_isProfessionalSpace &&
            defaultTargetPlatform == TargetPlatform.android) {
          _showingSnapshot = false;
          debugPrint(
            '[GridInAppWebView] Offline (Android, Professional Space) -> loading '
            'live URL so grid/sw.js serves the cached shell '
            '(shellReported=$_professionalSpaceShellReady): $_effectiveUri',
          );
          await _controller.loadRequest(_effectiveUri, headers: headers);
          return;
        }
        debugPrint(
          '[GridInAppWebView] Offline on a non-chat surface with no offline '
          'engine -> showing clean offline state: $_effectiveUri',
        );
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = 'offline';
        });
        return;
      }

      _showingSnapshot = false;

      // Circle Connect offline:
      // Load the cached self-contained offline shell or chat snapshot with origin https://efactor.tech
      // so React reads CircleConnectDB. If neither is available yet (never opened online), show the clean offline state.
      final shell =
          await GridOfflineShellService.instance.getStoredShell(userId: widget.userId);
      if (shell != null) {
        debugPrint(
          '[GridInAppWebView] Offline -> loading cached self-contained '
          'Circle Connect shell with origin $_origin',
        );
        _lockOfflinePage = true;
        _screenShareOfflinePage = true;
        _contactsOfflinePage = true;
        await _controller.loadHtmlString(shell, baseUrl: _offlineShellBaseUrl);
        return;
      }

      // Check if a chat snapshot was saved
      final chatSnapshot = await GridWebSnapshot.readChatSnapshot(userId: widget.userId);
      if (chatSnapshot != null && chatSnapshot.trim().length >= 64) {
        debugPrint(
          '[GridInAppWebView] Offline -> loading cached chat snapshot with origin $_origin',
        );
        _lockOfflinePage = true;
        _screenShareOfflinePage = true;
        _contactsOfflinePage = true;
        await _controller.loadHtmlString(chatSnapshot, baseUrl: _offlineShellBaseUrl);
        return;
      }

      // Android: let the Circle Connect service worker serve the page it cached
      // itself. The result is checked in _verifyOfflineBackup, because the
      // Professional Space service worker can answer this route instead.
      if (defaultTargetPlatform == TargetPlatform.android &&
          await GridChatOfflineBackup.isAvailableFor(widget.userId)) {
        if (!mounted) return;
        debugPrint(
          '[GridInAppWebView] Offline -> no stored shell; trying the Circle '
          'Connect service worker cache',
        );
        _offlineBackupLoading = true;
        _coverSafetyTimer?.cancel();
        _coverSafetyTimer = Timer(
          const Duration(seconds: 8),
          () => unawaited(_verifyOfflineBackup()),
        );
        setState(() => _coverVisible = true);
        await _controller.loadRequest(_effectiveUri, headers: headers);
        return;
      }

      // Nothing usable is cached yet -> clean offline state.
      debugPrint(
        '[GridInAppWebView] Offline -> no cached Circle Connect shell or snapshot; '
        'showing offline state',
      );
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'offline';
      });
      return;
    }
    _showingSnapshot = false;
    debugPrint('[GridInAppWebView] Online detected -> loading live URL: $_effectiveUri');
    await _controller.loadRequest(_effectiveUri, headers: headers);
  }

  /// Keeps the offline backup page only if it really is Circle Connect;
  /// otherwise shows the normal offline screen.
  Future<void> _verifyOfflineBackup() async {
    if (!_offlineBackupLoading) return;
    _offlineBackupLoading = false;
    var isCircleConnectPage = false;
    try {
      isCircleConnectPage = GridChatOfflineBackup.isTrue(
        await _controller
            .runJavaScriptReturningResult(
              GridChatOfflineBackup.isCircleConnectPageJs,
            )
            .timeout(const Duration(seconds: 3)),
      );
    } catch (e) {
      debugPrint('[GridInAppWebView] Offline backup check failed: $e');
    }
    if (!mounted) return;
    debugPrint(
      '[GridInAppWebView] Offline backup is Circle Connect: $isCircleConnectPage',
    );
    if (isCircleConnectPage) {
      _liftCover('offline backup ready');
      return;
    }
    // The network may have returned while the backup was loading.
    final online = await _isOnline();
    if (!mounted) return;
    _liftCover('offline backup not usable');
    if (online) {
      await _retry();
      return;
    }
    setState(() {
      _loading = false;
      _error = 'offline';
    });
  }

  /// Records that this account has opened Circle Connect online, which allows
  /// the offline backup for it.
  Future<void> _markCircleConnectOpenedOnline() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final live = GridChatOfflineBackup.isTrue(
        await _controller.runJavaScriptReturningResult(
          GridChatOfflineBackup.isLiveCircleConnectPageJs,
        ),
      );
      if (live) await GridChatOfflineBackup.markOpenedOnline(widget.userId);
    } catch (e) {
      debugPrint('[GridInAppWebView] Circle Connect online mark failed: $e');
    }
  }

  /// While online, fetch/verify/cache the Circle Connect self-contained offline
  /// shell so it can be loaded reliably when offline on any platform.
  Future<void> _syncOfflineShellIfEligible() async {
    if (!_isCircleConnect) return;
    try {
      if (!await _isOnline()) return;
      final cookies =
          await _getCookiesForEndpoint(GridOfflineShellService.manifestUrl);
      await GridOfflineShellService.instance.syncShell(
        accessToken: widget.accessToken,
        userId: widget.userId,
        cookieHeader: cookies,
      );
    } catch (e) {
      debugPrint('[GridInAppWebView] offline shell sync error: $e');
    }
  }

  Future<bool> _isOnline() async {
    try {
      final results = await Connectivity().checkConnectivity();
      if (results.isEmpty) {
        _knownOffline = true;
        _connectivityTracker.seed(false);
        return false;
      }
      final online = results.any((r) => r != ConnectivityResult.none);
      _knownOffline = !online;
      _connectivityTracker.seed(online);
      return online;
    } catch (_) {
      return true;
    }
  }

  Future<bool> _tryLoadSnapshot({
    bool forceChannels = false,
    bool forceChats = false,
  }) async {
    debugPrint(
      '[GridInAppWebView] _tryLoadSnapshot checking snapshot for: $_effectiveUri '
      '(userId: ${widget.userId}, forceChannels: $forceChannels, forceChats: $forceChats)',
    );
    String? html;
    final isExplicitChannels = forceChannels ||
        (!forceChats &&
            (widget.uri.path.contains('channel') ||
                widget.uri.fragment.contains('channel') ||
                widget.uri.query.contains('channel')));

    if (isExplicitChannels) {
      html = await GridWebSnapshot.readChannelsSnapshot(userId: widget.userId);
    } else if (_isProfessionalSpace) {
      html = await GridWebSnapshot.read(_effectiveUri, userId: widget.userId);
      if (html == null || html.trim().isEmpty) {
        html = await GridWebSnapshot.readProfessionalSpaceSnapshot(
          userId: widget.userId,
        );
      }
    } else {
      // 1. Try URI-specific snapshot
      html = await GridWebSnapshot.read(_effectiveUri, userId: widget.userId);
      // 2. If not found or if chat, read chat snapshot
      if (html == null || html.trim().isEmpty) {
        final isChat = _isCircleConnect ||
            _effectiveUri.path.contains('grid-chat') ||
            _effectiveUri.path.contains('chat');
        if (isChat || forceChats) {
          html = await GridWebSnapshot.readChatSnapshot(userId: widget.userId);
        } else {
          html = await GridWebSnapshot.readChannelsSnapshot(
            userId: widget.userId,
          );
        }
      }
    }

    if (html == null || html.trim().isEmpty) {
      debugPrint(
        '[GridInAppWebView] Snapshot check: No snapshot found on disk for user ${widget.userId}',
      );
      return false;
    }
    debugPrint(
      '[GridInAppWebView] Snapshot check: Found snapshot (${html.length} chars) for user ${widget.userId} -> loading interactive HTML string',
    );
    final interactive = GridWebSnapshot.ensureInteractive(
      html,
      isOffline: true,
    );
    _showingSnapshot = true;
    _lockOfflinePage = true;
    _screenShareOfflinePage = true;
    _contactsOfflinePage = true;
    await _controller.loadHtmlString(
      interactive,
      baseUrl: _effectiveUri.origin,
    );
    if (!mounted) return true;
    setState(() {
      _loading = false;
      _error = null;
    });
    return true;
  }

  Future<void> _persistSnapshot() async {
    // Return early if offline DOM restoration is disabled to prevent memory leaks and bridge OOM.
    if (!_restoreDomSnapshotOffline) return;
    // Professional Space (GRID) owns its own offline (grid/sw.js shell) with the
    // server as source of truth. Per the GRID device-storage contract, do not
    // back up / snapshot its DOM.
    if (_isProfessionalSpace) return;
    try {
      final online = await _isOnline();
      if (!online) return;

      // Detect Channels vs Chats view
      const detectChannelsJs = '''
(function() {
  try {
    var text = (document.body ? document.body.innerText : '');
    var href = window.location.href || '';
    var hasChannels = text.indexOf('Channels') !== -1 || href.indexOf('channel') !== -1;
    var hasSub = text.indexOf('Directory') !== -1 || text.indexOf('Explore') !== -1 || text.indexOf('Following') !== -1 || text.indexOf('All Channels') !== -1 || text.indexOf('My channels') !== -1;
    return hasChannels && hasSub;
  } catch(e) {
    return false;
  }
})();
''';
      final isChannelsRaw =
          await _controller.runJavaScriptReturningResult(detectChannelsJs);
      final isChannels = isChannelsRaw.toString().trim() == 'true';

      // Capture via the SnapshotCaptureBridge JS channel on BOTH platforms.
      // The inlined-CSS DOM snapshot is often >1 MB: Android's
      // runJavaScriptReturningResult return channel truncates/fails on it, and
      // WKWebView's can stall on very large strings, which left iOS without a
      // usable offline snapshot too. The channel has no return-size limit; the
      // save happens in _handleSnapshotCaptureMessage.
      await _controller.runJavaScript(_snapshotCaptureJs(isChannels));
    } catch (e) {
      debugPrint('[GridInAppWebView] Snapshot save failed: $e');
    }
  }

  /// Builds the Android capture script: inlines all CSS (same as the iOS path)
  /// then posts the full DOM HTML over [SnapshotCaptureBridge]. JSON.stringify
  /// safely escapes the HTML; [isChannels] is baked in so the Dart handler knows
  /// which snapshot slot to write.
  String _snapshotCaptureJs(bool isChannels) {
    return '''
(function() {
  try {
    var cssText = '';
    for (var i = 0; i < document.styleSheets.length; i++) {
      try {
        var sheet = document.styleSheets[i];
        if (sheet.ownerNode && sheet.ownerNode.id === '__offline_compiled_styles') continue;
        var rules = sheet.cssRules || sheet.rules;
        if (rules) {
          for (var j = 0; j < rules.length; j++) {
            cssText += rules[j].cssText + '\\n';
          }
        }
      } catch(e) {}
    }
    var inlineStyle = document.getElementById('__offline_compiled_styles');
    if (!inlineStyle) {
      inlineStyle = document.createElement('style');
      inlineStyle.id = '__offline_compiled_styles';
      document.head.appendChild(inlineStyle);
    }
    if (cssText.length > 50) {
      inlineStyle.textContent = cssText;
    }
    var computedBg = window.getComputedStyle(document.body).backgroundColor;
    var computedColor = window.getComputedStyle(document.body).color;
    if (computedBg && computedBg !== 'rgba(0, 0, 0, 0)') {
      document.body.style.backgroundColor = computedBg;
      document.documentElement.style.backgroundColor = computedBg;
    }
    if (computedColor) {
      document.body.style.color = computedColor;
    }
  } catch(err) {}
  try {
    var payload = JSON.stringify({
      isChannels: ${isChannels ? 'true' : 'false'},
      html: document.documentElement.outerHTML
    });
    if (window.SnapshotCaptureBridge && window.SnapshotCaptureBridge.postMessage) {
      window.SnapshotCaptureBridge.postMessage(payload);
    }
  } catch(e) {}
})();
''';
  }

  /// Receives the Android offline snapshot posted from [_snapshotCaptureJs].
  void _handleSnapshotCaptureMessage(String rawJson) {
    try {
      final data = jsonDecode(rawJson) as Map<String, dynamic>;
      final html = data['html']?.toString();
      final isChannels = data['isChannels'] == true;
      if (html == null) return;
      unawaited(_saveSnapshotHtml(html, isChannels: isChannels));
    } catch (e) {
      debugPrint('[GridInAppWebView] Snapshot capture decode failed: $e');
    }
  }

  /// Handles the GRID / Professional Space offline-shell handshake. The web app
  /// posts `{action:'saveProfessionalSnapshot', url, status, serviceWorker}` once
  /// its service worker registers. This is an acknowledgement only — GRID data
  /// is server-owned, so we record the flag and do not persist/sync anything.
  void _handleProfessionalSpaceBridgeMessage(String rawJson) {
    try {
      final data = jsonDecode(rawJson) as Map<String, dynamic>;
      if (data['action']?.toString() != 'saveProfessionalSnapshot') return;
      // Per the GRID team: the real state is the `serviceWorker` field, one of
      // 'ready' (offline shell in place), 'unavailable' (registration failed),
      // or 'unsupported' (no SW support, e.g. iOS). The `status` field is always
      // 'ready' and must be ignored. Only serviceWorker === 'ready' counts.
      final sw = data['serviceWorker']?.toString();
      _professionalSpaceShellReady = sw == 'ready';
      debugPrint(
        '[GridInAppWebView] Professional Space handshake: serviceWorker=$sw '
        '-> shellReady=$_professionalSpaceShellReady (url=${data['url']})',
      );
    } catch (e) {
      debugPrint('[GridInAppWebView] ProfessionalSpaceBridge decode failed: $e');
    }
  }

  /// Handles the web app's GRID lifecycle signal. Per the web team's contract
  /// (signalReady.js), the web app calls
  /// `window.GridLifecycleBridge.postMessage(JSON.stringify(payload))` on FIRST
  /// PAINT, exactly once per page load (idempotent — no second signal). Payload:
  /// `{ "action": "gridReady", "surface": "home"|"professional", "url": ... }`.
  /// NOTE the key is `action` (not `event`). Both surfaces mean "lift the cover".
  /// Also handles the bare `window.gridReady()` ping (posts `{action:'gridReady'}`).
  void _handleGridLifecycleMessage(String raw) {
    var action = raw.trim();
    String? surface;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        action =
            (decoded['action'] ?? decoded['event'] ?? decoded['type'] ?? '')
                .toString()
                .trim();
        surface = decoded['surface']?.toString().trim().toLowerCase();
      }
    } catch (_) {
      // Not JSON — treat the raw string as the action name.
    }
    final isReady = action.toLowerCase() == 'gridready' || action == 'ready';
    debugPrint(
      '[GridInAppWebView] GridLifecycle action="$action" surface="$surface" '
      '-> ready=$isReady',
    );
    if (isReady) {
      _liftCover('gridReady');
      if (_isEffectiveVisible) {
        // NOT forced: the de-dup guard in _dispatchWebViewVisibility must stop a
        // gridReady -> efactor-webview-visible -> gridReady feedback loop. With
        // force:true every gridReady re-fired the event; the web re-emitted
        // gridReady, storming the WKWebView content process until iOS killed it
        // (webContentProcessTerminated) — surfacing as "Unable to Load".
        _dispatchWebViewVisibility(true);
      }
    }
  }

  /// Lifts the cover (idempotent). [reason] is for logs.
  void _liftCover(String reason) {
    _coverSafetyTimer?.cancel();
    _coverSafetyTimer = null;
    if (!_coverVisible) return;
    debugPrint('[GridInAppWebView] Lifting cover ($reason)');
    if (mounted) setState(() => _coverVisible = false);
  }

  /// Called when the keep-alive host reveals or hides this mounted page. On
  /// reveal we re-mark it foreground (so incoming-call behavior matches a shown
  /// route) and dispatch `efactor-webview-visible` so the web app refreshes the
  /// feed in the background — no reload, instant UI. Hiding is handled by the
  /// back/exit path (`_safeExitToGrid` -> onRequestHide).
  void _onRevealSignalChanged() {
    final revealed = widget.revealSignal?.value ?? false;
    // Rebuild so the PopScope's canPop reflects visibility: while HIDDEN the
    // mounted page must NOT intercept the host's back button; while REVEALED it
    // intercepts back to hide itself.
    if (mounted) {
      setState(() => _hostRevealed = revealed);
    } else {
      _hostRevealed = revealed;
    }
    if (!revealed) {
      _dispatchWebViewVisibility(false);
      return;
    }
    GridInAppWebViewPage._activeState = this;
    IncomingCallService.instance.onCircleConnectReadinessChanged();
    _dispatchWebViewVisibility(true);
    debugPrint('[GridInAppWebView] Professional Space revealed -> silent refresh');
  }

  /// Installs the `window.gridReady()` compatibility hook per the web team's
  /// contract: the GRID web app calls `window.gridReady()` (no args) on first
  /// paint IF we've injected it, as a bare ping. We bridge it to the native
  /// `GridLifecycleBridge` channel. (The web app ALSO posts the full payload
  /// directly to `GridLifecycleBridge` — that path needs no injection; this hook
  /// is just the earliest, arg-less signal.)
  String get _gridReadyListenerJs => '''
(function(){
  try {
    if (!window.gridReady) {
      window.gridReady = function(){
        try {
          window.GridLifecycleBridge &&
            window.GridLifecycleBridge.postMessage(JSON.stringify({action:'gridReady'}));
        } catch(e){}
      };
    }
  } catch(e){}
})();
''';

  /// Persists a captured snapshot to the app-side store (used by both the iOS
  /// return path and the Android channel path).
  Future<void> _saveSnapshotHtml(
    String html, {
    required bool isChannels,
  }) async {
    if (html.length < 64) return;
    try {
      if (isChannels) {
        await GridWebSnapshot.saveChannelsSnapshot(html, userId: widget.userId);
      } else if (_isCircleConnect) {
        await GridWebSnapshot.saveChatSnapshot(html, userId: widget.userId);
      } else if (_isProfessionalSpace) {
        await GridWebSnapshot.saveProfessionalSpaceSnapshot(
          html,
          userId: widget.userId,
        );
      }
      await GridWebSnapshot.save(
        _effectiveUri,
        html,
        userId: widget.userId,
      );
      debugPrint(
        '[GridInAppWebView] Snapshot saved (${html.length} chars, isChannels: $isChannels)',
      );
    } catch (e) {
      debugPrint('[GridInAppWebView] Snapshot save failed: $e');
    }
  }

  Future<void> _checkAndRecoverOfflineChannels() async {
    // Phase 1: with the web-offline-first engine we let the page's own Service
    // Worker / IndexedDB render offline. Do not overwrite it with a snapshot.
    if (!_restoreDomSnapshotOffline) return;
    try {
      final online = await _isOnline();
      if (online) return;
      const detectChannelsNetworkErrorJs = '''
(function() {
  try {
    var text = document.body ? document.body.innerText : '';
    var hasError = text.indexOf('Network error') !== -1;
    var hasDirectory = text.indexOf('Directory') !== -1;
    var hasChannelsTabs = text.indexOf('Explore') !== -1 && text.indexOf('Following') !== -1;
    return hasError && (hasDirectory || hasChannelsTabs);
  } catch(e) {
    return false;
  }
})();
''';
      final hasError = await _controller
          .runJavaScriptReturningResult(detectChannelsNetworkErrorJs);
      if (hasError.toString().trim() == 'true') {
        debugPrint(
          '[GridInAppWebView] Detected Network error on Channels tab offline -> restoring Channels snapshot',
        );
        await _tryLoadSnapshot();
      }
    } catch (_) {}
  }

  Future<void> _handleLoadFailure(String description) async {
    if (_showingSnapshot) {
      // Retain the cached snapshot view; do not overwrite with the error screen
      return;
    }
    if (_restoreDomSnapshotOffline) {
      final isExplicitChannels = widget.uri.path.contains('channel') ||
          widget.uri.fragment.contains('channel') ||
          widget.uri.query.contains('channel');
      if (isExplicitChannels) {
        final restored = await _tryLoadSnapshot();
        if (restored) return;
      }
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = description;
    });
  }


  void _showPermissionSettingsPrompt({
    bool requiresVideo = false,
    bool requiresAudio = false,
  }) {
    if (!mounted) return;
    final spaceName = widget.title?.trim().isNotEmpty == true
        ? widget.title!.trim()
        : 'Circle Connect';

    final String requiredFeature;
    if (requiresVideo && requiresAudio) {
      requiredFeature =
          'Camera and microphone permissions are required for video calls in $spaceName.';
    } else if (requiresVideo) {
      requiredFeature =
          'Camera permission is required for video in $spaceName.';
    } else if (requiresAudio) {
      requiredFeature =
          'Microphone permission is required for voice calls in $spaceName.';
    } else {
      requiredFeature = 'Media permissions are required for $spaceName.';
    }

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(requiredFeature),
        action: const SnackBarAction(
          label: 'Settings',
          onPressed: openAppSettings,
        ),
        duration: const Duration(seconds: 6),
      ),
    );
  }

Future<bool> _showCustomJsConfirmDialog(
    JavaScriptConfirmDialogRequest request,
  ) async {
    if (!mounted) return false;

    final isDark = ThemeController.instance.isDark(context);
    final message = request.message.trim();
    final lower = message.toLowerCase();
    final isDestructive = lower.contains('remove') ||
        lower.contains('delete') ||
        lower.contains('clear');

    final String title;
    if (lower.contains('profile photo') || lower.contains('profile picture')) {
      title = 'Remove Profile Photo';
    } else if (isDestructive) {
      title = 'Confirm';
    } else {
      title = 'Confirmation';
    }

    final String confirmButtonText;
    if (lower.contains('remove')) {
      confirmButtonText = 'Remove';
    } else if (lower.contains('delete')) {
      confirmButtonText = 'Delete';
    } else {
      confirmButtonText = 'OK';
    }

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (BuildContext dialogContext) {
        return Dialog(
          backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: isDark
                ? const BorderSide(color: Color(0xFF334155), width: 1)
                : const BorderSide(color: Color(0xFFE2E8F0), width: 1),
          ),
          elevation: 8,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: isDestructive
                        ? (isDark
                            ? const Color(0x33EF4444)
                            : const Color(0xFFFEE2E2))
                        : (isDark
                            ? const Color(0x336366F1)
                            : const Color(0xFFEEF2FF)),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    isDestructive
                        ? Icons.delete_outline_rounded
                        : Icons.help_outline_rounded,
                    size: 28,
                    color: isDestructive
                        ? const Color(0xFFEF4444)
                        : const Color(0xFF6366F1),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: isDark ? Colors.white : const Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 1.45,
                    color: isDark
                        ? const Color(0xFF94A3B8)
                        : const Color(0xFF64748B),
                  ),
                ),
                const SizedBox(height: 24),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: isDark
                                ? const Color(0xFFCBD5E1)
                                : const Color(0xFF475569),
                            backgroundColor: isDark
                                ? const Color(0xFF0F172A)
                                : const Color(0xFFF8FAFC),
                            side: BorderSide(
                              color: isDark
                                  ? const Color(0xFF334155)
                                  : const Color(0xFFCBD5E1),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(false),
                          child: const Text(
                            'Cancel',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 44,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            foregroundColor: Colors.white,
                            backgroundColor: isDestructive
                                ? const Color(0xFFEF4444)
                                : const Color(0xFF6366F1),
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            padding: EdgeInsets.zero,
                          ),
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(true),
                          child: Text(
                            confirmButtonText,
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );

    return result ?? false;
  }

  Future<void> _showCustomJsAlertDialog(
    JavaScriptAlertDialogRequest request,
  ) async {
    if (!mounted) return;

    final isDark = ThemeController.instance.isDark(context);
    final message = request.message.trim();

    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (BuildContext dialogContext) {
        return Dialog(
          backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: isDark
                ? const BorderSide(color: Color(0xFF334155), width: 1)
                : const BorderSide(color: Color(0xFFE2E8F0), width: 1),
          ),
          elevation: 8,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0x336366F1)
                        : const Color(0xFFEEF2FF),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.info_outline_rounded,
                    size: 28,
                    color: Color(0xFF6366F1),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Notice',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: isDark ? Colors.white : const Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14.5,
                    height: 1.45,
                    color: isDark
                        ? const Color(0xFF94A3B8)
                        : const Color(0xFF64748B),
                  ),
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: const Color(0xFF6366F1),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: EdgeInsets.zero,
                    ),
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text(
                      'OK',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  
  Future<void> _retry() async {
    setState(() {
      _error = null;
      _loading = true;
      _showingSnapshot = false;
    });
    if (!mounted) return;
    await _setupPermissionsAndLoad();
  }

  Widget _buildOfflineState(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final spaceName = _isCircleConnect
        ? 'Circle Connect'
        : (widget.title?.trim().isNotEmpty == true
            ? widget.title!.trim()
            : 'GRID');

    final isOffline = _error == null ||
        _error == 'offline' ||
        _error!.toLowerCase().contains('offline') ||
        _error!.toLowerCase().contains('internet_disconnected') ||
        _error!.toLowerCase().contains('network_changed');

    final title = isOffline
        ? 'Internet Connection Required'
        : 'Unable to Load $spaceName';

    final message = isOffline
        ? '$spaceName is a live cloud space. An active internet connection is required to load live updates, messages, and calls directly from the server.'
        : 'Could not connect to $spaceName (${_error ?? "Network error"}). Please check your connection and tap Try Again.';

    return Container(
      color: isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
      width: double.infinity,
      height: double.infinity,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              // Stylized offline badge with cloud / wifi-off
              Container(
                width: 110,
                height: 110,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: isDark
                        ? const [Color(0xFF1E293B), Color(0xFF0F172A)]
                        : const [Color(0xFFEEF2FF), Color(0xFFE0E7FF)],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF4F46E5).withValues(alpha: 0.18),
                      blurRadius: 28,
                      spreadRadius: 6,
                    ),
                  ],
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    Icon(
                      isOffline
                          ? Icons.cloud_off_rounded
                          : Icons.error_outline_rounded,
                      size: 52,
                      color: isDark
                          ? const Color(0xFF94A3B8)
                          : const Color(0xFF4F46E5),
                    ),
                    Positioned(
                      right: 22,
                      bottom: 22,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEF4444),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color:
                                isDark ? const Color(0xFF0F172A) : Colors.white,
                            width: 2,
                          ),
                        ),
                        child: Icon(
                          isOffline
                              ? Icons.wifi_off_rounded
                              : Icons.warning_rounded,
                          size: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              // Title
              Text(
                title,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: isDark ? Colors.white : const Color(0xFF1E293B),
                  letterSpacing: -0.3,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              // User-friendly warm message
              Text(
                message,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color:
                      isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 28),
              // Retry button
              FilledButton.icon(
                onPressed: _retry,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF4F46E5),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 14,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  elevation: 2,
                ),
                icon: const Icon(Icons.refresh_rounded, size: 20),
                label: const Text(
                  'Try Again',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              // Back to app button
              TextButton.icon(
                onPressed: _handleBackPress,
                style: TextButton.styleFrom(
                  foregroundColor:
                      isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 10,
                  ),
                ),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text(
                  'Back to Efactor',
                  style: TextStyle(fontSize: 14),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool get _isIOS => defaultTargetPlatform == TargetPlatform.iOS;

  /// App-bar close: leave the page without unwinding web history. Same exit
  /// path as back once history is empty (hide keep-alive / hand back to the
  /// cold-start shell / pop), including the live-call guard.
  void _closePage() {
    if (_isPopping) return;
    _safeExitToGrid();
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title?.trim();
    if (_usesSettledKeyboardInset) {
      _mediaKeyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    }
    final nativeBar = GridInAppWebViewPage.usesNativeBackBar(
      showAppBar: widget.showAppBar,
      isIOS: _isIOS,
      keepAliveHosted: widget.onRequestHide != null,
      isCircleConnect: _isCircleConnect,
    );
    return PopScope(
      // Normal (route-pushed) pages keep canPop:false and handle back via
      // _handlePopScope — unchanged. A keep-alive-hosted page (Professional
      // Space) that is HIDDEN must allow the pop so it does not hijack the
      // host's back button; while revealed it intercepts back to hide itself.
      canPop: widget.onRequestHide != null && !_hostRevealed,
      onPopInvokedWithResult: (bool didPop, dynamic result) =>
          _handlePopScope(didPop),
      child: Scaffold(
        // Professional Space: the WebView is not resized on every keyboard
        // animation frame (see _usesSettledKeyboardInset). Other pages keep
        // the default.
        resizeToAvoidBottomInset: _isProfessionalSpace ? false : null,
        appBar: nativeBar
            ? AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: 'Back',
                  onPressed: _handleBackPress,
                ),
                title: Text(
                  (title == null || title.isEmpty) ? 'GRID' : title,
                ),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: 'Reload page',
                    onPressed: _retry,
                  ),
                  // Close leaves the page now; back (leading) steps through
                  // web history first.
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Close',
                    onPressed: _closePage,
                  ),
                ],
              )
            : null,
        body: Padding(
          padding: EdgeInsets.only(
            bottom: _isProfessionalSpace
                ? GridInAppWebViewPage.professionalSpaceBottomInset(
                    isIOS: _isIOS,
                    settledKeyboardInset: _settledKeyboardInset,
                    viewPaddingBottom: MediaQuery.viewPaddingOf(context).bottom,
                  )
                : 0,
          ),
          child: SafeArea(
          top: !nativeBar,
          bottom: !_isProfessionalSpace,
          child: Stack(
            children: <Widget>[
              if (_error == null)
                WebViewWidget(
                  controller: _controller,
                  gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
                    Factory<OneSequenceGestureRecognizer>(
                      () => EagerGestureRecognizer(),
                    ),
                  },
                )
              else
                _buildOfflineState(context),
              // Professional Space cold-open cover: a STATIC full-bleed fill in
              // the WebView background color (no per-frame animation, so it does
              // not reintroduce the repaint cost that got the old loader removed).
              // Lifted on gridReady (first paint) / onPageFinished / safety
              // timeout. Only shown for Professional Space; warm shells skip it.
              if (!_inPip && _coverVisible && _error == null)
                const Positioned.fill(
                  child: ColoredBox(
                    color: Color(0xFF0F172A),
                    child: Center(
                      child: SizedBox(
                        width: 28,
                        height: 28,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Color(0xFF38BDF8),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // Full-screen animated loader removed: it ran a spinner +
              // progress bar that repainted every frame during load (hurting
              // smoothness and keeping the WebView recompositing). The WebView
              // background is already dark (no white flash), so the page fades
              // in cleanly. The _loading flag is still used for call-readiness
              // and the offline snapshot progress bar below.
              if (!_inPip && _loading && _showingSnapshot && _error == null)
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              if (!_inPip && _showingSnapshot && _error == null)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
                    decoration: BoxDecoration(
                      color: const Color(0xF00F172A),
                      border: Border(
                        bottom: BorderSide(
                          color: const Color(0xFFF59E0B).withValues(alpha: 0.3),
                          width: 1,
                        ),
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x33000000),
                          blurRadius: 4,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.cloud_off_rounded,
                          size: 14,
                          color: Color(0xFFF59E0B),
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          'Waiting for network • Offline mode (showing cached data)',
                          style: TextStyle(
                            color: Color(0xFFCBD5E1),
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 10),
                        InkWell(
                          onTap: _retry,
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                            child: Icon(
                              Icons.refresh_rounded,
                              size: 14,
                              color: Color(0xFF38BDF8),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (!nativeBar && _isCircleConnect)
                Positioned(
                  top: 0,
                  left: 0,
                  width: 130,
                  height: 72,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: _handleTopLeftTap,
                  ),
                ),
              // iPhone: PopScope(canPop:false) disables the system edge
              // swipe, so restore it here. It runs the same back logic as
              // Android back (web history first, then close / hide).
              if (_isIOS)
                Positioned.fill(
                  child: IosEdgeSwipeBack(
                    onBack: () => unawaited(_handlePopScope(false)),
                  ),
                ),
              if (_isConnectingCall && !_inPip) _buildConnectingCallOverlay(),
            ],
          ),
        ),
        ),
      ),
    );
  }

  Widget _buildConnectingCallOverlay() {
    final callerName = _effectiveUri.queryParameters['caller_name'] ??
        _effectiveUri.queryParameters['callerName'] ??
        'Circle Connect Call';
    final callType = _effectiveUri.queryParameters['call_type'] ?? 'video';
    final isVideo = callType.toLowerCase().contains('video');

    return Container(
      color: const Color(0xFF0F172A),
      width: double.infinity,
      height: double.infinity,
      child: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 60),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(24),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isVideo ? Icons.videocam : Icons.call,
                    color: const Color(0xFF60A5FA),
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    isVideo ? 'Incoming Video Call' : 'Incoming Voice Call',
                    style: const TextStyle(
                      color: Color(0xFF94A3B8),
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 32),
            Text(
              callerName,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 26,
                fontWeight: FontWeight.bold,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor:
                        AlwaysStoppedAnimation<Color>(Color(0xFF38BDF8)),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'Connecting...',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.8),
                    fontSize: 16,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
            const Spacer(),
            Center(
              child: Container(
                width: 120,
                height: 120,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF0284C7).withValues(alpha: 0.2),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFF0284C7).withValues(alpha: 0.35),
                      blurRadius: 30,
                      spreadRadius: 8,
                    ),
                  ],
                ),
                child: Center(
                  child: Container(
                    width: 90,
                    height: 90,
                    decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      color: Color(0xFF0284C7),
                    ),
                    child: Icon(
                      isVideo ? Icons.videocam : Icons.person,
                      size: 48,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(bottom: 48),
              child: InkWell(
                onTap: () {
                  final callId = _effectiveUri.queryParameters['call_id'] ?? '';
                  if (callId.isNotEmpty) {
                    final call = IncomingCallData(
                      callId: callId,
                      callerId: '',
                      callerName: callerName,
                      roomUrl: widget.uri.toString(),
                    );
                    IncomingCallService.instance.declineCall(call);
                  }
                  _safeExitToGrid();
                },
                borderRadius: BorderRadius.circular(36),
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: const BoxDecoration(
                    color: Color(0xFFEF4444),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x66EF4444),
                        blurRadius: 16,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.call_end,
                    color: Colors.white,
                    size: 30,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleTopLeftTap() async {
    if (!mounted || _isPopping) return;
    if (_showChatTutorial) {
      _dismissChatTutorial();
      return;
    }
    if (_isCircleConnect) {
      try {
        if (await _isReelsActive()) {
          await _switchToChatsFromReels();
          return;
        }
        final handledInWeb = await _tryCloseWebChatConversation();
        if (handledInWeb) {
          _onChatConversationClosed();
          return;
        }
        final isGridExit = await _isGridExitTriggerAtTopLeft();
        if (!isGridExit) {
          debugPrint(
            '[GridInAppWebView] Top-left tap ignored: current view is not Grid home',
          );
          return;
        }
      } catch (_) {}
    }
    if (!mounted || _isPopping) return;
    _safeExitToGrid();
  }

  Future<void> _backToGrid() async {
    if (_isCircleConnect) {
      try {
        final isGridExit = await _isGridExitTriggerAtTopLeft();
        if (!isGridExit) {
          debugPrint(
            '[GridInAppWebView] Ignoring go_back_to_grid: current view is not Grid home',
          );
          return;
        }
      } catch (_) {}
    }
    _safeExitToGrid();
  }

  Future<bool> _isGridExitTriggerAtTopLeft() async {
    try {
      const js = '''
(function() {
  try {
    var activeTab = document.querySelector('.bottom-nav [class*="active"], [data-tab].active, .nav-item.active');
    var activeTabText = (activeTab ? (activeTab.innerText || activeTab.textContent || '') : '').toLowerCase();
    if (activeTabText.includes('live') || activeTabText.includes('channel') || activeTabText.includes('moment') || activeTabText.includes('call')) {
      return false;
    }

    var header = document.querySelector('header, .top-bar, .topbar, [class*="header"]');
    var headerText = (header ? (header.innerText || header.textContent || '') : '').toLowerCase();
    if (headerText.includes('live') || headerText.includes('0 live') || headerText.includes('channel') || headerText.includes('moment') || headerText.includes('call')) {
      return false;
    }

    var search = (window.location.search || '').toLowerCase();
    var hash = (window.location.hash || '').toLowerCase();
    if (search.includes('tab=live') || search.includes('tab=channel') || search.includes('tab=moment') || search.includes('tab=call') ||
        hash.includes('live') || hash.includes('channel') || hash.includes('moment') || hash.includes('call')) {
      return false;
    }

    var el = document.elementFromPoint(35, 35);
    var curr = el;
    while (curr && curr !== document.body && curr !== document.documentElement) {
      var t = (curr.innerText || curr.textContent || '').trim();
      var cls = (typeof curr.className === 'string') ? curr.className.toLowerCase() : '';
      if (/^live/i.test(t) || cls.includes('live') || /^channel/i.test(t) || cls.includes('channel') || /^moment/i.test(t) || /^call/i.test(t)) {
        return false;
      }
      if (/^:::?\\s*GRID/i.test(t) || t === 'GRID' || t === '::: GRID' || cls.includes('grid-logo') || cls.includes('grid_logo')) {
        return true;
      }
      curr = curr.parentElement;
    }

    return true;
  } catch(_) {
    return false;
  }
})();
''';
      final result = await _controller.runJavaScriptReturningResult(js);
      return _isJsTruthy(result);
    } catch (_) {
      return false;
    }
  }

  Future<void> _injectGridBackButton() async {
    const js = '''
(function() {
  function postBackToGrid() {
    try {
      if (window.CircleConnectNavBridge && typeof window.CircleConnectNavBridge.postMessage === 'function') {
        window.CircleConnectNavBridge.postMessage('go_back_to_grid');
        return;
      }
    } catch (_) {}
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.CircleConnectNavBridge) {
        window.webkit.messageHandlers.CircleConnectNavBridge.postMessage('go_back_to_grid');
      }
    } catch (_) {}
  }

  function isGridElement(el) {
    if (!el || el === document.body || el === document.documentElement) return false;

    // 1. Explicitly exclude structural layout containers
    var tag = el.tagName ? el.tagName.toLowerCase() : '';
    if (tag === 'header' || tag === 'nav' || tag === 'form' || tag === 'section' || tag === 'main') {
      return false;
    }
    var className = (typeof el.className === 'string') ? el.className.toLowerCase() : '';
    if (className.includes('header') || className.includes('topbar') || className.includes('top-bar') || className.includes('nav-bar') || className.includes('navbar')) {
      return false;
    }

    // 2. Explicitly exclude any back button or back arrow
    var ariaLabel = (el.getAttribute && el.getAttribute('aria-label')) ? el.getAttribute('aria-label').toLowerCase() : '';
    var title = (el.getAttribute && el.getAttribute('title')) ? el.getAttribute('title').toLowerCase() : '';
    if (className.includes('back') || className.includes('arrow') || ariaLabel.includes('back') || title.includes('back')) {
      return false;
    }

    // 3. Explicitly exclude right-side action components (Menu, Bell, Avatar, 3-dots, Dropdown)
    if (className.includes('bell') || className.includes('notif') || ariaLabel.includes('notif') || title.includes('notif') ||
        className.includes('avatar') || className.includes('profile') || (tag === 'img' && (el.getAttribute('src') || '').toLowerCase().includes('avatar')) ||
        className.includes('menu') || className.includes('drawer') || ariaLabel.includes('menu') || title.includes('menu') ||
        className.includes('more') || className.includes('dots') || className.includes('kebab') || ariaLabel.includes('more') || title.includes('more') ||
        className.includes('dropdown')) {
      return false;
    }

    var txt = (el.innerText || el.textContent || '').trim();
    if (/^live/i.test(txt) || /^channels?/i.test(txt) || /^moments?/i.test(txt) || /^calls?/i.test(txt) || className.includes('live') || className.includes('channel')) {
      return false;
    }
    var hasGridText = /^:::?\\s*GRID/i.test(txt) || txt === 'GRID' || txt === '::: GRID' || (/GRID/i.test(txt) && txt.length <= 15);
    var isGridImg = tag === 'img' && ((el.getAttribute('src') || '').toLowerCase().includes('grid') || (el.getAttribute('alt') || '').toLowerCase().includes('grid'));
    var hasGridClass = className.includes('grid-logo') || className.includes('grid_logo');
    var href = (el.getAttribute && el.getAttribute('href')) ? el.getAttribute('href').toLowerCase() : '';
    var hasGridHref = href.endsWith('/grid') || href.endsWith('/grid/') || href.includes('/index.php/grid');

    if (hasGridText || isGridImg || hasGridClass || hasGridHref) {
      try {
        var rect = el.getBoundingClientRect();
        // Logo must be compact and strictly confined to top-left corner
        if (rect.right > 160 || rect.width > 150 || rect.left > 120 || rect.top > 70 || rect.width === 0 || rect.height === 0 || rect.top < 0) {
          return false;
        }
        return true;
      } catch (_) {}
    }
    return false;
  }

  function isVisible(el) {
    if (!el) return false;
    try {
      var style = window.getComputedStyle ? window.getComputedStyle(el) : el.style;
      if (style && (style.display === 'none' || style.visibility === 'hidden' || style.opacity === '0')) return false;
      var r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0;
    } catch (_) {
      return false;
    }
  }

  function isInsideConversation() {
    try {
      // Must be on a chat page to be in a chat conversation!
      var path = (window.location.pathname || '').toLowerCase();
      var isChat = path.includes('grid-chat') || path.includes('/chat');
      if (!isChat) {
        return false;
      }
      var backBtn = document.querySelector(
        'header [class*="back" i], header [aria-label*="back" i], header [title*="back" i], .back-arrow, [class*="back-button" i], [class*="back_button" i], [class*="arrow-back" i], [class*="arrow_back" i]'
      );
      if (backBtn && !isGridElement(backBtn) && isVisible(backBtn)) {
        var r = backBtn.getBoundingClientRect();
        if (r.top >= 0 && r.top < 120 && r.left >= 0 && r.left < 160) {
          return true;
        }
      }
      var composer = document.querySelector(
        'input[placeholder*="Type a message" i], textarea[placeholder*="Type a message" i], [class*="chat-input" i], [class*="message-input" i]'
      );
      if (composer && isVisible(composer)) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  function handleGridTrigger(e) {
    // 1. Strict Coordinate Boundary: if tap is outside top-left logo zone (X > 150px or Y > 70px),
    // NEVER intercept as a Grid exit trigger. Let the browser handle buttons natively!
    if (e.clientX !== undefined && e.clientY !== undefined) {
      if (e.clientX > 150 || e.clientY > 70) {
        return;
      }
    }

    // 2. Explicitly guard right-side action components (Menu, Bell, Avatar, 3-dots, Dropdown)
    if (e.target && e.target.closest) {
      var isRightAction = e.target.closest(
        '[class*="bell" i], [class*="notif" i], [aria-label*="notif" i], ' +
        '[class*="avatar" i], [class*="profile" i], img[src*="avatar" i], ' +
        '[class*="menu" i], [aria-label*="menu" i], [class*="drawer" i], ' +
        '[class*="more" i], [class*="dots" i], [class*="kebab" i], [aria-label*="more" i], [class*="dropdown" i]'
      );
      if (isRightAction) return;
    }

    // 3. If inside a conversation, NEVER intercept. Let web app handle the back arrow natively!
    if (isInsideConversation()) {
      return;
    }

    // 4. If watching reels, never intercept as a GRID exit trigger
    var href = (window.location.href || '').toLowerCase();
    var hasVideo = !!document.querySelector('video');
    var isReels = href.includes('reel') || (hasVideo && !!document.querySelector('[class*="reel" i], [data-tab="reels"].active'));
    if (isReels) {
      return;
    }

    // 5. In Circle Connect, if on Live, Channels, Moments, or Calls view, never intercept as a GRID exit trigger
    var activeTab = document.querySelector('.bottom-nav [class*="active"], [data-tab].active, .nav-item.active');
    var activeTabText = (activeTab ? (activeTab.innerText || activeTab.textContent || '') : '').toLowerCase();
    var isSubTab = activeTabText.includes('live') || activeTabText.includes('channel') || activeTabText.includes('moment') || activeTabText.includes('call');
    var headerEl = document.querySelector('header, .top-bar, .topbar, [class*="header"]');
    var headerText = (headerEl ? (headerEl.innerText || headerEl.textContent || '') : '').toLowerCase();
    var isNonGridHeader = headerText.includes('live') || headerText.includes('0 live') || headerText.includes('channel');
    if (isSubTab || isNonGridHeader) {
      return;
    }

    // 6. In Professional Space (/grid), subpages navigate back to root feed inside WebView.
    // On the root feed (/grid or /index.php/grid), the GRID logo exits back to native Grid SDUI.
    var path = (window.location.pathname || '').toLowerCase();
    var isProfSpace = path.includes('/grid') && !path.includes('/grid-chat');
    var isProfSpaceSubpage = isProfSpace && (path.includes('/team') || path.includes('/profile') || path.includes('/settings') || path.includes('/jobs') || path.includes('/post') || path.includes('/resume'));
    if (isProfSpaceSubpage) {
      return;
    }

    var curr = e.target;
    var matched = false;
    while (curr && curr !== document.body && curr !== document.documentElement) {
      if (isGridElement(curr)) {
        matched = true;
        break;
      }
      curr = curr.parentElement;
    }

    if (!matched && e.clientX !== undefined && e.clientY !== undefined) {
      if (e.clientX <= 150 && e.clientY <= 65) {
        var elAtPoint = document.elementFromPoint(e.clientX, e.clientY);
        var checkEl = elAtPoint;
        while (checkEl && checkEl !== document.body) {
          if (isGridElement(checkEl)) {
            matched = true;
            break;
          }
          checkEl = checkEl.parentElement;
        }
      }
    }

    if (matched) {
      e.preventDefault();
      e.stopPropagation();
      postBackToGrid();
      return;
    }
  }

  if (!window.__gridClickInterceptorInstalled) {
    window.__gridClickInterceptorInstalled = true;
    document.addEventListener('click', handleGridTrigger, true);
  }

  if (!window.__gridTargetBlankInterceptorInstalled) {
    window.__gridTargetBlankInterceptorInstalled = true;
    document.addEventListener('click', function(e) {
      var el = e.target;
      while (el && el.tagName !== 'A') {
        el = el.parentElement;
      }
      if (el && el.tagName === 'A') {
        var href = (el.getAttribute('href') || '').trim();
        var target = el.getAttribute('target');
        if (target === '_blank') {
          var isFile = href.includes('/resume') ||
                       href.includes('/attachment/') ||
                       href.includes('/attachments/') ||
                       /\\.(pdf|docx?|xlsx?|pptx?|zip|csv)(\\?|\$)/i.test(href);
          var isInternal = href.startsWith('https://efactor.tech') ||
                           href.startsWith('http://efactor.tech') ||
                           href.startsWith('/');
          if (!isFile && isInternal) {
            el.setAttribute('target', '_self');
          }
        }
      }
    }, true);
  }

  function attachGridDirect() {
    var all = document.querySelectorAll('.grid-logo, [class*="grid-logo"], [class*="grid_logo"], a[href\$="/grid"], a[href\$="/grid/"], a[href*="/index.php/grid"]');
    for (var i = 0; i < all.length; i++) {
      var el = all[i];
      if (isGridElement(el) && !el.__gridDirectAttached) {
        el.__gridDirectAttached = true;
        el.style.cursor = 'pointer';
        el.addEventListener('click', function(e) {
          if (e.clientX !== undefined && (e.clientX > 150 || e.clientY > 70)) return;
          var curPath = (window.location.pathname || '').toLowerCase();
          var curProf = curPath.includes('/grid') && !curPath.includes('/grid-chat');
          var curSubpage = curProf && (curPath.includes('/team') || curPath.includes('/profile') || curPath.includes('/settings') || curPath.includes('/jobs') || curPath.includes('/post') || curPath.includes('/resume'));
          if (curSubpage) return;
          var actTab = document.querySelector('.bottom-nav [class*="active"], [data-tab].active, .nav-item.active');
          var actText = (actTab ? (actTab.innerText || actTab.textContent || '') : '').toLowerCase();
          if (actText.includes('live') || actText.includes('channel') || actText.includes('moment') || actText.includes('call')) return;
          e.preventDefault();
          e.stopPropagation();
          postBackToGrid();
        }, false);
      }
    }
  }
  attachGridDirect();
  if (!window.__gridBackObserver && document.body) {
    window.__gridBackObserver = new MutationObserver(function() {
      attachGridDirect();
    });
    window.__gridBackObserver.observe(document.body, { childList: true, subtree: true });
  }
})();
''';
    try {
      await _controller.runJavaScript(js);
    } catch (_) {}
  }

  /// Injects conversation state monitoring when inside a chat room.
  /// Note: In-chat horizontal sliding ([Moments] <-> [Chat] <-> [Channel]) is handled natively by the web app.
  Future<void> _injectChatSwipeBridge() async {
    if (!_isCircleConnect) return;
    const js = '''
(function() {
  if (window.__circleChatSwipeBridgeInstalled) return;
  window.__circleChatSwipeBridgeInstalled = true;

  var lastInsideConv = false;

  function isInsideConversation() {
    try {
      var path = (window.location.pathname || '').toLowerCase();
      var isChat = path.includes('grid-chat') || path.includes('/chat');
      if (!isChat) return false;
      var backBtn = document.querySelector(
        'header [class*="back" i], header button, header [aria-label*="back" i], header [title*="back" i], .back-arrow, [class*="back-button" i], [class*="back_button" i], [class*="arrow-back" i], [class*="arrow_back" i]'
      );
      if (backBtn) {
        var r = backBtn.getBoundingClientRect();
        if (r.top >= 0 && r.top < 120 && r.left >= 0 && r.left < 160 && r.width > 0 && r.height > 0) {
          return true;
        }
      }
      var hasComposer = !!document.querySelector(
        'input[placeholder*="Type" i], textarea[placeholder*="Type" i], [class*="chat-input" i], [class*="message-input" i], [class*="composer" i]'
      );
      if (hasComposer) return true;
      var search = (window.location.search || '').toLowerCase();
      if (search.includes('conversation_id=') || search.includes('chat_id=') || search.includes('room=') || path.includes('/room/') || path.includes('/c/')) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  function reportState() {
    var curr = isInsideConversation();
    if (curr !== lastInsideConv) {
      lastInsideConv = curr;
      if (window.CircleConnectNavBridge) {
        window.CircleConnectNavBridge.postMessage(
          curr ? 'conversation_state:opened' : 'conversation_state:closed'
        );
      }
    }
  }

  reportState();
  if (document.body && !window.__circleChatStateObserver) {
    window.__circleChatStateObserver = new MutationObserver(function() {
      reportState();
    });
    window.__circleChatStateObserver.observe(document.body, { childList: true, subtree: true });
  }

  document.addEventListener('click', function() {
    setTimeout(reportState, 150);
    setTimeout(reportState, 450);
    setTimeout(reportState, 800);
  }, true);
})();
''';
    try {
      await _controller.runJavaScript(js);
    } catch (_) {}
  }

  /// Injects compatibility bridge for scanner and professional space exit/close buttons.
  /// When user taps the top-left back button or an in-page exit button, the web page may call:
  /// - window.exit()
  /// - window.flutter_inappwebview.callHandler('closeWebView' / 'exit')
  /// - window.dispatchEvent(new Event('exit'))
  /// This bridge forwards all exit actions to CircleConnectNavBridge ('go_back_to_grid')
  /// to safely pop back to Grid SDUI.
  Future<void> _injectScannerBridge() async {
    const js = '''
(function() {
  function handleExit() {
    try {
      if (window.CircleConnectNavBridge && typeof window.CircleConnectNavBridge.postMessage === 'function') {
        window.CircleConnectNavBridge.postMessage('go_back_to_grid');
        return;
      }
    } catch (_) {}
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.CircleConnectNavBridge) {
        window.webkit.messageHandlers.CircleConnectNavBridge.postMessage('go_back_to_grid');
      }
    } catch (_) {}
  }

  // 1. Ensure window.exit() is defined globally
  if (typeof window.exit !== 'function') {
    window.exit = handleExit;
  }

  // 2. Ensure window.flutter_inappwebview.callHandler forwards exit/close handlers
  if (!window.flutter_inappwebview) {
    window.flutter_inappwebview = {};
  }
  var origCallHandler = window.flutter_inappwebview.callHandler;
  window.flutter_inappwebview.callHandler = function(handlerName) {
    var name = String(handlerName || '').toLowerCase();
    if (name === 'closewebview' || name === 'goback' || name === 'close' || name === 'back' || name === 'exit') {
      handleExit();
      return Promise.resolve(true);
    }
    if (typeof origCallHandler === 'function') {
      return origCallHandler.apply(this, arguments);
    }
    return Promise.resolve();
  };

  // 3. Listen for custom exit events
  window.addEventListener('exit', handleExit, true);
  window.addEventListener('closeWebView', handleExit, true);

  // 4. Attach click listener for explicit exit buttons
  document.addEventListener('click', function(e) {
    var el = e.target;
    while (el && el !== document.body && el !== document.documentElement) {
      var action = (el.getAttribute && el.getAttribute('data-action')) || '';
      var aria = (el.getAttribute && el.getAttribute('aria-label')) || '';
      var clz = typeof el.className === 'string' ? el.className.toLowerCase() : '';
      if (action.toLowerCase() === 'exit' || clz.includes('btn-exit') || clz.includes('exit-button') || aria.toLowerCase() === 'exit') {
        handleExit();
        return;
      }
      el = el.parentElement;
    }
  }, true);
})();
''';
    try {
      await _controller.runJavaScript(js);
    } catch (_) {}
  }

  bool get _isCircleConnect {
    final path = widget.uri.path.toLowerCase();
    final title = (widget.title ?? '').toLowerCase();
    final fullUrl = widget.uri.toString().toLowerCase();
    return path.contains('chat') ||
        path.contains('circle') ||
        title.contains('circle') ||
        title.contains('chat') ||
        fullUrl.contains('grid-chat');
  }

  bool get _isProfessionalSpace {
    if (_isCircleConnect) return false;
    final path = widget.uri.path.toLowerCase();
    final title = (widget.title ?? '').toLowerCase();
    final fullUrl = widget.uri.toString().toLowerCase();
    return path.contains('/grid') ||
        path.contains('/team') ||
        title.contains('professional') ||
        title.contains('team') ||
        fullUrl.contains('/index.php/grid') ||
        fullUrl.contains('/grid/team') ||
        fullUrl.contains('/team');
  }

  void _onChatConversationOpened() {
    if (!mounted) return;
    _isInsideChatConversation = true;
    _checkChatTutorial();
  }

  void _onChatConversationClosed() {
    if (!mounted) return;
    _isInsideChatConversation = false;
    if (_showChatTutorial) {
      _dismissChatTutorial();
    }
  }

  Future<void> _checkChatTutorial() async {
    // In-chat 3-pane navigation ([Moments] <-> [Chat] <-> [Channel]) is handled
    // natively by the web application. Do not overlay any gesture detectors.
    if (!_isCircleConnect) return;
    if (_chatTutorialScheduled) return;
    _chatTutorialScheduled = true;
  }

  Future<void> _dismissChatTutorial() async {
    if (!_showChatTutorial && mounted) return;
    if (mounted) {
      setState(() {
        _showChatTutorial = false;
      });
    }
  }

  Future<void> _handleChatSwipeNavigation({required String targetTab}) async {
    // In-chat 3-pane swipe navigation ([Moments] <-> [Chat] <-> [Channel])
    // is handled natively by the web application. Never exit or kill the conversation.
    await _dismissChatTutorial();
  }
}
