import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;

import 'json_http.dart';

/// Alexa account-linking result state driven by the server.
enum AlexaLinkStatus { linked, unlinked, unknown }

/// Outcome of an interactive Chrome Custom Tab / ASWebAuthenticationSession link attempt.
class AlexaLinkOutcome {
  const AlexaLinkOutcome({
    required this.linked,
    this.errorMessage,
    this.cancelled = false,
  });

  final bool linked;
  final String? errorMessage;
  final bool cancelled;
}

/// App-side half of the server-orchestrated Alexa Account Linking flow. The
/// server runs the full OAuth (Amazon + Auth0); the app only: (1) reads the
/// link status, (2) opens the server linking URL in a Custom Tab (Android) /
/// ASWebAuthenticationSession (iOS) and waits for the `efactorapp://` callback,
/// (3) unlinks. The app never handles OAuth codes/state.
///
/// Endpoints default to the documented eFactor URLs but can be overridden from
/// the SDUI action (schema-driven). Auth uses the existing iot_access_token
/// (== AppState.accessToken) — sent only to eFactor, never to Amazon/Auth0.
class AlexaLinkService {
  AlexaLinkService._();
  static final AlexaLinkService instance = AlexaLinkService._();

  static const String defaultStatusUrl =
      'https://efactor.tech/alexa/api.php?action=alexaLinkStatus';
  static const String defaultLinkUrl = 'https://efactor.tech/alexa/link/';
  static const String defaultUnlinkUrl =
      'https://efactor.tech/alexa/api.php?action=alexaUnlink';
  static const String callbackScheme = 'efactorapp';

  @visibleForTesting
  static http.Client? testHttpClient;

  @visibleForTesting
  static Future<String> Function(String url, String callbackScheme)?
      testAuthenticate;

  Map<String, String> _headers(String token) => <String, String>{
        'Accept': 'application/json',
        if (token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  String _withToken(String url, String token) {
    if (token.isEmpty) return url;
    final sep = url.contains('?') ? '&' : '?';
    return '$url${sep}token=${Uri.encodeQueryComponent(token)}';
  }

  Future<AlexaLinkStatus> fetchStatus({
    required String token,
    String? url,
  }) async {
    final client = testHttpClient ?? http.Client();
    final ownsClient = testHttpClient == null;
    try {
      final r = await client
          .get(
            Uri.parse(url ?? defaultStatusUrl),
            headers: _headers(token),
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode < 200 || r.statusCode >= 300) {
        return AlexaLinkStatus.unknown;
      }
      return parseStatus(r.body);
    } catch (e) {
      logDebug('[ALEXA] status fetch failed: $e');
      return AlexaLinkStatus.unknown;
    } finally {
      if (ownsClient) client.close();
    }
  }

  /// Opens the server linking URL in a Custom Tab / ASWebAuthenticationSession
  /// and resolves true only when the server returns `efactorapp://alexa/linked`.
  /// A thrown result (user cancel / dismiss) or `.../error` resolves false.
  Future<bool> link({required String token, String? url}) async {
    final outcome = await linkWithOutcome(token: token, url: url);
    return outcome.linked;
  }

  /// Same as [link], preserving any server `?message=...` from `efactorapp://alexa/error`.
  Future<AlexaLinkOutcome> linkWithOutcome({
    required String token,
    String? url,
  }) async {
    final authUrl = _withToken(url ?? defaultLinkUrl, token);
    try {
      final result = testAuthenticate != null
          ? await testAuthenticate!(authUrl, callbackScheme)
          : await FlutterWebAuth2.authenticate(
              url: authUrl,
              callbackUrlScheme: callbackScheme,
            );
      if (isLinkedCallback(result)) {
        return const AlexaLinkOutcome(linked: true);
      }
      return AlexaLinkOutcome(
        linked: false,
        errorMessage: parseErrorCallbackMessage(result),
      );
    } catch (e) {
      logDebug('[ALEXA] link flow ended (cancel/error): $e');
      return const AlexaLinkOutcome(linked: false, cancelled: true);
    }
  }

  Future<bool> unlink({required String token, String? url}) async {
    final client = testHttpClient ?? http.Client();
    final ownsClient = testHttpClient == null;
    try {
      final r = await client
          .post(
            Uri.parse(url ?? defaultUnlinkUrl),
            headers: <String, String>{
              ..._headers(token),
              'Content-Type': 'application/json',
            },
            body: '{}',
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode < 200 || r.statusCode >= 300) return false;
      final trimmed = r.body.trim();
      if (trimmed.isNotEmpty) {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map && decoded['success'] == false) {
          return false;
        }
      }
      return true;
    } catch (e) {
      logDebug('[ALEXA] unlink failed: $e');
      return false;
    } finally {
      if (ownsClient) client.close();
    }
  }

  /// True only for a valid `efactorapp://alexa/linked` callback; `.../error` or
  /// any other host/scheme is a failure (host+path validated before trusting).
  static bool isLinkedCallback(String callback) {
    final uri = Uri.tryParse(callback);
    if (uri == null || uri.scheme.toLowerCase() != callbackScheme) return false;
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase().replaceAll('/', '');
    return host == 'alexa' && path == 'linked';
  }

  /// Extracts the server-supplied `?message=...` from `efactorapp://alexa/error`.
  static String? parseErrorCallbackMessage(String callback) {
    final uri = Uri.tryParse(callback);
    if (uri == null || uri.scheme.toLowerCase() != callbackScheme) return null;
    if (uri.host.toLowerCase() != 'alexa') return null;
    final path = uri.path.toLowerCase().replaceAll('/', '');
    if (path != 'error') return null;
    final msg = (uri.queryParameters['message'] ??
            uri.queryParameters['error_description'] ??
            uri.queryParameters['error'])
        ?.trim();
    return (msg != null && msg.isNotEmpty) ? msg : null;
  }

  static AlexaLinkStatus parseStatus(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['success'] == false) return AlexaLinkStatus.unknown;
      final data = (j is Map && j['data'] is Map) ? j['data'] as Map : j;
      if (data is! Map) return AlexaLinkStatus.unknown;
      if (data['linked'] == true) return AlexaLinkStatus.linked;
      if (data['linked'] == false) return AlexaLinkStatus.unlinked;
      final raw = (data['status'] ??
              data['link_status'] ??
              data['alexaLinkStatus'] ??
              data['state'])
          ?.toString()
          .toUpperCase();
      if (raw == null) return AlexaLinkStatus.unknown;
      if (raw.contains('UNLINKED')) return AlexaLinkStatus.unlinked;
      if (raw.contains('LINKED')) return AlexaLinkStatus.linked;
      return AlexaLinkStatus.unknown;
    } catch (_) {
      return AlexaLinkStatus.unknown;
    }
  }
}
