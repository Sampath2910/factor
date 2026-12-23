import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'json_http.dart';

/// Google Home settings read from the schema's `onTap` block (backend
/// contract, action `googleAccountLink`). Every field is optional: a missing
/// value falls back to the defaults in [GoogleLinkService], so older schemas
/// keep working unchanged.
class GoogleLinkConfig {
  const GoogleLinkConfig({
    this.statusUrl,
    this.authScheme,
    this.statusBindings,
    this.linkUrl,
    this.linkPackage,
    this.managePackage,
    this.manageUrl,
    this.labels = const <String, String>{},
  });

  /// `api.base` (+ optional `api.status.path` / `api.status.url`), or the
  /// older flat `statusUrl`.
  final String? statusUrl;

  /// `api.status.authScheme`: `raw` (token as-is) or `bearer`.
  final String? authScheme;

  /// `statusBindings`: `linked` / `unlinked` / `relinkRequired` → server values.
  final Map<String, List<String>>? statusBindings;

  final String? linkUrl;

  /// App that should open [linkUrl] (Android): schema `linkPackage`, else
  /// `manage.package` (the same Google Home app). Null = open the URL normally.
  final String? linkPackage;

  /// `manage.package`: app to open first for "Manage" (Android only).
  final String? managePackage;

  /// `manage.fallbackUrl` (or the older flat `manageUrl`).
  final String? manageUrl;

  /// `labels{}`: link, relink, linked, notLinked, relinkRequired, loading, manage.
  final Map<String, String> labels;

