import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/home_sdui/dynamic_home_sdui_page.dart';
import 'package:efactor_sdui/home_sdui/home_sdui_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Bottom tabs from the live Home schema: Home, IoT, Explore (elevated centre
/// button that opens a web page), Grid, Profile. Swiping walks
/// Home ↔ IoT ↔ Grid ↔ Profile and passes over Explore.
class _RecordingState extends HomeSduiState {
  _RecordingState({required super.schema}) : super(accessToken: 'token');

  final List<String> selected = <String>[];

  /// Records the tab and shows it, without running host actions or requests.
  @override
  Future<void> selectTab(int index) async {
    final routeId = bottomNavTabs[index]['routeId']!;
    selected.add(routeId);
    restoreActiveRoute(routeId);
  }
}

class _Counter extends StatefulWidget {
  const _Counter({required this.onInit, required this.onTap});
  final VoidCallback onInit;
  final VoidCallback onTap;
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  Widget build(BuildContext context) => Material(
        child: ListView(
          children: [
            InkWell(
              onTap: widget.onTap,
              child: const SizedBox(height: 200, child: Text('card')),
            ),
            SizedBox(
              height: 100,
              child: ListView(
                key: const ValueKey('row'),
                scrollDirection: Axis.horizontal,
                children: [
                  for (var i = 0; i < 20; i++)
                    SizedBox(width: 120, child: Text('chip $i')),
                ],
              ),
            ),
            const SizedBox(height: 2000),
          ],
        ),
      );
}

void main() {
  late _RecordingState state;
  late int inits;
  late int taps;

  setUp(() {
    inits = 0;
    taps = 0;
    state = _RecordingState(
      schema: jsonDecode(
        File('test/fixtures/home_bottom_nav_schema.json').readAsStringSync(),
      ) as Map<String, dynamic>,
    );
  });

  Future<void> pump(WidgetTester tester, {bool enabled = true}) =>
      tester.pumpWidget(
        MaterialApp(
          home: TabSwipeDetector(
            enabled: enabled,
            state: state,
            child: _Counter(onInit: () => inits++, onTap: () => taps++),
          ),
        ),
      );

  Future<void> swipe(WidgetTester tester, double dx) async {
    await tester.flingFrom(const Offset(400, 500), Offset(dx, 0), 1000);
    await tester.pumpAndSettle();
  }

  testWidgets('walks Home to Profile and back, passing over Explore',
      (tester) async {
    await pump(tester);
    for (var i = 0; i < 4; i++) {
      await swipe(tester, -300);
    }
    expect(state.selected, ['devices', 'grid', 'profile']); // stops at the end
    state.selected.clear();
    for (var i = 0; i < 4; i++) {
      await swipe(tester, 300);
    }
    expect(state.selected, ['grid', 'devices', 'home']);
  });

  test('each live tab resolves to its own index', () {
    final routes = ['home', 'devices', 'applications', 'grid', 'profile'];
    for (var i = 0; i < routes.length; i++) {
      state.restoreActiveRoute(routes[i]);
      expect(state.activeTabIndex, i, reason: routes[i]);
    }
  });

  test('schema swipeable flag overrides elevated', () {
    final items = state.schema['navigation']['items'] as List;
    items[2]['swipeable'] = true;
    expect(state.swipeTargetFrom(1, forward: true), 2);
    items[3]['swipeable'] = false;
    expect(state.swipeTargetFrom(2, forward: true), 4);
  });

  testWidgets('on Grid, card taps work even with finger drift', (tester) async {
    state.restoreActiveRoute('grid');
    await pump(tester);
    await tester.tap(find.text('card'));
    final g = await tester.startGesture(tester.getCenter(find.text('card')));
    await g.moveBy(const Offset(12, 0));
    await g.up();
    await tester.pumpAndSettle();
    expect(taps, 2);
    expect(state.selected, isEmpty);
  });

  testWidgets('sideways rows and vertical scrolling do not switch tabs',
      (tester) async {
    await pump(tester);
    await tester.fling(
        find.byKey(const ValueKey('row')), const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();
    await tester.flingFrom(const Offset(400, 500), const Offset(0, -200), 1000);
    await tester.pumpAndSettle();
    expect(state.selected, isEmpty);
  });

  testWidgets('disabling swipe keeps the page alive and ignores swipes',
      (tester) async {
    await pump(tester);
    await pump(tester, enabled: false);
    await swipe(tester, -300);
    expect(state.selected, isEmpty);
    await pump(tester);
    expect(inits, 1);
  });

  // Same sequence as Grid's Circle Connect card: the tap reveals the shell in
  // the Grid page's own state, then asks the host for fullscreen, which turns
  // swiping off. If that rebuilt the page, the reveal was lost and the card
  // needed a second tap.
  testWidgets('a Grid card that goes fullscreen opens on the first tap',
      (tester) async {
    state.restoreActiveRoute('grid');
    await tester.pumpWidget(
      MaterialApp(
        home: _FullscreenHost(
          wrap: (enabled, child) => TabSwipeDetector(
            enabled: enabled,
            state: state,
            child: child,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Circle Connect'));
    await tester.pumpAndSettle();
    expect(find.text('opened'), findsOneWidget);
    await tester.tap(find.text('opened'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Circle Connect'));
    await tester.pumpAndSettle();
    expect(find.text('opened'), findsOneWidget);
  });
}

class _FullscreenHost extends StatefulWidget {
  const _FullscreenHost({required this.wrap});
  final Widget Function(bool enabled, Widget child) wrap;
  @override
  State<_FullscreenHost> createState() => _FullscreenHostState();
}

class _FullscreenHostState extends State<_FullscreenHost> {
  bool _fullscreen = false;
  @override
  Widget build(BuildContext context) => widget.wrap(
        !_fullscreen,
        _RevealCard(onFullscreen: (v) => setState(() => _fullscreen = v)),
      );
}

class _RevealCard extends StatefulWidget {
  const _RevealCard({required this.onFullscreen});
  final ValueChanged<bool> onFullscreen;
  @override
  State<_RevealCard> createState() => _RevealCardState();
}

class _RevealCardState extends State<_RevealCard> {
  bool _open = false;
  @override
  Widget build(BuildContext context) => Material(
        child: InkWell(
          onTap: () {
            setState(() => _open = !_open);
            widget.onFullscreen(_open);
          },
          child: Center(child: Text(_open ? 'opened' : 'Circle Connect')),
        ),
      );
}
