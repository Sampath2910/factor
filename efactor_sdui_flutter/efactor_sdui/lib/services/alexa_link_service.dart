import 'dart:convert';

import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:http/http.dart' as http;

import 'json_http.dart';

/// Alexa account-linking result state driven by the server.
enum AlexaLinkStatus { linked, unlinked, unknown }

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

  // shortcut: auth sent as a Bearer header AND a `token` query param to cover
  // whichever the eFactor endpoint expects; collapse to one once backend
  // confirms the auth mechanism and response shape.
  static const String defaultStatusUrl =
      'https://efactor.tech/alexa/api.php?action=alexaLinkStatus';
  static const String defaultLinkUrl = 'https://efactor.tech/alexa/link/';
  static const String defaultUnlinkUrl =
      'https://efactor.tech/alexa/api.php?action=alexaUnlink';
  static const String callbackScheme = 'efactorapp';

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
    try {
      final r = await http
          .get(Uri.parse(_withToken(url ?? defaultStatusUrl, token)),
              headers: _headers(token))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode < 200 || r.statusCode >= 300) {
        return AlexaLinkStatus.unknown;
      }
      return parseStatus(r.body);
    } catch (e) {
      logDebug('[ALEXA] status fetch failed: $e');
      return AlexaLinkStatus.unknown;
    }
  }

  /// Opens the server linking URL in a Custom Tab / ASWebAuthenticationSession
  /// and resolves true only when the server returns `efactorapp://alexa/linked`.
  /// A thrown result (user cancel / dismiss) or `.../error` resolves false.
  Future<bool> link({required String token, String? url}) async {
    final authUrl = _withToken(url ?? defaultLinkUrl, token);
    try {
      final result = await FlutterWebAuth2.authenticate(
        url: authUrl,
        callbackUrlScheme: callbackScheme,
      );
      return isLinkedCallback(result);
    } catch (e) {
      logDebug('[ALEXA] link flow ended (cancel/error): $e');
      return false;
    }
  }

  Future<bool> unlink({required String token, String? url}) async {
    try {
      final r = await http
          .post(Uri.parse(_withToken(url ?? defaultUnlinkUrl, token)),
              headers: _headers(token))
          .timeout(const Duration(seconds: 20));
      return r.statusCode >= 200 && r.statusCode < 300;
    } catch (e) {
      logDebug('[ALEXA] unlink failed: $e');
      return false;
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

  static AlexaLinkStatus parseStatus(String body) {
    try {
      final j = jsonDecode(body);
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
