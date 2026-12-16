import 'dart:convert';

import 'package:efactor_sdui/grid_sdui/grid_notification_grouping.dart';
import 'package:efactor_sdui/grid_sdui/grid_sdui_renderer.dart';
import 'package:efactor_sdui/grid_sdui/grid_sdui_state.dart';
import 'package:efactor_sdui/services/grid_notifications_service.dart';
import 'package:efactor_sdui/services/grid_unread_counts_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Professional message from [name] (newest rows are passed first).
Map<String, dynamic> _profMessage(int id, String name, {bool unread = true}) =>
    <String, dynamic>{
      'id': id,
      '_notificationSpace': 'professional',
      'type': 'new_message',
      'title': 'New message from $name',
      'body': 'msg $id',
      'link': '/grid?view=messages',
      'is_read': unread ? 0 : 1,
      'actor_name': name,
    };

Map<String, dynamic> _circleMessage(int id, String conversationId,
        {bool unread = true}) =>
    <String, dynamic>{
      'id': id,
      '_notificationSpace': 'circle',
      'type': 'circle_chat',
      'category': 'messages',
      'title': 'Chat $conversationId',
      'body': 'chat $id',
      'link': '/index.php/grid-chat/connect?redirect='
          '%2Findex.php%2Fgrid-chat%3Fconversation_id%3D$conversationId',
      'is_read': unread ? 0 : 1,
      'actor_name': 'Person $conversationId',
    };

Map<String, dynamic> _schema() => <String, dynamic>{
      'designTokens': <String, dynamic>{
        'colors': <String, dynamic>{
          'textPrimary': '#0F172A',
          'textSecondary': '#64748B',
          'accent': '#2563EB',
          'onAccent': '#FFFFFF',
          'surface': '#FFFFFF',
          'border': '#E2E8F0',
        },
      },
      'components': <String, dynamic>{
        'grid-explore-section': <String, dynamic>{
          'id': 'grid-explore-section',
          'type': 'section',
          'title': 'Updates',
          'filters': [
            {'id': 'professional', 'label': 'Professional', 'selected': true},
            {'id': 'circle', 'label': 'Chat', 'selected': false},
          ],
          'children': ['grid-explore-row'],
        },
        'grid-explore-row': <String, dynamic>{
          'id': 'grid-explore-row',
          'type': 'responsiveGrid',
          'layout': {'columns': 1, 'columnGap': 8, 'rowGap': 8},
          'children': <String>[],
        },
      },
      'actions': <String, dynamic>{},
    };

List<String> _rowIds(GridSduiState state) =>
    (state.component('grid-explore-row')!['children'] as List)
        .map((e) => e.toString())
        .toList();

