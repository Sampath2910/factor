import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Page 3 COMMAND GET STATUS rows from a live api_schema.php response (model
/// EF-002FMN02). The rows declare their readings in the control `value`
/// (SPEED "01", TIMER 0, DIMMINGLEVEL 0). Web paints those readings; a
/// numeric declared value must not be mistaken for a field-name placeholder
/// (which blanked the 0 rows and rewrote "01" as "1").
void main() {
  const commandId = '3:command_get_status:command-3-button';
  const rowIds = [
    '3:command_get_status:response-3-text',
    '3:command_get_status:response-7-text',
    '3:command_get_status:response-8-text',
  ];

  late Map<String, dynamic> schema;

  setUp(() {
    schema = jsonDecode(
      File('test/fixtures/iot_page3_status_schema.json').readAsStringSync(),
    ) as Map<String, dynamic>;
  });

  test('page title uses the route titleKey localization string', () {
    final state = AppState(schema);
    expect(state.resolveBinding('state.activePageName'), 'Page 3. Status');
  });

  testWidgets('GET STATUS rows paint the declared readings', (tester) async {
    tester.view.physicalSize = const Size(1080, 8000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final state = AppState(schema);
    final command = (schema['controls'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((c) => c['id'] == commandId);
    state.setBinding(
      (command['props'] as Map)['revealBinding'] as String,
      true,
    );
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
                  'pageNo': '3',
                  'pageId': 'page_3',
                  'controlIds': const [commandId, ...rowIds],
                },
              }),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('SPEED'), findsOneWidget);
    expect(find.text('TIMER'), findsOneWidget);
    expect(find.text('DIMMINGLEVEL'), findsOneWidget);

    final texts = tester
        .widgetList<EditableText>(find.byType(EditableText))
        .map((w) => w.controller.text)
        .toList();
    expect(texts, ['01', '0', '0']);
  });
}
