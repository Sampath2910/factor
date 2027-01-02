import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../grid_sdui/grid_in_app_webview_page.dart';
import 'circle_connect_device_key_store.dart';
import 'huddle_notification.dart';
import 'incoming_call_service.dart';
import 'json_http.dart';

/// iPhone side of GRID huddle ringing over VoIP (PushKit + CallKit), agreed
/// with the GRID team (30 Dec 2026):
///
/// - The app registers its PushKit VoIP token with GRID natively:
///   `POST /index.php/grid/api/push/device-token` with the web session cookie
///   (`ci_session`; GRID doesn't accept Bearer tokens), fields `platform`,
///   `token` (FCM), `voip_token`, `environment`, `bundle_id`,
///   `installation_id`, `supports_huddle_voip`. GRID sends huddle VoIP only to
///   tokens with `supports_huddle_voip: true`.
/// - `ci_session` only exists once a GRID / Circle Connect page has loaded, so
///   registration is retried when such a page finishes loading; the page also
///   gets `window.__efactor_voip_token` as GRID's fallback.
/// - Logout calls `…/device-token/unregister` before web data is cleared, and
///   tells the native side the user is signed out (a signed-out iPhone never
///   rings for VoIP, even if the server still sends).
/// - Accept (CallKit) opens `target_url`; the huddle page's `huddleLeft` /
///   `huddleEnded` end the CallKit call.
class GridHuddleVoip {
  GridHuddleVoip._();

  static const String deviceTokenUrl =
      'https://efactor.tech/index.php/grid/api/push/device-token';
  static const String unregisterUrl =
      'https://efactor.tech/index.php/grid/api/push/device-token/unregister';

  static const MethodChannel _channel =
      MethodChannel('tech.efactor/circle_connect');

  /// Latest PushKit token (from the native side).
  static String? latestVoipToken;
  static String latestEnvironment = 'sandbox';
  static String latestBundleId = 'com.efactor.sdui';
  /// App version reported by iOS (e.g. "1.0.0+5"), sent as `app_version`.
  static String latestAppVersion = '';

  /// The register endpoint's installation_id rule (lowercase UUID).
  static final RegExp installationIdPattern = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');

  /// What was last registered (token / FCM / session) this app run.
  static String? _lastRegisteredKey;
  static Future<bool>? _inFlight;

  @visibleForTesting
  static bool? isIOSOverride;
  @visibleForTesting
  static Future<dynamic> Function(String method, [dynamic args])?
      invokeOverride;
  @visibleForTesting
  static http.Client? httpClientOverride;
  @visibleForTesting
  static Future<String> Function()? installationIdOverride;
  @visibleForTesting
  static String? fcmTokenOverride;

