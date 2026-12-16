/// Shapes the Grid page Updates list (Professional and Chat tabs).
///
/// - Message rows from the same sender in the same tab become one row: the
///   newest message, plus `_groupIds` (every notification id in the group)
///   and `_unreadMessageCount` (how many of them are unread).
/// - Other rows (posts, huddles, connection requests...) are kept as they are.
/// - Each tab keeps at most [maxRowsPerSpace] rows.
///
/// Rows must already be sorted newest first, which is how
/// GridNotificationsService.fetchNotifications returns them.
class GridNotificationGrouping {
  GridNotificationGrouping._();

  static const int maxRowsPerSpace = 10;

  static const String groupIdsKey = '_groupIds';
  static const String unreadMessageCountKey = '_unreadMessageCount';

  /// Same rule GridSduiState.applyNotifications uses to pick the tab.
  static bool isCircle(Map<String, dynamic> row) {
    final source = row['_notificationSpace']?.toString().trim().toLowerCase();
    if (source == 'circle' || source == 'chat') return true;
    if (source == 'professional') return false;
    final type = (row['type'] ?? '').toString().toLowerCase();
    final link = (row['link'] ?? '').toString();
    return type.contains('circle') ||
        type.contains('chat') ||
        link.contains('grid-chat') ||
        link.contains('/chat');
  }

  static bool isUnread(Map<String, dynamic> row) {
    final isRead = row['is_read'];
    return isRead == 0 || isRead == false || isRead == '0';
  }

  /// A chat message (not a post, like, huddle or connection request).
  static bool isMessage(Map<String, dynamic> row) {
    final type = (row['type'] ?? '').toString().trim().toLowerCase();
    final category = (row['category'] ?? '').toString().trim().toLowerCase();
    if (category == 'messages' || category == 'message') return true;
    if (type.contains('message')) return true;
    // Circle Connect sends chat messages as type `circle_chat`.
    return type == 'chat' || type == 'circle_chat';
  }

  /// Who sent the message, or null when the row does not say.
  static String? senderKey(Map<String, dynamic> row) {
    for (final key in const <String>[
      'actor_id',
      'sender_id',
      'from_user_id',
      'actor_user_id',
    ]) {
      final value = _text(row[key]);
      if (value != null) return 'user:$value';
    }
    for (final key in const <String>['conversation_id', 'peer_id']) {
      final value = _text(row[key]);
      if (value != null) return '$key:$value';
    }
    final fromLink = _keyFromLink(row['link']?.toString());
    if (fromLink != null) return fromLink;
    final name = _text(row['actor_name']);
    if (name != null) return 'name:${name.toLowerCase()}';
    return null;
  }

  static List<Map<String, dynamic>> groupAndLimit(
    List<Map<String, dynamic>> rows, {
    int maxPerSpace = maxRowsPerSpace,
  }) {
    final result = <Map<String, dynamic>>[];
    final groupIndex = <String, int>{};
    final shownPerSpace = <bool, int>{true: 0, false: 0};

    for (final row in rows) {
      final circle = isCircle(row);
      final sender = isMessage(row) ? senderKey(row) : null;
      final groupKey = sender == null ? null : '${circle ? 'c' : 'p'}|$sender';

      if (groupKey != null && groupIndex.containsKey(groupKey)) {
        final group = result[groupIndex[groupKey]!];
        (group[groupIdsKey] as List).add(row['id']);
        if (isUnread(row)) {
          group[unreadMessageCountKey] =
              (group[unreadMessageCountKey] as int) + 1;
          // The group is unread if any of its messages is.
          group['is_read'] = 0;
        }
        continue;
      }

      if (shownPerSpace[circle]! >= maxPerSpace) continue;
      shownPerSpace[circle] = shownPerSpace[circle]! + 1;

      if (groupKey == null) {
        result.add(row);
        continue;
      }
      final group = Map<String, dynamic>.from(row);
      group[groupIdsKey] = <dynamic>[row['id']];
      group[unreadMessageCountKey] = isUnread(row) ? 1 : 0;
      groupIndex[groupKey] = result.length;
      result.add(group);
    }
    return result;
  }

  static String? _text(dynamic value) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty || text == 'null' ? null : text;
  }

  /// Reads a conversation or peer id from the row link, including a link
  /// that carries its target inside an encoded `redirect` parameter.
  static String? _keyFromLink(String? link) {
    var current = link?.trim() ?? '';
    for (var depth = 0; depth < 3 && current.isNotEmpty; depth++) {
      final uri = Uri.tryParse(current);
      if (uri == null) return null;
      final params = uri.queryParameters;
      for (final key in const <String>['conversation_id', 'conversation']) {
        final value = _text(params[key]);
        if (value != null) return 'conversation_id:$value';
      }
      for (final key in const <String>['peer', 'peer_id', 'user', 'user_id']) {
        final value = _text(params[key]);
        if (value != null) return 'user:$value';
      }
      current = params['redirect'] ?? params['redirect_url'] ?? '';
    }
    return null;
  }
}
