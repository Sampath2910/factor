import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'json_http.dart' show logDebug;

/// Names from the phone's contacts for Circle Connect (No. 5, agreed with the
/// Circle Connect team, 31 Dec 2026):
/// - `status` / `request` / `getPage` / `openSettings` go to native
///   (`tech.efactor/cc_contacts`). The system question shows only when the
///   page calls `request()`, never at app start.
/// - `getPage` gives only name + phone numbers, never saved by the app.
/// - `setNames({accountId, names})`: GRID ID -> saved name, stored privately
///   for that account (accountId = the user's own GRID ID) and used for
///   notifications and the ringing screen. Deleted on logout.
/// - Never sent to a server, never logged.
class CircleConnectContactsService {
  CircleConnectContactsService._();

  static final CircleConnectContactsService instance =
      CircleConnectContactsService._();

  static const MethodChannel _channel = MethodChannel('tech.efactor/cc_contacts');

  /// SharedPreferences keys (native rings read them too:
  /// Android `FlutterSharedPreferences` / iOS `UserDefaults`, prefix "flutter.").
  static const String namesKeyPrefix = 'cc_contact_names.';
  static const String activeAccountKey = 'cc_contact_names_active';

  /// At most one "contacts changed" event per 30 s (Circle Connect rule).
  static const Duration changeInterval = Duration(seconds: 30);

  final StreamController<void> _changed = StreamController<void>.broadcast();
  Stream<void> get changed => _changed.stream;
  DateTime? _lastChangeSent;
  Timer? _pendingChange;
  bool _handlerSet = false;

  /// In-memory copy of the active account's names (GRID ID -> name), for the
  /// synchronous call path. Loaded by [loadCache] and on every [setNames].
  Map<String, String> _cache = const <String, String>{};

  @visibleForTesting
  Future<Object?> Function(String method, [Object? arguments])? invokeOverride;

  Future<Object?> _invoke(String method, [Object? arguments]) {
    final override = invokeOverride;
    if (override != null) return override(method, arguments);
    _ensureHandler();
    return _channel.invokeMethod<Object?>(method, arguments);
  }