  static bool get _iOS =>
      isIOSOverride ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS);

  static Future<dynamic> _invoke(String method, [dynamic args]) {
    final override = invokeOverride;
    if (override != null) return override(method, args);
    return _channel.invokeMethod<dynamic>(method, args);
  }

  @visibleForTesting
  static void resetForTesting() {
    latestVoipToken = null;
    latestEnvironment = 'sandbox';
    latestBundleId = 'com.efactor.sdui';
    latestAppVersion = '';
    _lastRegisteredKey = null;
    _inFlight = null;
    isIOSOverride = null;
    invokeOverride = null;
    httpClientOverride = null;
    installationIdOverride = null;
    fcmTokenOverride = null;
  }

  /// The native side minted / refreshed the VoIP token.
  static void noteVoipToken(String token,
      {String? environment, String? bundleId, String? appVersion}) {
    final clean = token.trim();
    if (clean.isEmpty) return;
    latestVoipToken = clean;
    if (environment != null && environment.isNotEmpty) {
      latestEnvironment = environment;
    }
    if (bundleId != null && bundleId.isNotEmpty) latestBundleId = bundleId;
    if (appVersion != null && appVersion.isNotEmpty) {
      latestAppVersion = appVersion;
    }
  }

  static bool hasSession(String cookieHeader) =>
      RegExp(r'(^|;\s*)ci_session=[^;]+').hasMatch(cookieHeader);

  static Future<String> _cookieHeader() async {
    try {
      final value = await _invoke(
          'getCookies', <String, String>{'url': 'https://efactor.tech'});
      return value?.toString() ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Body of the device-token registration (JSON; GRID team field rules).
  @visibleForTesting
  static Map<String, Object> registrationFields({
    required String voipToken,
    required String fcmToken,
    required String installationId,
    required String environment,
    required String bundleId,
    String appVersion = '',
  }) =>
      <String, Object>{
        'installation_id': installationId,
        'platform': 'ios',
        if (fcmToken.isNotEmpty) 'token': fcmToken,
        'voip_token': voipToken,
        'environment': environment,
        'supports_huddle_voip': true,
        'bundle_id': bundleId,
        if (appVersion.isNotEmpty) 'app_version': appVersion,
      };

  /// Registers the VoIP token with GRID when there is a web session. Safe to
  /// call often: skipped when nothing changed since the last success.
  static Future<bool> register({String reason = ''}) {
    if (!_iOS) return Future<bool>.value(false);
    return _inFlight ??= _register(reason).whenComplete(() => _inFlight = null);
  }

  static Future<bool> _register(String reason) async {
    var token = latestVoipToken ?? '';
    if (token.isEmpty) {
      try {
        final info = await _invoke('getVoipToken');
        if (info is Map) {
          noteVoipToken(info['token']?.toString() ?? '',
              environment: info['environment']?.toString(),
              bundleId: info['bundleId']?.toString(),
              appVersion: info['appVersion']?.toString());
        }
      } catch (_) {}
      token = latestVoipToken ?? '';
    }
    if (token.isEmpty) return false;

    final cookie = await _cookieHeader();
    if (!hasSession(cookie)) {
      logDebug('[HUDDLE_VOIP] register ($reason): no web session yet');
      return false;
    }
    final fcm = fcmTokenOverride ?? IncomingCallService.instance.deviceToken ?? '';
    final installationId = await (installationIdOverride ??
        CircleConnectDeviceKeyStore.instance.ensureInstallationId)();
    final sessionMatch =
        RegExp(r'ci_session=([^;]+)').firstMatch(cookie)?.group(1) ?? '';
    final key = '$token|$fcm|${sessionMatch.hashCode}';
    if (key == _lastRegisteredKey) return true;

    final ok = await _post(
      deviceTokenUrl,
      cookie,
      registrationFields(
        voipToken: token,
        fcmToken: fcm,
        installationId: installationId,
        environment: latestEnvironment,
        bundleId: latestBundleId,
        appVersion: latestAppVersion,
      ),
    );
    logDebug('[HUDDLE_VOIP] register ($reason) -> ${ok ? 'ok' : 'failed'}');
    if (ok) _lastRegisteredKey = key;
    return ok;
  }

  /// Logout: unregister with GRID (while the session cookie still exists) and
  /// mark the native side signed out.
  static Future<void> unregister() async {
    if (!_iOS) return;
    await setSignedIn(false);
    final token = latestVoipToken ?? '';
    _lastRegisteredKey = null;
    final cookie = await _cookieHeader();
    if (!hasSession(cookie)) {
      logDebug('[HUDDLE_VOIP] unregister: no web session (signed-out guard on)');
      return;
    }
    final installationId = await (installationIdOverride ??
        CircleConnectDeviceKeyStore.instance.ensureInstallationId)();
    final ok = await _post(unregisterUrl, cookie, <String, Object>{
      'installation_id': installationId,
      if (token.isNotEmpty) 'voip_token': token,
    });
    logDebug('[HUDDLE_VOIP] unregister -> ${ok ? 'ok' : 'failed'}');
  }

  /// JSON POST with the web session cookie (GRID register / unregister).
  static Future<bool> _post(
      String url, String cookie, Map<String, Object> fields) async {
    final client = httpClientOverride ?? http.Client();
    try {
      final resp = await client
          .post(
            Uri.parse(url),
            headers: <String, String>{
              'Cookie': cookie,
              'Accept': 'application/json',
              'Content-Type': 'application/json',
              'X-Requested-With': 'XMLHttpRequest',
            },
            body: jsonEncode(fields),
          )
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return false;
      try {
        final decoded = jsonDecode(resp.body);
        return decoded is Map && decoded['success'] == true;
      } catch (_) {
        return false;
      }
    } catch (e) {
      logDebug('[HUDDLE_VOIP] POST failed: $e');
      return false;
    } finally {
      if (httpClientOverride == null) client.close();
    }
  }

  /// Signed-out safety net on the native side (no VoIP ring while signed out).
  static Future<void> setSignedIn(bool signedIn) async {
    if (!_iOS) return;
    try {
      await _invoke('setVoipSignedIn', <String, bool>{'signedIn': signedIn});
    } catch (_) {}
  }

  /// CallKit Accept on a huddle ring: open target_url. Cold start: as the
  /// first screen; running: like a Professional Space tap (signed in).
  static Future<void> openOnAnswer(Map<String, dynamic> data,
      {required bool cold}) async {
    final url = HuddlePush.targetUrlOf(data);
    logDebug('[HUDDLE_VOIP] accept cold=$cold hasUrl=${url.isNotEmpty}');
    if (url.isEmpty) return;
    if (cold) {
      GridInAppWebViewPage.setPendingTargetUrl(url);
    } else {
      await GridInAppWebViewPage.loadTargetUrl(url);
    }
  }

  /// The huddle page sent huddleLeft / huddleEnded: end the CallKit call.
  static Future<void> endHuddleCall({String? channelId, String? huddleId}) async {
    if (!_iOS) return;
    try {
      await _invoke('endHuddleCall', <String, String>{
        'channelId': channelId ?? '',
        'huddleId': huddleId ?? '',
      });
    } catch (_) {}
  }

  /// Values the GRID page reads to register this iPhone for huddle rings
  /// itself (GRID team, 31 Dec 2026). [installationId] is our stable
  /// per-install UUID; the page registers and unregisters under it, so it
  /// matches our own register call (the server dedupes by token).
  static String webFlagsJs({String installationId = ''}) {
    if (!_iOS) return '';
    final token = latestVoipToken ?? '';
    if (token.isEmpty) return '';
    final id = installationId.trim();
    return 'window.__efactor_voip_token = ${jsonEncode(token)};'
        'window.__efactor_voip_environment = ${jsonEncode(latestEnvironment)};'
        'window.__efactor_bundle_id = ${jsonEncode(latestBundleId)};'
        'window.__efactor_supports_huddle_voip = true;'
        '${installationIdPattern.hasMatch(id) ? 'window.__efactor_installation_id = ${jsonEncode(id)};' : ''}';
  }
}
