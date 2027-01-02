import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:efactor_sdui/sdui/tap_diagnostic_inspector.dart';
import 'package:efactor_sdui/state/app_state.dart';

/// Release builds hide the tap banner and the Tap Inspector button; the
/// permission checks and dispatch stay the same in every build.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppState state;

  setUp(() {
    TapDiagnosticInspector.instance.history.clear();
    TapDiagnosticInspector.instance.latestReportNotifier.value = null;
    state = AppState(<String, dynamic>{
      'version': '1.0.0',
      'controls': <Map<String, dynamic>>[
        {
          'id': 'writable-control',
          'binding': 'device.parameters.power_switch',
          'writable': true,
          'access': 'Read/Write',
        },
        {
          'id': 'read-only-control',
          'binding': 'device.parameters.speed_control',
          'writable': false,
          'access': 'Read Only',
        },
      ],
    });
  });

  tearDown(() => TapDiagnosticInspector.overlayVisibleOverride = null);

  Future<bool> tapControl(
    WidgetTester tester, {
    required String controlId,
    required String binding,
  }) async {
    var executed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: <Widget>[
              Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => TapDiagnosticInspector.instance.inspectTap(
                    context: context,
                    componentType: 'switch',
                    controlId: controlId,
                    binding: binding,
                    currentValue: false,
                    attemptedValue: true,
                    state: state,
                    onDispatched: () => executed = true,
                  ),
                  child: const Text('Tap Me'),
                ),
              ),
              const TapDiagnosticFab(),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('Tap Me'));
    await tester.pumpAndSettle();
    return executed;
  }

  test('testing builds (debug / profile) show the inspector by default', () {
    expect(TapDiagnosticInspector.overlayVisible, isTrue);
  });

  testWidgets('release: writable tap still dispatches, no banner, no button',
      (tester) async {
    TapDiagnosticInspector.overlayVisibleOverride = false;
    final executed = await tapControl(
      tester,
      controlId: 'writable-control',
      binding: 'device.parameters.power_switch',
    );

    expect(executed, isTrue);
    expect(TapDiagnosticInspector.instance.history.first.status,
        TapDiagnosticStatus.dispatched);
    expect(find.text('TAP DISPATCHED'), findsNothing);
    expect(find.text('Tap Inspector'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('release: read-only tap still blocked, no red banner',
      (tester) async {
    TapDiagnosticInspector.overlayVisibleOverride = false;
    final executed = await tapControl(
      tester,
      controlId: 'read-only-control',
      binding: 'device.parameters.speed_control',
    );

    expect(executed, isFalse, reason: 'Read-only tap must not be sent');
    expect(TapDiagnosticInspector.instance.history.first.status,
        TapDiagnosticStatus.blocked);
    expect(find.text('TAP BLOCKED'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('testing build: banner and Tap Inspector button are shown',
      (tester) async {
    TapDiagnosticInspector.overlayVisibleOverride = true;
    final executed = await tapControl(
      tester,
      controlId: 'writable-control',
      binding: 'device.parameters.power_switch',
    );

    expect(executed, isTrue);
    expect(find.text('TAP DISPATCHED'), findsOneWidget);
    expect(find.text('Tap Inspector'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });
}
