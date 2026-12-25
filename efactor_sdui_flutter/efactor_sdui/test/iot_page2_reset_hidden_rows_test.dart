import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/sdui/tap_diagnostic_inspector.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// EF-001SOCKET_6A01 Page 2 (schema 2026-12-23 11:50 IST):
/// - Device Reset is a plain trigger whose rightAccessory is a trailing
///   elevatedButton labelled "0". Web paints a compact right-side "0" button.
/// - Resistor Calibration has two ARRAY rows with visible:false and
///   renderable:false. They are not painted, but still count in "3 UI".
Map<String, dynamic> _load(String name) =>
    jsonDecode(File('test/fixtures/$name').readAsStringSync())
        as Map<String, dynamic>;

List<Map<String, dynamic>> _page2Controls() =>
    (_load('iot_page2_reset_resistor_controls.json')['controls'] as List)
        .cast<Map<String, dynamic>>();

Map<String, dynamic> _schemaWithPage2Controls() {
  // Design tokens from the committed Page 1 fixture; controls from Page 2.
  final schema = _load('iot_page1_schema.json');
  schema['controls'] = _page2Controls();
  return schema;
}

Future<void> _pumpPage2(WidgetTester tester, AppState state) async {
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
                'pageNo': '2',
                'pageId': 'page_2',
                'controlIds': ids,
              },
            }),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('Trailing trigger button rule', () {
    test('Device Reset is a trailing trigger button labelled from accessory',
        () {
      final reset = _page2Controls()
          .firstWhere((c) => c['id'] == '2:Device Reset:command-1-trigger');
      expect(AppState.isTrailingTriggerButton(reset), isTrue);
      expect(AppState.trailingTriggerButtonLabel(reset), '0');
    });

    test('A Get Status button that opens a response panel is not changed', () {
      final checkStatus = <String, dynamic>{
        'componentType': 'elevatedButton',
        'valueType': 'trigger',
        'rightAccessory': {
          'type': 'elevatedButton',
          'label': 'Check Status',
          'placement': 'trailing',
        },
        'deviceFrame': {
          'trigger_ui': ['true', 'false', 'false'],
        },
        'props': {
          'revealsResponse': true,
          'revealBinding': 'state.getStatusResponse.4_command_get_status.open',
        },
      };
      expect(AppState.isTrailingTriggerButton(checkStatus), isFalse);
      expect(AppState.trailingTriggerButtonLabel(checkStatus), isNull);
    });

    test('Non-button controls and other accessories are not changed', () {
      expect(
        AppState.isTrailingTriggerButton(<String, dynamic>{
          'componentType': 'switch',
          'valueType': 'boolean',
          'rightAccessory': {'type': 'switch', 'placement': 'trailing'},
        }),
        isFalse,
      );
      expect(
        AppState.isTrailingTriggerButton(<String, dynamic>{
          'componentType': 'button',
          'valueType': 'trigger',
          'rightAccessory': {'type': 'powerButton', 'placement': 'trailing'},
        }),
        isFalse,
      );
    });
  });

  testWidgets(
      'Page 2: Device Reset shows a compact "0" button; hidden ARRAY rows are '
      'not painted but still counted', (tester) async {
    final state = AppState(_schemaWithPage2Controls());
    addTearDown(state.dispose);
    await _pumpPage2(tester, state);

    expect(tester.takeException(), isNull);

    // Device Reset: accessory label, not the "COMMAND" placeholder.
    expect(find.text('0'), findsWidgets);
    expect(find.text('COMMAND'), findsNothing);
    final button = find.byType(ElevatedButton);
    expect(button, findsOneWidget);
    final screenWidth =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    // Compact right-side button, not stretched across the card.
    expect(tester.getSize(button).width, lessThan(screenWidth / 2));
    expect(
      tester.getCenter(button).dx,
      greaterThan(screenWidth / 2),
    );

    // Hidden ARRAY rows are not painted.
    expect(find.text('ARRAY'), findsNothing);
    expect(find.text('Array'), findsNothing);
    expect(find.text('00'), findsNothing);
    // The slider card and its group count (slider + 2 hidden rows) remain.
    expect(find.text('MAX 5000'), findsOneWidget);
    // Chip wording comes from the schema tokens ("3 UI" / "3 Controls").
    expect(
      find.byWidgetPredicate(
        (w) => w is Text && (w.data ?? '').startsWith('3 '),
      ),
      findsOneWidget,
    );
  });
}
