import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/sdui/tap_diagnostic_inspector.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// EF-001SOCKET_6A01 Page 4 (schema 2026-12-23 11:50 IST), web parity:
/// - Check Status (rightAccessory elevatedButton, trailing) is a right-side
///   button, not stretched across the card.
/// - Send Data inputMode.variant "radio" shows radio buttons, not chips.
/// - Display Log (rightAccessory powerButton, trailing / align end) sits on
///   the right, not centred.
/// - Display terminal console shows its promptSymbol before the hint.
Map<String, dynamic> _load(String name) =>
    jsonDecode(File('test/fixtures/$name').readAsStringSync())
        as Map<String, dynamic>;

List<Map<String, dynamic>> _page4Controls() =>
    (_load('iot_page4_status_controls.json')['controls'] as List)
        .cast<Map<String, dynamic>>();

Map<String, dynamic> _control(String id) =>
    _page4Controls().firstWhere((c) => c['id'] == id);

Future<double> _pumpPage4(WidgetTester tester, AppState state) async {
  final prevInspector = TapDiagnosticInspector.instance.isEnabled;
  TapDiagnosticInspector.instance.isEnabled = false;
  addTearDown(() => TapDiagnosticInspector.instance.isEnabled = prevInspector);
  tester.view.physicalSize = const Size(1080, 4000);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  final ids = state.controls
      .map((control) => control['id'].toString())
      .toList(growable: false);
  final renderer = SduiRenderer(state);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => SingleChildScrollView(
            child: renderer.build(context, <String, dynamic>{
              'type': 'schemaControlList',
              'properties': <String, dynamic>{
                'renderMode': 'schemaControls',
                'source': 'controls',
                'pageNo': '4',
                'pageId': 'page_4',
                'controlIds': ids,
              },
            }),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return tester.view.physicalSize.width / tester.view.devicePixelRatio;
}

void main() {
  group('Trailing accessory rule', () {
    test('Check Status and Display Log are trailing accessory controls', () {
      expect(
        AppState.isTrailingAccessoryControl(
          _control('4:command_get_status:command-3-button'),
        ),
        isTrue,
      );
      expect(
        AppState.isTrailingAccessoryControl(
          _control('4:Display Log:command-0-button'),
        ),
        isTrue,
      );
    });

    test('Text fields and switches are not changed', () {
      expect(
        AppState.isTrailingAccessoryControl(
          _control('4:Send Data:command-0-enter-text'),
        ),
        isFalse,
      );
      expect(
        AppState.isTrailingAccessoryControl(<String, dynamic>{
          'componentType': 'switch',
          'rightAccessory': {'type': 'switch', 'placement': 'trailing'},
        }),
        isFalse,
      );
    });
  });

  testWidgets(
      'Page 4: right-side Check Status and power button, radio input mode, '
      'terminal prompt before the hint', (tester) async {
    final schema = _load('iot_page1_schema.json');
    schema['controls'] = _page4Controls();
    final state = AppState(schema);
    addTearDown(state.dispose);
    final screenWidth = await _pumpPage4(tester, state);

    expect(tester.takeException(), isNull);

    // Check Status: compact, on the right half of the card.
    final checkStatus = find.widgetWithText(ElevatedButton, 'Check Status');
    expect(checkStatus, findsOneWidget);
    final checkRect = tester.getRect(checkStatus);
    expect(checkRect.left, greaterThan(screenWidth * 0.3));
    expect(checkRect.right, greaterThan(screenWidth * 0.8));

    // Display Log power button: on the right, not centred.
    final power = find.byWidgetPredicate(
      (w) =>
          w is CustomPaint &&
          w.painter.runtimeType.toString() == '_PowerButtonPainter',
    );
    expect(power, findsOneWidget);
    expect(tester.getCenter(power).dx, greaterThan(screenWidth * 0.75));

    // Send Data: radio buttons (inputMode.variant radio), no chips.
    expect(find.byType(Radio<String>), findsNWidgets(2));
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('Hexa'), findsOneWidget);
    expect(find.text('Text'), findsOneWidget);

    // Display console: promptSymbol ">" before the placeholder.
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Text &&
            (w.textSpan?.toPlainText() ?? w.data ?? '') == '> Loading...',
      ),
      findsOneWidget,
    );
  });
}
