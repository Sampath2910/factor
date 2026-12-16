import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'grid_notification_grouping.dart';

/// Remembers which Grid Updates rows the user removed with "Clear All".
///
/// Same idea as the web Grid (`grid.updates.cleared.<userId>.<space>`):
/// - Local only: nothing is sent to the server and rows are not marked read.
/// - One list per user and per tab (`professional` / `circle`).
/// - A cleared row stays hidden only while its `created_at` is unchanged or
///   older. Circle Connect keeps one row per chat and updates it in place, so
///   a new message in a cleared chat shows up again.
/// - Keys start with `grid.`, so logout (AppCacheManager) removes them.
class GridUpdatesClearStore {
  GridUpdatesClearStore._();

  static final GridUpdatesClearStore instance = GridUpdatesClearStore._();

  static const String professional = 'professional';
  static const String circle = 'circle';

  /// Bumped after every load or clear so the Grid list can redraw.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  String _userKey = '';

  /// space -> (row id -> created_at seen when it was cleared)
  final Map<String, Map<String, String>> _cleared =
      <String, Map<String, String>>{};

  /// Tabs the user has cleared at least once (hides schema placeholders).
  final Set<String> _clearedSpaces = <String>{};

  static String prefsKey(String userKey, String space) =>
      'grid.updates.cleared.$userKey.$space';

  /// `circle` / `chat` -> `circle`, everything else -> `professional`.
  static String normalizeSpace(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    return value == circle || value == 'chat' ? circle : professional;
  }

  static String spaceOf(Map<String, dynamic> row) =>
      GridNotificationGrouping.isCircle(row) ? circle : professional;

  bool hasClearedSpace(String space) =>
      _clearedSpaces.contains(normalizeSpace(space));

  /// Reads the saved lists for [userId]. Safe to call again (for example after
  /// logout and login as the same user).
  Future<void> load(Object? userId) async {
    final userKey = userId?.toString().trim() ?? '';
    try {
      final prefs = await SharedPreferences.getInstance();
      final loaded = <String, Map<String, String>>{};
      final spaces = <String>{};
      if (userKey.isNotEmpty) {
        for (final space in const <String>[professional, circle]) {
          final raw = prefs.getString(prefsKey(userKey, space));
          if (raw == null || raw.isEmpty) continue;
          final decoded = jsonDecode(raw);
          if (decoded is! Map) continue;
          spaces.add(space);
          final rows = decoded['rows'];
          if (rows is Map) {
            loaded[space] = rows.map(
              (key, value) =>
                  MapEntry(key.toString(), value?.toString() ?? ''),
            );
          }
        }
      }
      _userKey = userKey;
      _cleared
        ..clear()
        ..addAll(loaded);
      _clearedSpaces
        ..clear()
        ..addAll(spaces);
    } catch (e) {
      debugPrint('[GridUpdatesClearStore] load error: $e');
      _userKey = userKey;
      _cleared.clear();
      _clearedSpaces.clear();
    }
    revision.value++;
  }

  /// True when [row] was cleared and has not changed since.
  bool isCleared(Map<String, dynamic> row) {
    final space = spaceOf(row);
    final id = row['id']?.toString().trim() ?? '';
    if (id.isEmpty) return false;
    final stored = _cleared[space]?[id];
    if (stored == null) return false;
    final current = row['created_at']?.toString().trim() ?? '';
    if (current.isEmpty || current == stored) return true;
    final currentTime = DateTime.tryParse(current);
    final storedTime = DateTime.tryParse(stored);
    if (currentTime == null || storedTime == null) return false;
    return !currentTime.isAfter(storedTime);
  }

  /// Rows the user has not cleared.
  List<Map<String, dynamic>> visibleRows(List<Map<String, dynamic>> rows) {
    if (_cleared.isEmpty) return rows;
    return rows.where((row) => !isCleared(row)).toList();
  }

  /// Clears every row of [space] in [rows] (all fetched rows, not only the
  /// ones shown) and saves the list for the current user.
  Future<void> clearSpace(
    String space,
    List<Map<String, dynamic>> rows,
  ) async {
    final target = normalizeSpace(space);
    final entries = Map<String, String>.from(
      _cleared[target] ?? const <String, String>{},
    );
    for (final row in rows) {
      if (spaceOf(row) != target) continue;
      final id = row['id']?.toString().trim() ?? '';
      if (id.isEmpty) continue;
      entries[id] = row['created_at']?.toString().trim() ?? '';
    }
    _cleared[target] = entries;
    _clearedSpaces.add(target);
    revision.value++;

    if (_userKey.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        prefsKey(_userKey, target),
        jsonEncode(<String, dynamic>{
          'rows': entries,
          'clearedAt': DateTime.now().millisecondsSinceEpoch,
        }),
      );
    } catch (e) {
      debugPrint('[GridUpdatesClearStore] save error: $e');
    }
  }

  @visibleForTesting
  void resetForTest() {
    _userKey = '';
    _cleared.clear();
    _clearedSpaces.clear();
  }
}
