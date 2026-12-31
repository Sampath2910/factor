import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'circle_connect_lock_service.dart';
import 'json_http.dart' show logDebug;

/// Clears saved sign-in data left over from an earlier install of the app.
///
/// On iPhone, deleting the app removes its preferences but NOT its Keychain
/// items, so a reinstalled app found the previous user's tokens and opened
/// already signed in as them. This runs once at startup, before the session
/// is restored:
/// - Preferences contain the install marker: nothing to do.
/// - Preferences are empty (a new install; the Keychain may still hold an
///   earlier install's data): wipe the app's Keychain items, then set the
///   marker.
/// - Preferences have other values but no marker (an existing user updating
///   to this version; the app always caches schemas there): keep everything
///   and only set the marker, so updating never signs anyone out.
///
/// On Android, uninstalling already deletes both, so this finds nothing to
/// wipe.
class FreshInstallGuard {
  FreshInstallGuard._();

  static const String markerKey = 'efactor.install_marker';

  /// Every Keychain item the app writes, whatever its settings.
  ///
  /// The plugin's iOS delete filters on the item's accessibility and on
  /// `kSecAttrSynchronizable` (read ignores both), so items that differ in
  /// either survive a plain `deleteAll`. With `accessibility: null` the
  /// accessibility filter is left out; synchronizable is always sent, so both
  /// values are covered. All stay within the plugin's own Keychain service.
  static const List<(String, FlutterSecureStorage)> _stores =
      <(String, FlutterSecureStorage)>[
    (
      'first_unlock',
      FlutterSecureStorage(
        aOptions: AndroidOptions(resetOnError: true),
        iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
      ),
    ),
    ('default', FlutterSecureStorage()),
    (
      'any accessibility',
      FlutterSecureStorage(iOptions: IOSOptions(accessibility: null)),
    ),
    (
      'any accessibility, synced',
      FlutterSecureStorage(
        iOptions: IOSOptions(accessibility: null, synchronizable: true),
      ),
    ),
  ];

  /// The saved access token's key (see AuthSecureStorage).
  static const String _loginKey = 'efactor.auth.access_token';

  @visibleForTesting
  static Future<void> Function()? wipeOverride;

  /// Returns true when earlier-install data was wiped.
  static Future<bool> run() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.containsKey(markerKey)) return false;
      final freshInstall = prefs.getKeys().isEmpty;
      if (freshInstall) {
        await (wipeOverride ?? _wipeKeychain)();
        logDebug('[FRESH_INSTALL] new install: cleared saved sign-in data');
      } else {
        logDebug('[FRESH_INSTALL] existing install: kept saved data');
      }
      await prefs.setBool(markerKey, true);
      return freshInstall;
    } catch (e) {
      // Never block startup; the next launch tries again.
      logDebug('[FRESH_INSTALL] check failed: $e');
      return false;
    }
  }

  static Future<void> _wipeKeychain() async {
    const probe = FlutterSecureStorage();
    Future<String> loginPresent() async {
      try {
        return (await probe.containsKey(key: _loginKey)).toString();
      } catch (e) {
        return 'unknown ($e)';
      }
    }

    final before = await loginPresent();
    for (final (name, store) in _stores) {
      try {
        await store.deleteAll();
      } catch (e) {
        logDebug('[FRESH_INSTALL] wipe ($name) failed: $e');
      }
    }
    logDebug('[FRESH_INSTALL] saved login before wipe: $before, '
        'after: ${await loginPresent()}');
    // Circle Connect Locked chats keys live in their own Keychain area on
    // iOS (Android deletes them with the app).
    try {
      await CircleConnectLockService.instance.deleteAllKeys();
      logDebug('[FRESH_INSTALL] Locked chats keys cleared');
    } catch (e) {
      logDebug('[FRESH_INSTALL] Locked chats keys not cleared: ${e.runtimeType}');
    }
  }
}
