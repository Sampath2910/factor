import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Page 1 GET STATUS group from a live api_schema.php response (model
/// EF-002FMN02). The command control publishes revealsResponse /
/// revealBinding in its props and an onTap that toggles the reveal binding.
/// Response rows carry the same deviceFrame.trigger_ui flags, so the group
/// must use the command (not the first response row) as its opener.
void main() {
  const commandId = '1:get_status:command-3-auto-trigger-with-timer';
  const responseIds = [
    '1:get_status:response-4-trigger',
    '1:get_status:response-2-toggle-switch',
    '1:get_status:response-3-slider',
    '1:get_status:response-13-text',
    '1:get_status:response-14-text',
    '1:get_status:response-11-text',
    '1:get_status:response-12-text',
    '1:get_status:response-5-hue-slider',
  ];

  late Map<String, dynamic> schema;
  late String revealBinding;

  setUpAll(() {
    schema = jsonDecode(
      File('test/fixtures/iot_page1_get_status_schema.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final command = (schema['controls'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((c) => c['id'] == commandId);
    revealBinding = (command['props'] as Map)['revealBinding'] as String;
  });

  Future<AppState> pumpGroup(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 12000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final state = AppState(schema);
    final renderer = SduiRenderer(state);
    final tree = <String, dynamic>{
      'type': 'schemaControlList',
      'properties': <String, dynamic>{
        'renderMode': 'schemaControls',
        'source': 'controls',
        'pageNo': '1',
        'pageId': 'page_1',
        'controlIds': [...responseIds, commandId],
      },
    };
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => SingleChildScrollView(
              child: renderer.build(context, tree),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return state;
  }

  int visibleResponses() =>
      responseIds.where((id) => find.byKey(ValueKey(id)).evaluate().isNotEmpty).length;

  testWidgets('response rows start closed; command stays visible',
      (tester) async {
    await pumpGroup(tester);
    expect(find.byKey(const ValueKey(commandId)), findsOneWidget);
    expect(visibleResponses(), 0);
  });

  testWidgets('reveal binding opens and closes all 8 response rows',
      (tester) async {
    final state = await pumpGroup(tester);

    state.setBinding(revealBinding, true);
    await tester.pump();
    expect(visibleResponses(), responseIds.length);
    expect(find.byKey(const ValueKey(commandId)), findsOneWidget);

    state.setBinding(revealBinding, false);
    await tester.pump();
    expect(visibleResponses(), 0);
  });

  testWidgets('tapping the Get status command toggles the rows',
      (tester) async {
    await pumpGroup(tester);
    final card = find.byKey(const ValueKey(commandId));
    // The leading icon badge sits at the card's top-left, away from the
    // slider track.
    final target = tester.getTopLeft(card) + const Offset(24, 24);

    await tester.tapAt(target);
    await tester.pumpAndSettle();
    expect(visibleResponses(), responseIds.length);

    await tester.tapAt(target);
    await tester.pumpAndSettle();
    expect(visibleResponses(), 0);
  });

  testWidgets('timer value alone does not hold the rows open',
      (tester) async {
    final state = await pumpGroup(tester);
    final binding = (schema['controls'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((c) => c['id'] == commandId)['binding'] as String;

    state.setBinding(binding, 205, dispatch: false);
    await tester.pump();
    expect(visibleResponses(), 0);
  });
}
