import 'package:efactor_sdui/home_sdui/home_sdui_renderer.dart';
import 'package:efactor_sdui/home_sdui/home_sdui_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

Map<String, dynamic> _schema(Map<String, dynamic> face) => <String, dynamic>{
      'designTokens': <String, dynamic>{
        'colors': <String, dynamic>{
          'surface': '#151b2e',
          'textPrimary': '#ffffff',
          'textSecondary': '#94a3b8',
          'welcomeText': '#ffffff',
        },
        'radius': <String, dynamic>{'card': 16.0},
        'spacing': <String, dynamic>{'sm': 8.0, 'xs': 4.0, 'xxs': 2.0},
        'typography': <String, dynamic>{
          'cardTitle': <String, dynamic>{
            'fontSize': 12.0,
            'fontWeight': 800,
            'maxLines': 1,
            'overflow': 'clip',
          },
          'cardSubtitle': <String, dynamic>{
            'fontSize': 9.0,
            'fontWeight': 700,
            'maxLines': 1,
            'overflow': 'clip',
          },
          'pageTitle': <String, dynamic>{'fontSize': 18.0},
          'statValue': <String, dynamic>{'fontSize': 14.0, 'fontWeight': 700},
        },
      },
      'components': <String, dynamic>{
        'tile': <String, dynamic>{
          'id': 'tile',
          'type': 'rotatingFaceCard',
          'faces': <dynamic>[face],
        },
      },
    };

