import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Android backup for opening Circle Connect offline when no downloaded offline
/// shell is stored: the live URL is loaded so the Circle Connect service worker
/// can serve the page it cached itself.
///
/// Two checks keep that safe:
///  - [isAvailableFor]: the web cache and its chat database are shared by every
///    account on the device, so the backup is only used for the account that
///    last opened Circle Connect online. Logout removes the record (all
///    `grid.` preferences are cleared).
///  - [isCircleConnectPageJs]: the Professional Space service worker also
///    covers the Circle Connect path and can answer with its own page.
class GridChatOfflineBackup {
  GridChatOfflineBackup._();

  static const String openedUserKey = 'grid.circle_connect_opened_user_id';

  /// True only when the document is the Circle Connect app itself, not
  /// Professional Space, a sign-in page or an offline placeholder.
  static const String isCircleConnectPageJs = '''
(function() {
  try {
    return !!document.querySelector('script[src*="/grid-chat/assets/"]');
  } catch (e) { return false; }
})()''';

  /// As [isCircleConnectPageJs], but false for a page the service worker served
  /// from its cache (it sets this marker on every cached page).
  static const String isLiveCircleConnectPageJs = '''
(function() {
  try {
    return window.__GRID_CHAT_OFFLINE_SHELL__ !== true &&
      !!document.querySelector('script[src*="/grid-chat/assets/"]');
  } catch (e) { return false; }
})()''';

  static bool isTrue(Object? jsResult) =>
      jsResult == true ||
      jsResult?.toString().replaceAll('"', '').trim().toLowerCase() == 'true';

  static Future<void> markOpenedOnline(int? userId) async {
    if (userId == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(openedUserKey, userId);
    } catch (e) {
      debugPrint('[GridChatOfflineBackup] mark error: $e');
    }
  }

  static Future<bool> isAvailableFor(int? userId) async {
    if (userId == null) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getInt(openedUserKey) == userId;
    } catch (e) {
      debugPrint('[GridChatOfflineBackup] read error: $e');
      return false;
    }
  }
}
