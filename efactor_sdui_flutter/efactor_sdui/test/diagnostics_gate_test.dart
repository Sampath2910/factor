import 'package:efactor_sdui/core/diagnostics_gate.dart';
import 'package:efactor_sdui/sdui/action_registry.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens [actionType] from a button and returns how many routes were pushed
/// (the diagnostic sheets open as modal routes).
Future<int> pushedRoutesFor(WidgetTester tester, String actionType) async {
  final observer = _CountingObserver();
  final state = AppState(<String, dynamic>{});
  await tester.pumpWidget(MaterialApp(
    navigatorObservers: [observer],
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () => ActionRegistry.instance.dispatch(
          context: context,
          state: state,
          action: <String, dynamic>{'type': actionType},
        ),
        child: const Text('open'),
      ),
    ),
  ));
  observer.pushes = 0;
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  return observer.pushes;
}

class _CountingObserver extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushes++;
  }
}

void main() {
  tearDown(() => DiagnosticsGate.enabledOverride = null);

  test('is on outside release builds (tests run in debug)', () {
    expect(DiagnosticsGate.enabled, isTrue);
  });

  group('release builds (gate off): diagnostic actions do nothing', () {
    for (final type in <String>[
      'openPushDiagnostic',
      'openPushDiagnostics',
      'openCloudDiagnostic',
      'openCloudDiagnostics',
    ]) {
      testWidgets(type, (tester) async {
        DiagnosticsGate.enabledOverride = false;
        expect(await pushedRoutesFor(tester, type), 0);
      });
    }
  });

  testWidgets('debug / profile builds (gate on): the push sheet opens',
      (tester) async {
    DiagnosticsGate.enabledOverride = true;
    // The (debug-only) sheet's own rows overflow on the test surface; only
    // whether it opens matters here.
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed')) return;
      previous?.call(details);
    };
    addTearDown(() => FlutterError.onError = previous);
    expect(await pushedRoutesFor(tester, 'openPushDiagnostic'), 1);
  });
}
