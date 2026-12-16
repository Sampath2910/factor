import 'dart:convert';

import 'package:efactor_sdui/grid_sdui/grid_sdui_renderer.dart';
import 'package:efactor_sdui/grid_sdui/grid_sdui_state.dart';
import 'package:efactor_sdui/grid_sdui/grid_updates_clear_store.dart';
import 'package:efactor_sdui/services/grid_notifications_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _prof(int id, {String at = '2026-12-15 10:00:00'}) =>
    <String, dynamic>{
      'id': id,
      '_notificationSpace': 'professional',
      'type': 'post_like',
      'title': 'Professional $id',
      'body': 'prof body $id',
      'link': '/grid?view=post',
      'is_read': 0,
      'created_at': at,
    };

Map<String, dynamic> _chat(int id, {String at = '2026-12-15 10:00:00'}) =>
    <String, dynamic>{
      'id': id,
      '_notificationSpace': 'circle',
      'type': 'circle_chat',
      'category': 'messages',
      'title': 'Chat $id',
      'body': 'chat body $id',
      'link': '/index.php/grid-chat?conversation_id=c$id',
      'is_read': 0,
      'created_at': at,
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
          'trailing': {'label': 'View All', 'actionId': 'grid-see-all'},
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
          'children': <String>['grid-explore-professional-message'],
        },
        // Placeholder row the live schema ships.
        'grid-explore-professional-message': <String, dynamic>{
          'id': 'grid-explore-professional-message',
          'type': 'featureCard',
          'style': 'softCard',
          'title': 'Messages',
          'subtitle': 'No new messages',
          'space': 'professional',
          'badge': 'Professional',
          'color': '#7c3aed',
          'layout': {'minHeight': 74, 'height': 74},
          'appearance': {
            'borderRadius': 16,
            'backgroundColor': '#eef2ff',
            'iconSize': 42,
            'titleFontSize': 14.5,
            'subtitleFontSize': 12,
            'padding': 12,
          },
        },
      },
      'actions': <String, dynamic>{},
    };

String _badge(GridSduiState state) =>
    (state.component('grid-explore-section')!['badge'] ?? '').toString();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    GridUpdatesClearStore.instance.resetForTest();
    await GridUpdatesClearStore.instance.load(42);
    GridNotificationsService.instance.notifications.value = const [];
    GridNotificationsService.instance.unreadCount.value = 0;
  });

  tearDown(() {
    // The selected tab is kept in a static map; put it back.
    GridSduiState(_schema()).setSelectedFilter(
        'grid-explore-section', 'professional');
  });

  group('GridUpdatesClearStore', () {
    test('clears one tab only and saves it per user', () async {
      final rows = [_prof(1), _prof(2), _chat(1), _chat(3)];
      await GridUpdatesClearStore.instance.clearSpace('professional', rows);

      final visible = GridUpdatesClearStore.instance.visibleRows(rows);
      expect(visible.map((r) => '${r['_notificationSpace']}-${r['id']}'),
          ['circle-1', 'circle-3']);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('grid.updates.cleared.42.circle'), isNull);
      final saved = jsonDecode(
          prefs.getString('grid.updates.cleared.42.professional')!) as Map;
      expect((saved['rows'] as Map).keys, containsAll(<String>['1', '2']));
    });

    test('a cleared row comes back when it gets newer', () async {
      await GridUpdatesClearStore.instance
          .clearSpace('chat', [_chat(7, at: '2026-12-15 10:00:00')]);
      final store = GridUpdatesClearStore.instance;
      expect(store.isCleared(_chat(7, at: '2026-12-15 10:00:00')), isTrue);
      expect(store.isCleared(_chat(7, at: '2026-12-15 09:00:00')), isTrue);
      expect(store.isCleared(_chat(7, at: '2026-12-15 10:05:00')), isFalse);
      // A new row with a new id is never hidden.
      expect(store.isCleared(_chat(8)), isFalse);
    });

    test('saved choices are read back for the same user only', () async {
      await GridUpdatesClearStore.instance
          .clearSpace('professional', [_prof(1)]);
      GridUpdatesClearStore.instance.resetForTest();

      await GridUpdatesClearStore.instance.load(42);
      expect(GridUpdatesClearStore.instance.isCleared(_prof(1)), isTrue);
      expect(GridUpdatesClearStore.instance.hasClearedSpace('professional'),
          isTrue);

      await GridUpdatesClearStore.instance.load(7);
      expect(GridUpdatesClearStore.instance.isCleared(_prof(1)), isFalse);
      expect(GridUpdatesClearStore.instance.hasClearedSpace('professional'),
          isFalse);
    });
  });

  group('Clear All in Grid Updates', () {
    Future<GridSduiState> pumpGrid(WidgetTester tester) async {
      final rows = [_prof(2), _chat(5), _prof(1), _chat(4)];
      GridNotificationsService.instance.notifications.value = rows;
      final state = GridSduiState(_schema());
      state.applyNotifications(rows);
      final renderer = GridSduiRenderer(state);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ListenableBuilder(
                listenable: state,
                builder: (context, _) =>
                    renderer.buildComponent(context, 'grid-explore-section'),
              ),
            ),
          ),
        ),
      );
      return state;
    }

    testWidgets('red Clear All sits beside View All', (tester) async {
      await pumpGrid(tester);
      expect(find.text('View All'), findsOneWidget);
      final clearAll = find.byKey(const ValueKey('grid-updates-clear-all'));
      expect(clearAll, findsOneWidget);
      final text = tester.widget<Text>(
          find.descendant(of: clearAll, matching: find.text('Clear All')));
      expect(text.style?.color, const Color(0xFFDC2626));
    });

    testWidgets('clears only the selected tab and hides the placeholder',
        (tester) async {
      final state = await pumpGrid(tester);
      expect(find.text('Professional 2'), findsWidgets);
      expect(find.text('No new messages'), findsOneWidget);
      expect(_badge(state), '4 new');

      await tester.tap(find.byKey(const ValueKey('grid-updates-clear-all')));
      await tester.pumpAndSettle();

      expect(find.text('Professional 2'), findsNothing);
      expect(find.text('Professional 1'), findsNothing);
      expect(find.text('No new messages'), findsNothing);
      expect(find.text('No activity found for this category.'), findsOneWidget);
      // Badge counts only what is still listed (the 2 Chat rows).
      expect(_badge(state), '2 new');

      // Chat tab is untouched.
      state.setSelectedFilter('grid-explore-section', 'circle');
      await tester.pumpAndSettle();
      expect(find.text('Chat 5'), findsWidgets);
      expect(find.text('Chat 4'), findsWidgets);

      // Clearing Chat as well empties both tabs and the badge.
      await tester.tap(find.byKey(const ValueKey('grid-updates-clear-all')));
      await tester.pumpAndSettle();
      expect(find.text('Chat 5'), findsNothing);
      expect(_badge(state), '');
    });

    testWidgets('a new message after Clear All shows up', (tester) async {
      final state = await pumpGrid(tester);
      await tester.tap(find.byKey(const ValueKey('grid-updates-clear-all')));
      await tester.pumpAndSettle();
      expect(find.text('Professional 2'), findsNothing);

      final newer = [
        _prof(3, at: '2026-12-15 11:00:00'),
        _prof(2),
        _chat(5),
        _prof(1),
        _chat(4),
      ];
      GridNotificationsService.instance.notifications.value = newer;
      state.applyNotifications(newer);
      await tester.pumpAndSettle();
      expect(find.text('Professional 3'), findsWidgets);
      expect(find.text('Professional 2'), findsNothing);
      expect(_badge(state), '3 new');
    });
  });
}
