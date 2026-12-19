import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'json_http.dart';

/// Google Home account-linking state, resolved entirely by the server's
/// `connection_status` (the app never computes it).
enum GoogleLinkStatus { notLinked, connected, relinkRequired, unknown }

/// Result of a Google link-status fetch. [status] is authoritative only when
/// neither [authExpired] nor [transientError] is set.
///
/// - [authExpired]  → HTTP 401: run the existing reauth flow; keep last-known,
///   never show "not connected".
/// - [transientError] → 405 / 5xx / network / timeout / malformed JSON: show
///   "status unavailable · Retry" and keep last-known, never "disconnected".
class GoogleStatusResult {
  const GoogleStatusResult.resolved(this.status)
      : authExpired = false,
        transientError = false;
  const GoogleStatusResult.authExpired()
      : status = GoogleLinkStatus.unknown,
        authExpired = true,
        transientError = false;
  const GoogleStatusResult.transient()
      : status = GoogleLinkStatus.unknown,
        authExpired = false,
        transientError = true;

  final GoogleLinkStatus status;
  final bool authExpired;
  final bool transientError;
}

/// App-side half of the server-orchestrated Google Home Account Linking flow.
/// The server runs the full OAuth; the app only (1) reads the link status and
/// (2) opens the Google Home deep link / app externally. There is no OAuth,
/// no secret and no new token store.
///
/// Mirrors [AlexaLinkService] with three contract differences:
/// - the status call sends the EFactor token **raw** (no `Bearer` prefix),
///   because `google-link-status.php` compares the header against
///   `users.access_token` directly;
/// - three states (NOT_LINKED / CONNECTED / RELINK_REQUIRED), resolved by the
///   server — the app reads `connection_status` and never computes precedence;
/// - linking opens an external deep link (not a WebView with a callback), so
///   status is re-read on resume instead of from a redirect.
class GoogleLinkService {
  GoogleLinkService._();
  static final GoogleLinkService instance = GoogleLinkService._();

  static const String defaultStatusUrl =
      'https://efactor.tech/ask-sdk/google-link-status.php';

  /// Link / Relink: opened externally (never in a WebView).
  static const String linkDeepLink =
      'https://home.google.com/home-app/?deeplink=setup%2Fha_linking%3Fagent_id%3Defactor-internet-of-everything';

  /// Manage / Unlink: open the Google Home app; the app refreshes status on
  /// resume (no local unlink).
  static const String manageUrl = 'https://home.google.com/home-app/';

  @visibleForTesting
  static http.Client? testHttpClient;

  Future<GoogleStatusResult> fetchStatus({
    required String token,
    String? url,
  }) async {
    final client = testHttpClient ?? http.Client();
    final ownsClient = testHttpClient == null;
    try {
      final r = await client
          .get(
            Uri.parse(url ?? defaultStatusUrl),
            headers: <String, String>{
              'Accept': 'application/json',
              // RAW token, NOT "Bearer <token>": the endpoint matches the
              // Authorization value against users.access_token directly.
              if (token.isNotEmpty) 'Authorization': token,
            },
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 401) return const GoogleStatusResult.authExpired();
      if (r.statusCode == 405) {
        logDebug('[GOOGLE] 405 — status call must be GET');
        return const GoogleStatusResult.transient();
      }
      if (r.statusCode < 200 || r.statusCode >= 300) {
        return const GoogleStatusResult.transient();
      }
      final status = parseConnectionStatus(r.body);
      if (status == null) return const GoogleStatusResult.transient();
      return GoogleStatusResult.resolved(status);
    } catch (e) {
      logDebug('[GOOGLE] status fetch failed: $e');
      return const GoogleStatusResult.transient();
    } finally {
      if (ownsClient) client.close();
    }
  }

  /// Reads the server's `connection_status` (the authority). `google_linked`
  /// is only a fallback for old servers that don't send `connection_status`.
  /// Returns null on malformed JSON so the caller treats it as transient.
  static GoogleLinkStatus? parseConnectionStatus(String body) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['status'] == 'error') return GoogleLinkStatus.unknown;
      final data = (j is Map && j['data'] is Map) ? j['data'] as Map : j;
      if (data is! Map) return null;
      final raw =
          data['connection_status']?.toString().trim().toUpperCase() ?? '';
      switch (raw) {
        case 'NOT_LINKED':
          return GoogleLinkStatus.notLinked;
        case 'CONNECTED':
          return GoogleLinkStatus.connected;
        case 'RELINK_REQUIRED':
          return GoogleLinkStatus.relinkRequired;
      }
      // Fallback for old clients only.
      final linked = data['google_linked'];
      if (linked == true) return GoogleLinkStatus.connected;
      if (linked == false) return GoogleLinkStatus.notLinked;
      return GoogleLinkStatus.unknown;
    } catch (_) {
      return null;
    }
  }
}
