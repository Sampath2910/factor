import 'package:efactor_sdui/services/call_permission_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('tech.efactor/circle_connect');

  tearDown(() {
    CallPermissionHelper.isAndroidOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets(
      'runCallPermissionFlow completes in-app with 0 Settings pages when full-screen intent is already allowed',
      (WidgetTester tester) async {
    CallPermissionHelper.isAndroidOverride = true;
    final invoked = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      invoked.add(call.method);
      switch (call.method) {
        case 'isIgnoringBatteryOptimizations':
          return false;
        case 'requestIgnoreBatteryOptimizations':
          return true;
        case 'canUseFullScreenIntent':
          return true;
        default:
          return false;
      }
    });

    late ScaffoldMessengerState messenger;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              messenger = ScaffoldMessenger.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    var notifRequested = false;
    await CallPermissionHelper.runCallPermissionFlow(
      messenger,
      isNotifGranted: () async => false,
      requestNotif: () async {
        notifRequested = true;
      },
    );
    await tester.pump();

    expect(notifRequested, isTrue);
    expect(invoked, <String>[
      'isIgnoringBatteryOptimizations',
      'requestIgnoreBatteryOptimizations',
      'canUseFullScreenIntent',
    ]);
    expect(invoked, isNot(contains('openOverlaySettings')));
    expect(invoked, isNot(contains('openAutostartSettings')));
    expect(invoked, isNot(contains('openFullScreenIntentSettings')));
    expect(find.text('Call alerts enabled'), findsOneWidget);
  });

  testWidgets(
      'runCallPermissionFlow opens Full-Screen Intent settings only when canUseFullScreenIntent returns false',
      (WidgetTester tester) async {
    CallPermissionHelper.isAndroidOverride = true;
    final invoked = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      invoked.add(call.method);
      switch (call.method) {
        case 'isIgnoringBatteryOptimizations':
          return true;
        case 'canUseFullScreenIntent':
          return false;
        case 'openFullScreenIntentSettings':
          return true;
        default:
          return false;
      }
    });

    late ScaffoldMessengerState messenger;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              messenger = ScaffoldMessenger.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    await CallPermissionHelper.runCallPermissionFlow(
      messenger,
      isNotifGranted: () async => true,
      requestNotif: () async {},
    );
    await tester.pump();

    expect(invoked, <String>[
      'isIgnoringBatteryOptimizations',
      'canUseFullScreenIntent',
      'openFullScreenIntentSettings',
    ]);
    expect(invoked, isNot(contains('openOverlaySettings')));
    expect(invoked, isNot(contains('openAutostartSettings')));
  });

  group('shouldPromptTrackingBattery', () {
    test('shows only on Android, when not exempt, and not yet shown', () {
      expect(
        CallPermissionHelper.shouldPromptTrackingBattery(
            isAndroid: true, batteryIgnored: false, alreadyShown: false),
        isTrue,
      );
    });
    test('skips when battery is already exempt (e.g. granted via calls)', () {
      expect(
        CallPermissionHelper.shouldPromptTrackingBattery(
            isAndroid: true, batteryIgnored: true, alreadyShown: false),
        isFalse,
      );
    });
    test('skips when already shown once', () {
      expect(
        CallPermissionHelper.shouldPromptTrackingBattery(
            isAndroid: true, batteryIgnored: false, alreadyShown: true),
        isFalse,
      );
    });
    test('skips on non-Android', () {
      expect(
        CallPermissionHelper.shouldPromptTrackingBattery(
            isAndroid: false, batteryIgnored: false, alreadyShown: false),
        isFalse,
      );
    });
  });
}
