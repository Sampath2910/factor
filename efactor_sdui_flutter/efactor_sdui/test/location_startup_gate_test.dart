import 'package:efactor_sdui/services/location_startup_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    LocationStartupGate.resetCache();
    LocationStartupGate.checkPermissionOverride = null;
    LocationStartupGate.requestPermissionOverride = null;
    LocationStartupGate.isLocationServiceEnabledOverride = null;
  });

  test('prewarm reflects permission + service status accurately', () async {
    LocationStartupGate.checkPermissionOverride =
        () async => LocationPermission.whileInUse;
    LocationStartupGate.isLocationServiceEnabledOverride = () async => true;

    expect(await LocationStartupGate.prewarm(), isTrue);
    expect(LocationStartupGate.isReady, isTrue);

    LocationStartupGate.isLocationServiceEnabledOverride = () async => false;
    expect(await LocationStartupGate.prewarm(), isFalse);
    expect(LocationStartupGate.isReady, isFalse);
  });

  testWidgets(
      'shows Turn on device location when permission is granted but device location is OFF',
      (WidgetTester tester) async {
    LocationStartupGate.checkPermissionOverride =
        () async => LocationPermission.whileInUse;
    LocationStartupGate.isLocationServiceEnabledOverride = () async => false;

    await tester.pumpWidget(
      MaterialApp(
        home: LocationStartupGate(
          initialReady: LocationStartupGate.isReady,
          child: const Text('HOME_PAGE'),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 5));

    expect(find.text('Turn on device location'), findsOneWidget);
    expect(find.text('HOME_PAGE'), findsNothing);
  });

  testWidgets(
      'does not bypass to Home while waiting >3.5s on OS permission dialog when location service is OFF',
      (WidgetTester tester) async {
    LocationStartupGate.checkPermissionOverride =
        () async => LocationPermission.denied;
    LocationStartupGate.requestPermissionOverride = () async {
      await Future<void>.delayed(const Duration(seconds: 4));
      return LocationPermission.whileInUse;
    };
    LocationStartupGate.isLocationServiceEnabledOverride = () async => false;

    await tester.pumpWidget(
      MaterialApp(
        home: LocationStartupGate(
          initialReady: LocationStartupGate.isReady,
          child: const Text('HOME_PAGE'),
        ),
      ),
    );

    // Advance past the old 3.5s watchdog while OS popup is still open.
    await tester.pump(const Duration(seconds: 3, milliseconds: 600));
    expect(find.text('HOME_PAGE'), findsNothing);

    // Finish permission dialog -> since service is OFF, must show location screen.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Turn on device location'), findsOneWidget);
    expect(find.text('HOME_PAGE'), findsNothing);
  });

  testWidgets(
      'prewarmed ready state renders Home immediately on cold start without re-prompting',
      (WidgetTester tester) async {
    var requestCount = 0;
    LocationStartupGate.checkPermissionOverride =
        () async => LocationPermission.whileInUse;
    LocationStartupGate.requestPermissionOverride = () async {
      requestCount++;
      return LocationPermission.whileInUse;
    };
    LocationStartupGate.isLocationServiceEnabledOverride = () async => true;

    await LocationStartupGate.prewarm();

    await tester.pumpWidget(
      MaterialApp(
        home: LocationStartupGate(
          initialReady: LocationStartupGate.isReady,
          child: const Text('HOME_PAGE'),
        ),
      ),
    );

    expect(find.text('HOME_PAGE'), findsOneWidget);
    expect(find.text('Turn on device location'), findsNothing);
    expect(requestCount, 0);
  });
}
