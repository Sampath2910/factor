import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/grid_sdui/ios_edge_swipe_back.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GridInAppWebViewPage.usesNativeBackBar', () {
    bool bar({
      bool showAppBar = false,
      bool isIOS = true,
      bool keepAlive = false,
      bool circle = false,
    }) =>
        GridInAppWebViewPage.usesNativeBackBar(
          showAppBar: showAppBar,
          isIOS: isIOS,
          keepAliveHosted: keepAlive,
          isCircleConnect: circle,
        );

    test('iOS route-pushed page (Drive, Grid module, Home tile, link) shows it',
        () {
      expect(bar(), isTrue);
    });

    test('Android keeps full screen (system back exists)', () {
      expect(bar(isIOS: false), isFalse);
    });

    test('iOS keep-alive page (Professional Space / Circle Connect) stays full',
        () {
      expect(bar(keepAlive: true), isFalse);
      expect(bar(keepAlive: true, circle: true), isFalse);
    });

    test('iOS route-pushed Circle Connect keeps its own header', () {
      expect(bar(circle: true), isFalse);
    });

    test('showAppBar true always shows it', () {
      expect(bar(showAppBar: true, isIOS: false), isTrue);
      expect(bar(showAppBar: true, keepAlive: true, circle: true), isTrue);
    });
  });

  group('IosEdgeSwipeBack', () {
    Future<List<String>> pump(WidgetTester tester) async {
      final events = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                Center(
                  child: ElevatedButton(
                    onPressed: () => events.add('content-tap'),
                    child: const Text('content'),
                  ),
                ),
                Positioned.fill(
                  child: IosEdgeSwipeBack(onBack: () => events.add('back')),
                ),
              ],
            ),
          ),
        ),
      );
      return events;
    }

    testWidgets('swipe from the left edge past the distance runs back once',
        (tester) async {
      final events = await pump(tester);
      await tester.timedDragFrom(
        const Offset(4, 300),
        const Offset(120, 0),
        const Duration(milliseconds: 600),
      );
      await tester.pumpAndSettle();
      expect(events, <String>['back']);
    });

    testWidgets('short slow swipe does not run back', (tester) async {
      final events = await pump(tester);
      await tester.timedDragFrom(
        const Offset(4, 300),
        const Offset(30, 0),
        const Duration(milliseconds: 800),
      );
      await tester.pumpAndSettle();
      expect(events, isEmpty);
    });

    testWidgets('short fast fling runs back', (tester) async {
      final events = await pump(tester);
      await tester.flingFrom(const Offset(4, 300), const Offset(60, 0), 1000);
      await tester.pumpAndSettle();
      expect(events, <String>['back']);
    });

    testWidgets('leftward swipe does not run back', (tester) async {
      final events = await pump(tester);
      await tester.flingFrom(const Offset(12, 300), const Offset(-40, 0), 1500);
      await tester.pumpAndSettle();
      expect(events, isEmpty);
    });

    testWidgets('swipe starting away from the edge is not caught',
        (tester) async {
      final events = await pump(tester);
      await tester.timedDragFrom(
        const Offset(100, 300),
        const Offset(150, 0),
        const Duration(milliseconds: 600),
      );
      await tester.pumpAndSettle();
      expect(events, isEmpty);
    });

    testWidgets('content under the overlay still gets taps', (tester) async {
      final events = await pump(tester);
      await tester.tap(find.text('content'));
      await tester.pumpAndSettle();
      expect(events, <String>['content-tap']);
    });
  });
}