  void _ensureHandler() {
    if (_handlerSet) return;
    _handlerSet = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'contactsChanged') noteChanged();
      return null;
    });
  }

  // ------------------------------------------------------------ page calls

  /// `{permission: granted | limited | denied | not_asked}`. Never asks.
  Future<Map<String, dynamic>> status() async =>
      <String, dynamic>{'permission': await _permission('status')};

  /// Shows the system question when it is still possible.
  Future<Map<String, dynamic>> request() async =>
      <String, dynamic>{'permission': await _permission('request')};

  Future<String> _permission(String method) async {
    try {
      final value = (await _invoke(method))?.toString() ?? '';
      const known = <String>{'granted', 'limited', 'denied', 'not_asked'};
      return known.contains(value) ? value : 'denied';
    } catch (_) {
      return 'denied';
    }
  }

  /// `{total, contacts: [{name, phones}]}`. Throws `denied` without permission.
  Future<Map<String, dynamic>> getPage({required int offset, required int limit}) async {
    final raw = await _invoke('getPage', <String, Object>{
      'offset': offset < 0 ? 0 : offset,
      'limit': limit.clamp(1, 1000),
    });
    if (raw is! Map) throw const ContactsError('denied');
    if (raw['error'] != null) throw ContactsError(raw['error'].toString());
    final contacts = <Map<String, dynamic>>[];
    for (final c in (raw['contacts'] as List?) ?? const <Object?>[]) {
      if (c is! Map) continue;
      final name = c['name']?.toString().trim() ?? '';
      final phones = ((c['phones'] as List?) ?? const <Object?>[])
          .map((p) => p?.toString().trim() ?? '')
          .where((p) => p.isNotEmpty)
          .toList();
      if (name.isEmpty || phones.isEmpty) continue;
      contacts.add(<String, dynamic>{'name': name, 'phones': phones});
    }
    return <String, dynamic>{
      'total': (raw['total'] as num?)?.toInt() ?? contacts.length,
      'contacts': contacts,
    };
  }

  Future<Map<String, dynamic>> openSettings() async {
    try {
      await _invoke('openSettings');
    } catch (_) {}
    return const <String, dynamic>{'success': true};
  }

  /// Saves GRID ID -> name for [accountId]; replaces the whole list; an empty
  /// list deletes it.
  Future<Map<String, dynamic>> setNames(String accountId, Map names) async {
    final id = accountId.trim();
    if (id.isEmpty) throw const ContactsError('failed');
    final clean = <String, String>{};
    names.forEach((key, value) {
      final gridId = key?.toString().trim() ?? '';
      final name = value?.toString().trim() ?? '';
      if (gridId.isNotEmpty && name.isNotEmpty) clean[gridId] = name;
    });
    final prefs = await SharedPreferences.getInstance();
    if (clean.isEmpty) {
      await prefs.remove('$namesKeyPrefix$id');
      if (prefs.getString(activeAccountKey) == id) {
        await prefs.remove(activeAccountKey);
      }
      _cache = const <String, String>{};
    } else {
      await prefs.setString('$namesKeyPrefix$id', jsonEncode(clean));
      await prefs.setString(activeAccountKey, id);
      _cache = clean;
    }
    logDebug('[CC_CONTACTS] setNames count=${clean.length}');
    return const <String, dynamic>{'success': true};
  }

  // ------------------------------------------------------------ names

  /// Loads the active account's names into memory (call at startup).
  Future<void> loadCache() async {
    try {
      _cache = await _readActiveNames(await SharedPreferences.getInstance());
    } catch (_) {}
  }

  static Future<Map<String, String>> _readActiveNames(SharedPreferences prefs) async {
    final account = prefs.getString(activeAccountKey) ?? '';
    if (account.isEmpty) return const <String, String>{};
    final raw = prefs.getString('$namesKeyPrefix$account');
    if (raw == null || raw.isEmpty) return const <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String, String>{};
      return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
    } catch (_) {
      return const <String, String>{};
    }
  }

  /// Saved name for [gridId] from memory, or null (synchronous call path).
  String? savedNameSync(Object? gridId) {
    final id = gridId?.toString().trim() ?? '';
    if (id.isEmpty) return null;
    final name = _cache[id];
    return (name == null || name.isEmpty) ? null : name;
  }

  /// Saved name for [gridId], reading storage (background isolates too).
  static Future<String?> savedName(Object? gridId) async {
    final id = gridId?.toString().trim() ?? '';
    if (id.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final name = (await _readActiveNames(prefs))[id];
      return (name == null || name.isEmpty) ? null : name;
    } catch (_) {
      return null;
    }
  }

  /// Logout / another account: delete every saved list.
  Future<void> clearAll() async {
    _cache = const <String, String>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys().toList()) {
        if (key.startsWith(namesKeyPrefix) || key == activeAccountKey) {
          await prefs.remove(key);
        }
      }
    } catch (_) {}
  }

  // ------------------------------------------------------------ changes

  /// The phone's contacts or the permission changed: tell the page, at most
  /// once per [changeInterval].
  void noteChanged() {
    final now = DateTime.now();
    final last = _lastChangeSent;
    if (last == null || now.difference(last) >= changeInterval) {
      _lastChangeSent = now;
      _changed.add(null);
      return;
    }
    _pendingChange ??= Timer(changeInterval - now.difference(last), () {
      _pendingChange = null;
      _lastChangeSent = DateTime.now();
      _changed.add(null);
    });
  }

  String? _lastPermission;

  /// App back in front: if the permission changed meanwhile, that's a change.
  Future<void> checkOnResume() async {
    final now = await _permission('status');
    if (_lastPermission != null && _lastPermission != now) noteChanged();
    _lastPermission = now;
  }

  @visibleForTesting
  void resetForTesting() {
    _cache = const <String, String>{};
    _lastChangeSent = null;
    _pendingChange?.cancel();
    _pendingChange = null;
    _lastPermission = null;
    invokeOverride = null;
  }
}

class ContactsError implements Exception {
  const ContactsError(this.code);

  /// denied | failed
  final String code;

  @override
  String toString() => 'ContactsError($code)';
}