  String? label(String key) {
    final v = labels[key]?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  static Map<String, dynamic>? _asMap(dynamic v) {
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return v.map((k, val) => MapEntry(k.toString(), val));
    return null;
  }

  static String? _str(dynamic v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  factory GoogleLinkConfig.fromItem(Map<String, dynamic> item) {
    final onTap = _asMap(item['onTap']) ?? const <String, dynamic>{};
    dynamic pick(String key) => onTap[key] ?? item[key];

    final api = _asMap(pick('api'));
    final status = _asMap(api?['status']);
    String? statusUrl = _str(item['statusUrl']) ?? _str(onTap['statusUrl']);
    if (statusUrl == null && api != null) {
      final explicit = _str(status?['url']);
      final base = _str(api['base']);
      final path = _str(status?['path']);
      if (explicit != null && Uri.tryParse(explicit)?.hasScheme == true) {
        statusUrl = explicit;
      } else if (base != null) {
        final tail = explicit ?? path;
        statusUrl = tail == null
            ? base
            : '${base.replaceAll(RegExp(r'/+$'), '')}/'
                '${tail.replaceAll(RegExp(r'^/+'), '')}';
      }
    }

    Map<String, List<String>>? bindings;
    final rawBindings = _asMap(pick('statusBindings'));
    if (rawBindings != null) {
      bindings = <String, List<String>>{};
      rawBindings.forEach((key, value) {
        final list = value is List
            ? value
            : (value == null ? const <dynamic>[] : <dynamic>[value]);
        final names = <String>[
          for (final v in list)
            if (_str(v) case final s?) s.toUpperCase(),
        ];
        if (names.isNotEmpty) bindings![key] = names;
      });
      if (bindings.isEmpty) bindings = null;
    }

    final manage = _asMap(pick('manage'));
    final labels = <String, String>{};
    final rawLabels = _asMap(pick('labels'));
    rawLabels?.forEach((k, v) {
      if (_str(v) case final s?) labels[k] = s;
    });

    return GoogleLinkConfig(
      statusUrl: statusUrl,
      authScheme: _str(status?['authScheme']),
      statusBindings: bindings,
      linkUrl: _str(item['linkUrl']) ??
          _str(onTap['linkUrl']) ??
          _str(onTap['url']) ??
          _str(item['url']),
      linkPackage: _str(onTap['linkPackage']) ??
          _str(item['linkPackage']) ??
          _str(manage?['package']),
      managePackage: _str(manage?['package']),
      manageUrl: _str(item['manageUrl']) ??
          _str(onTap['manageUrl']) ??
          _str(manage?['fallbackUrl']) ??
          _str(manage?['url']),
      labels: labels,
    );
  }
}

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

  /// Opens an installed app by its Android package name (schema
  /// `manage.package`). Returns false when it isn't installed, on iOS / web,
  /// or on any error, so the caller opens the fallback URL instead.
  Future<bool> openAppByPackage(String packageName) async {
    final pkg = packageName.trim();
    if (pkg.isEmpty ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    try {
      const channel = MethodChannel('tech.efactor/circle_connect');
      final ok = await channel.invokeMethod<bool>(
        'launchAppByPackage',
        <String, dynamic>{'package': pkg},
      );
      return ok == true;
    } catch (e) {
      logDebug('[GOOGLE] open app by package failed: $e');
      return false;
    }
  }

  /// Opens [url] directly in the app [packageName] (Android only), skipping
  /// app-link verification so the link isn't routed to a browser. Returns
  /// false when not installed, the app doesn't accept the link, on iOS / web,
  /// or on any error, so the caller opens the URL normally instead.
  Future<bool> openUrlInPackage(String url, String packageName) async {
    final link = url.trim();
    final pkg = packageName.trim();
    if (link.isEmpty ||
        pkg.isEmpty ||
        kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    try {
      const channel = MethodChannel('tech.efactor/circle_connect');
      final ok = await channel.invokeMethod<bool>(
        'openUrlInPackage',
        <String, dynamic>{'url': link, 'package': pkg},
      );
      return ok == true;
    } catch (e) {
      logDebug('[GOOGLE] open link in package failed: $e');
      return false;
    }
  }

  /// Second try for Link / Relink: let Android route the link to a verified
  /// non-browser app (`LaunchMode.externalNonBrowserApplication`), so Chrome
  /// can't take it. Returns false when no such app handles it, or on any
  /// error, so the caller falls back to the browser.
  Future<bool> openInNonBrowserApp(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || kIsWeb) return false;
    try {
      return await launchUrl(
        uri,
        mode: LaunchMode.externalNonBrowserApplication,
      );
    } catch (e) {
      logDebug('[GOOGLE] non-browser launch failed: $e');
      return false;
    }
  }

  Future<GoogleStatusResult> fetchStatus({
    required String token,
    String? url,
    String? authScheme,
    Map<String, List<String>>? statusBindings,
  }) async {
    final client = testHttpClient ?? http.Client();
    final ownsClient = testHttpClient == null;
    try {
      final r = await client
          .get(
            Uri.parse(url ?? defaultStatusUrl),
            headers: <String, String>{
              'Accept': 'application/json',
              // Default RAW token, NOT "Bearer <token>": the endpoint matches
              // the Authorization value against users.access_token directly.
              // The schema's `api.status.authScheme` may say `bearer`.
              if (token.isNotEmpty)
                'Authorization':
                    (authScheme ?? 'raw').trim().toLowerCase() == 'bearer'
                        ? 'Bearer $token'
                        : token,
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
      final status =
          parseConnectionStatus(r.body, statusBindings: statusBindings);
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
  /// [statusBindings] (schema `statusBindings`) maps `linked` / `unlinked` /
  /// `relinkRequired` to the server's values; the built-in names below remain
  /// the fallback.
  static GoogleLinkStatus? parseConnectionStatus(
    String body, {
    Map<String, List<String>>? statusBindings,
  }) {
    try {
      final j = jsonDecode(body);
      if (j is Map && j['status'] == 'error') return GoogleLinkStatus.unknown;
      final data = (j is Map && j['data'] is Map) ? j['data'] as Map : j;
      if (data is! Map) return null;
      final raw =
          data['connection_status']?.toString().trim().toUpperCase() ?? '';
      if (raw.isNotEmpty && statusBindings != null) {
        bool inBinding(String key) =>
            statusBindings[key]?.any((v) => v.toUpperCase() == raw) ?? false;
        if (inBinding('linked')) return GoogleLinkStatus.connected;
        if (inBinding('unlinked')) return GoogleLinkStatus.notLinked;
        if (inBinding('relinkRequired')) return GoogleLinkStatus.relinkRequired;
      }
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