int _filterCount(GridSduiState state, String id) {
  final filters =
      state.component('grid-explore-section')!['filters'] as List<dynamic>;
  return (filters.firstWhere((f) => f['id'] == id) as Map)['count'] as int;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GridNotificationsService.instance.notifications.value = const [];
    GridNotificationsService.instance.unreadCount.value = 0;
    GridUnreadCountsService.instance.unreadNotifications.value = 0;
  });

  refreshSoonTests();

  group('GridNotificationGrouping', () {
    test('messages from one sender become one row with the unread count', () {
      final rows = GridNotificationGrouping.groupAndLimit([
        _profMessage(5, 'PK'),
        _profMessage(4, 'PK'),
        _profMessage(3, 'KP'),
        _profMessage(2, 'PK', unread: false),
        _profMessage(1, 'KP'),
      ]);

      expect(rows, hasLength(2));
      expect(rows[0]['id'], 5, reason: 'newest message is shown');
      expect(rows[0][GridNotificationGrouping.groupIdsKey], [5, 4, 2]);
      expect(rows[0][GridNotificationGrouping.unreadMessageCountKey], 2);
      expect(rows[1]['id'], 3);
      expect(rows[1][GridNotificationGrouping.groupIdsKey], [3, 1]);
      expect(rows[1][GridNotificationGrouping.unreadMessageCountKey], 2);
    });

    test('a read newest message still shows the group as unread', () {
      final rows = GridNotificationGrouping.groupAndLimit([
        _profMessage(2, 'PK', unread: false),
        _profMessage(1, 'PK'),
      ]);
      expect(rows.single['is_read'], 0);
      expect(rows.single[GridNotificationGrouping.unreadMessageCountKey], 1);
    });

    test('a sender id wins over the name', () {
      final a = _profMessage(2, 'Pavan')..['actor_id'] = 7;
      final b = _profMessage(1, 'Pavan K')..['actor_id'] = 7;
      expect(GridNotificationGrouping.groupAndLimit([a, b]), hasLength(1));
    });

    test('Circle rows group by the conversation in the link', () {
      final rows = GridNotificationGrouping.groupAndLimit([
        _circleMessage(3, '990131'),
        _circleMessage(2, '555'),
        _circleMessage(1, '990131'),
      ]);
      expect(rows, hasLength(2));
      expect(rows[0][GridNotificationGrouping.groupIdsKey], [3, 1]);
    });

    test('posts, huddles and requests are never grouped', () {
      Map<String, dynamic> row(int id, String type) => <String, dynamic>{
            'id': id,
            '_notificationSpace': 'professional',
            'type': type,
            'title': 'K Pavan Kumar $type',
            'is_read': 0,
            'actor_name': 'K Pavan Kumar',
          };
      final rows = GridNotificationGrouping.groupAndLimit([
        row(4, 'post_created'),
        row(3, 'huddle_started'),
        row(2, 'connection_request'),
        row(1, 'post_like'),
      ]);
      expect(rows, hasLength(4));
      expect(
        rows.any((r) => r.containsKey(GridNotificationGrouping.groupIdsKey)),
        isFalse,
      );
    });

    test('the same person is kept apart in Professional and Chat', () {
      final rows = GridNotificationGrouping.groupAndLimit([
        _profMessage(2, 'PK')..['actor_id'] = 7,
        _circleMessage(1, '9')..['actor_id'] = 7,
      ]);
      expect(rows, hasLength(2));
    });

    test('each tab keeps at most 10 rows; grouped messages still count', () {
      final rows = GridNotificationGrouping.groupAndLimit([
        for (var i = 30; i > 15; i--) _profMessage(i, 'Sender $i'),
        _profMessage(15, 'Sender 30'),
        for (var i = 14; i > 0; i--) _circleMessage(i, 'c$i'),
      ]);
      final prof = rows.where((r) => !GridNotificationGrouping.isCircle(r));
      final circle = rows.where(GridNotificationGrouping.isCircle);
      expect(prof, hasLength(10));
      expect(circle, hasLength(10));
      expect(prof.first[GridNotificationGrouping.groupIdsKey], [30, 15]);
    });
  });

  group('Grid Updates list', () {
    test('cards carry the group ids and count; tabs count the shown rows', () {
      final state = GridSduiState(_schema());
      state.applyNotifications([
        for (var i = 40; i > 0; i--) _profMessage(i, 'P${i % 12}'),
        _circleMessage(100, '1'),
        _circleMessage(99, '1'),
      ]);

      final ids = _rowIds(state);
      expect(ids.where((id) => id.startsWith('grid-notif-')), hasLength(11));
      expect(_filterCount(state, 'professional'), 10);
      expect(_filterCount(state, 'circle'), 1);

      final chat = state.component('grid-notif-100')!;
      expect(chat['notificationIds'], [100, 99]);
      expect(chat['messageCount'], 2);

      // The "new" header badge still counts every unread notification.
      expect(state.component('grid-explore-section')!['badge'], '42 new');
    });

    test('opening a grouped row marks all its messages read', () async {
      final requests = <Map<String, dynamic>>[];
      final rows = [_profMessage(3, 'PK'), _profMessage(2, 'PK')];
      GridNotificationsService.instance.notifications.value = rows;
      final state = GridSduiState(_schema());
      state.applyNotifications(rows);
      state.inAppWebViewOpener = (uri,
              {title,
              clearCache,
              displayMode,
              hideAppBar,
              javaScriptEnabled,
              sharedCookies,
              showAppBar,
              showToolbar}) async =>
          true;

      final card = state.component('grid-notif-3')!;
      expect(card['messageCount'], 2);

      // markRead sends {"ids": [...]}; capture it through a fresh call.
      final client = MockClient((request) async {
        requests.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response(jsonEncode({'success': true}), 200);
      });
      await GridNotificationsService.instance.markRead(
        ids: const [3, 2],
        space: 'professional',
        client: client,
      );
      expect(requests.single['ids'], [3, 2]);

      await state.dispatch(
        'grid-open-notification-item',
        extra: <String, dynamic>{
          'url': card['url'],
          'notificationId': 3,
          'notificationIds': card['notificationIds'],
          'space': 'professional',
          'componentId': 'grid-notif-3',
        },
      );

      final updated = state.component('grid-notif-3')!;
      expect(updated['unread'], isFalse);
      expect(updated['messageCount'], 0);
      expect(
        GridNotificationsService.instance.notifications.value
            .every((r) => r['is_read'] == 1),
        isTrue,
      );
    });

    testWidgets('shows the count bubble only while unread', (tester) async {
      final state = GridSduiState(_schema());
      state.applyNotifications([
        _profMessage(3, 'PK'),
        _profMessage(2, 'PK'),
        _profMessage(1, 'PK'),
        _profMessage(0, 'KP', unread: false),
      ]);
      final renderer = GridSduiRenderer(state);

      Future<void> pump() => tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: Builder(
                    builder: (context) => renderer.buildComponent(
                        context, 'grid-explore-section'),
                  ),
                ),
              ),
            ),
          );

      await pump();
      expect(find.text('New message from PK'), findsOneWidget);
      expect(find.text('New message from KP'), findsOneWidget);
      expect(find.byKey(const ValueKey('grid-notif-message-count')),
          findsOneWidget);
      expect(find.text('3'), findsOneWidget);

      state.applyNotifications([
        _profMessage(3, 'PK', unread: false),
        _profMessage(2, 'PK', unread: false),
        _profMessage(1, 'PK', unread: false),
        _profMessage(0, 'KP', unread: false),
      ]);
      await pump();
      expect(find.byKey(const ValueKey('grid-notif-message-count')),
          findsNothing);
    });
  });
}

void refreshSoonTests() {
  group('GridNotificationsService.refreshSoon', () {
    tearDown(() => GridNotificationsService.instance.refreshRunner = null);

    test('several requests close together reload once, after the delay',
        () async {
      var runs = 0;
      GridNotificationsService.instance.refreshRunner = () async => runs++;

      for (var i = 0; i < 5; i++) {
        GridNotificationsService.instance
            .refreshSoon(delay: const Duration(milliseconds: 40));
      }
      expect(runs, 0, reason: 'waits for the delay');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(runs, 1);

      GridNotificationsService.instance
          .refreshSoon(delay: const Duration(milliseconds: 40));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(runs, 2, reason: 'a later request reloads again');
    });
  });
}