Future<void> _pumpTile(WidgetTester tester, Map<String, dynamic> face) async {
  final state = HomeSduiState(schema: _schema(face), accessToken: 'test');
  final renderer = HomeSduiRenderer(state);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 200,
            height: 200,
            child: Builder(
              builder: (context) => renderer.buildComponent(context, 'tile'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('HomeLiveClockText', () {
    Future<void> pumpClock(
      WidgetTester tester, {
      required DateTime Function() now,
      bool use24h = false,
    }) {
      return tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(alwaysUse24HourFormat: use24h),
            child: Scaffold(
              body: HomeLiveClockText(fallback: 'FALLBACK', now: now),
            ),
          ),
        ),
      );
    }

    testWidgets('shows device time in 12-hour format', (tester) async {
      await pumpClock(tester, now: () => DateTime(2026, 12, 25, 17, 29, 10));
      expect(find.text('5:29 PM'), findsOneWidget);
      expect(find.text('FALLBACK'), findsNothing);
    });

    testWidgets('follows the phone 24-hour setting', (tester) async {
      await pumpClock(
        tester,
        now: () => DateTime(2026, 12, 25, 17, 29, 10),
        use24h: true,
      );
      expect(find.text('17:29'), findsOneWidget);
    });

    testWidgets('updates when the minute changes', (tester) async {
      var now = DateTime(2026, 12, 25, 17, 29, 50);
      await pumpClock(tester, now: () => now);
      expect(find.text('5:29 PM'), findsOneWidget);

      now = DateTime(2026, 12, 25, 17, 30, 0);
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('5:30 PM'), findsOneWidget);
      expect(find.text('5:29 PM'), findsNothing);
    });
  });

  group('HomeLiveClockText schema formats and date', () {
    Future<void> pump(
      WidgetTester tester, {
      required DateTime Function() now,
      bool showDate = false,
      String? format,
      bool use24h = false,
    }) {
      return tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(alwaysUse24HourFormat: use24h),
            child: Scaffold(
              body: HomeLiveClockText(
                fallback: 'FALLBACK',
                showDate: showDate,
                format: format,
                now: now,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('schema timeFormat hh:mm a is used', (tester) async {
      await pump(tester,
          now: () => DateTime(2026, 12, 30, 15, 30, 5), format: 'hh:mm a');
      expect(find.text('03:30 PM'), findsOneWidget);
    });

    testWidgets('schema timeFormat wins over the phone 24-hour setting',
        (tester) async {
      await pump(tester,
          now: () => DateTime(2026, 12, 30, 15, 30, 5),
          format: 'hh:mm a',
          use24h: true);
      expect(find.text('03:30 PM'), findsOneWidget);
    });

    testWidgets('schema dateFormat EEE, MMM d shows the phone date',
        (tester) async {
      await pump(tester,
          now: () => DateTime(2026, 12, 30, 9, 0),
          showDate: true,
          format: 'EEE, MMM d');
      expect(find.text('Wed, Dec 30'), findsOneWidget);
      expect(find.text('FALLBACK'), findsNothing);
    });

    testWidgets('date changes at midnight', (tester) async {
      var now = DateTime(2026, 12, 30, 23, 59, 50);
      await pump(tester,
          now: () => now, showDate: true, format: 'EEE, MMM d');
      expect(find.text('Wed, Dec 30'), findsOneWidget);
      now = DateTime(2026, 12, 31, 0, 0, 0);
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('Thu, Dec 31'), findsOneWidget);
    });

    testWidgets('date refreshes when the app comes back to the foreground',
        (tester) async {
      var now = DateTime(2026, 12, 30, 21, 0);
      await pump(tester,
          now: () => now, showDate: true, format: 'EEE, MMM d');
      expect(find.text('Wed, Dec 30'), findsOneWidget);
      // Phone asleep overnight: no timer ran; the app is opened next morning.
      now = DateTime(2026, 12, 31, 8, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('Thu, Dec 31'), findsOneWidget);
    });

    testWidgets('time refreshes when the app comes back to the foreground',
        (tester) async {
      var now = DateTime(2026, 12, 30, 15, 30, 5);
      await pump(tester, now: () => now, format: 'hh:mm a');
      now = DateTime(2026, 12, 30, 18, 45, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('06:45 PM'), findsOneWidget);
    });

    testWidgets('no dateFormat: medium date', (tester) async {
      await pump(tester,
          now: () => DateTime(2026, 12, 30, 9, 0), showDate: true);
      expect(find.text('Wed, Dec 30'), findsOneWidget);
    });

    testWidgets('empty format: default time (phone setting)', (tester) async {
      await pump(tester,
          now: () => DateTime(2026, 12, 30, 15, 30), format: '  ');
      expect(find.text('3:30 PM'), findsOneWidget);
    });
  });

  group('Home date tile (schema shape, 30 Dec 2026)', () {
    Map<String, dynamic> face(String liveSource) => <String, dynamic>{
          'id': 'user-modules-face-1',
          'type': 'mixed',
          'title': 'Fri, Dec 25',
          'subtitle': 'Today',
          'liveSource': liveSource,
          'titleBinding': <String, dynamic>{
            r'$state': 'local.$liveSource',
            'fallback': 'Fri, Dec 25',
          },
          if (liveSource == 'date') 'dateFormat': 'EEE, MMM d',
          if (liveSource == 'time') 'timeFormat': 'hh:mm a',
          'contentLayout': <String, dynamic>{
            'primaryField': 'title',
            'secondaryField': 'subtitle',
          },
          'appearance': <String, dynamic>{'backgroundColor': '#151b2e'},
        };

    testWidgets('an old cached snapshot date is replaced by today',
        (tester) async {
      await _pumpTile(tester, face('date'));
      final today = DateFormat('EEE, MMM d').format(DateTime.now());
      expect(find.byType(HomeLiveClockText), findsOneWidget);
      expect(find.text(today), findsOneWidget);
      if (today != 'Fri, Dec 25') {
        expect(find.text('Fri, Dec 25'), findsNothing);
      }
      expect(find.text('Today'), findsOneWidget);
    });

    testWidgets('time tile uses the schema timeFormat', (tester) async {
      await _pumpTile(tester, face('time'));
      expect(
        find.textContaining(RegExp(r'^\d{2}:\d{2} (AM|PM)$')),
        findsOneWidget,
      );
    });

    testWidgets('weather / news tiles are not turned into clocks',
        (tester) async {
      await _pumpTile(tester, <String, dynamic>{
        ...face('weather'),
        'title': 'Sunny 28°',
      });
      expect(find.byType(HomeLiveClockText), findsNothing);
      expect(find.text('Sunny 28°'), findsOneWidget);
    });
  });

  group('Home face title / value / subtitle', () {
    testWidgets(
        'secondaryField subtitle: value repeating the title is not drawn twice',
        (tester) async {
      await _pumpTile(tester, <String, dynamic>{
        'id': 'face-0',
        'type': 'mixed',
        'title': 'Fri, Dec 25',
        'subtitle': 'Today',
        'liveSource': 'date',
        'value': 'Fri, Dec 25',
        'contentLayout': <String, dynamic>{
          'primaryField': 'title',
          'secondaryField': 'subtitle',
        },
        'appearance': <String, dynamic>{'backgroundColor': '#151b2e'},
      });

      // liveSource "date": today's date is shown once (title), and the
      // value repeating the snapshot title is not drawn.
      final today = DateFormat.MMMEd().format(DateTime.now());
      expect(find.text(today), findsOneWidget);
      if (today != 'Fri, Dec 25') {
        expect(find.text('Fri, Dec 25'), findsNothing);
      }
      expect(find.text('Today'), findsOneWidget);
    });

    testWidgets('without secondaryField the value line still shows',
        (tester) async {
      await _pumpTile(tester, <String, dynamic>{
        'id': 'face-0',
        'title': 'Temperature',
        'subtitle': 'Room',
        'value': '24',
        'unit': '°C',
        'appearance': <String, dynamic>{'backgroundColor': '#151b2e'},
      });

      expect(find.text('Temperature'), findsOneWidget);
      expect(find.text('24°C'), findsOneWidget);
    });

    testWidgets('liveSource time shows the live clock once, not the snapshot',
        (tester) async {
      await _pumpTile(tester, <String, dynamic>{
        'id': 'face-0',
        'type': 'mixed',
        'title': 'SNAPSHOT',
        'subtitle': 'Local time',
        'liveSource': 'time',
        'value': 'SNAPSHOT',
        'contentLayout': <String, dynamic>{
          'primaryField': 'title',
          'secondaryField': 'subtitle',
        },
        'appearance': <String, dynamic>{'backgroundColor': '#151b2e'},
      });

      expect(find.byType(HomeLiveClockText), findsOneWidget);
      expect(find.text('SNAPSHOT'), findsNothing);
      expect(find.text('Local time'), findsOneWidget);
      expect(
        find.textContaining(RegExp(r'^\d{1,2}:\d{2}')),
        findsOneWidget,
      );
    });

    testWidgets('stat face (primaryField value) keeps its value',
        (tester) async {
      await _pumpTile(tester, <String, dynamic>{
        'id': 'face-0',
        'title': 'Real view',
        'value': '88',
        'contentLayout': <String, dynamic>{
          'primaryField': 'value',
          'secondaryField': 'title',
        },
        'appearance': <String, dynamic>{'backgroundColor': '#151b2e'},
      });

      expect(find.text('88'), findsOneWidget);
      expect(find.text('Real view'), findsOneWidget);
    });

    testWidgets('price face (valueField value) keeps its value',
        (tester) async {
      await _pumpTile(tester, <String, dynamic>{
        'id': 'face-0',
        'title': 'Fresh deals',
        'subtitle': 'Pick any 2',
        'value': '₹5',
        'contentLayout': <String, dynamic>{
          'primaryField': 'title',
          'secondaryField': 'subtitle',
          'valueField': 'value',
        },
        'appearance': <String, dynamic>{'backgroundColor': '#151b2e'},
      });

      expect(find.text('₹5'), findsOneWidget);
      expect(find.text('Fresh deals'), findsOneWidget);
    });

    testWidgets('faces without liveSource keep their plain title',
        (tester) async {
      await _pumpTile(tester, <String, dynamic>{
        'id': 'face-0',
        'title': 'GRID',
        'subtitle': 'Share & connect',
        'contentLayout': <String, dynamic>{
          'primaryField': 'title',
          'secondaryField': 'subtitle',
        },
        'appearance': <String, dynamic>{'backgroundColor': '#151b2e'},
      });

      expect(find.byType(HomeLiveClockText), findsNothing);
      expect(find.text('GRID'), findsOneWidget);
      expect(find.text('Share & connect'), findsOneWidget);
    });
  });
}
