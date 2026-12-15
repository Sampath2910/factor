import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Page 2 TUNING rows from a live api_schema.php response (model
/// EF-002FMN02). Each row's deviceFrame.commands[N] carries the raw protocol
/// hex in `value` (`3DCCCCCC`) and the decoded reading in `asperui_value`
/// (0.1); the control `value` and state.device.parameters carry the decoded
/// reading too. Web shows the decoded reading, an uppercase caption and the
/// localized page title.
void main() {
  late Map<String, dynamic> schema;

  setUp(() {
    schema = jsonDecode(
      File('test/fixtures/iot_page2_tuning_schema.json').readAsStringSync(),
    ) as Map<String, dynamic>;
  });

  test('tuning rows keep decoded readings instead of raw frame hex', () {
    final state = AppState(schema);
    expect(
      state.resolveBinding('device.parameters.2_tuning_command_2_text'),
      0.1,
    );
    expect(
      state.resolveBinding('device.parameters.2_tuning_command_3_text'),
      '0.00822',
    );
    expect(
      state.resolveBinding('device.parameters.2_tuning_command_5_text'),
      5000,
    );
  });

  test('numeric control value is a reading, field names stay placeholders',
      () {
    final control = (schema['controls'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((c) => c['id'] == '2:tuning:command-2-text');
    expect(AppState.isFrameFieldNameOrPlaceholder(control, 0.1), isFalse);
    expect(AppState.schemaFrameReading(control), 0.1);
    expect(
      AppState.isFrameFieldNameOrPlaceholder(control, 'Resistance'),
      isTrue,
    );
    expect(AppState.isFrameFieldNameOrPlaceholder(control, '--'), isTrue);
  });

  test('header title uses the route titleKey localization string', () {
    final state = AppState(schema);
    expect(state.resolveBinding('state.activePageName'),
        'Page 2. Configure.Config');
    expect(state.resolveBinding('navigation.activePage.title'),
        'Page 2. Configure.Config');
    // Protocol page name used for frame lookup is unchanged.
    expect(state.activePage['title'], 'Configure.Config');
  });

  test('title falls back to page.title without a localization entry', () {
    schema.remove('localization');
    final state = AppState(schema);
    expect(state.resolveBinding('state.activePageName'), 'Configure.Config');
  });

  testWidgets('grouped tuning rows paint uppercase captions and decoded values',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final state = AppState(schema);
    final renderer = SduiRenderer(state);
    final tree = <String, dynamic>{
      'type': 'schemaControlList',
      'properties': <String, dynamic>{
        'renderMode': 'schemaControls',
        'source': 'controls',
        'pageNo': '2',
        'pageId': 'page_2',
        'controlIds': const [
          '2:tuning:command-2-text',
          '2:tuning:command-3-text',
          '2:tuning:command-5-text',
        ],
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

    expect(find.text('RESISTANCE'), findsOneWidget);
    expect(find.text('IMIN'), findsOneWidget);
    expect(find.text('FREQUENCE'), findsOneWidget);
    expect(find.text('Resistance'), findsNothing);
    expect(find.text('3DCCCCCC'), findsNothing);
    expect(find.text('00001388'), findsNothing);
    expect(find.text('0.1'), findsWidgets);
    expect(find.text('5000'), findsWidgets);
  });
}
