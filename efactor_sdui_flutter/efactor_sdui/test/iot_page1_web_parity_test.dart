import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Page 1 (Page1.Operation) rendered from a live api_schema.php response
/// (trimmed to the standalone cards). Checks that the cards follow the
/// schema's own visibility / styling keys, matching the web renderer.
void main() {
  const speedId = '1:Speed:command-2-slider';
  const directionId = '1:Direction:command-2-trigger';
  const ledId = '1:Led:command-2-toggle-switch';
  const rpmId = '1:rpm:command-0-text';
  const ledColorId = '1:Led Color:command-2-hue-slider-custom';
  const nameId = '1:name:command-0-text';
  const powerId = '1:power:command-2-toggle-switch';
  const ids = [speedId, directionId, ledId, rpmId, ledColorId, nameId, powerId];

  late Map<String, dynamic> schema;

  setUpAll(() {
    schema = jsonDecode(
      File('test/fixtures/iot_page1_schema.json').readAsStringSync(),
    ) as Map<String, dynamic>;
  });

  Future<void> pumpPage(WidgetTester tester) async {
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
        'controlIds': ids,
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
  }

  Finder inCard(String id, Finder matching) => find.descendant(
        of: find.byKey(ValueKey(id)),
        matching: matching,
      );

  List<String> cardTexts(WidgetTester tester, String id) => tester
      .widgetList<Text>(inCard(id, find.byType(Text)))
      .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
      .where((s) => s.trim().isNotEmpty)
      .toList();

  SliderThemeData sliderTheme(WidgetTester tester, String id) => tester
      .widgetList<SliderTheme>(inCard(id, find.byType(SliderTheme)))
      .map((t) => t.data)
      .firstWhere((d) => d.thumbShape != null);

  testWidgets('DIRECTION shows only its trigger options (no stray "0")',
      (tester) async {
    await pumpPage(tester);
    expect(cardTexts(tester, directionId), ['Anti-clockwise', 'Clockwise']);
  });

  testWidgets('cards with hideLabel / showTitle:false show no caption',
      (tester) async {
    await pumpPage(tester);
    expect(cardTexts(tester, ledId), isNot(contains('Led')));
    expect(cardTexts(tester, powerId), isNot(contains('power')));
    expect(cardTexts(tester, nameId), isEmpty);
  });

  testWidgets('read-only value fields render as one field box', (tester) async {
    await pumpPage(tester);
    expect(inCard(rpmId, find.byType(TextField)), findsOneWidget);
    expect(inCard(nameId, find.byType(TextField)), findsOneWidget);
  });

  testWidgets('LED COLOR (current schema) shows the schema valueSuffix',
      (tester) async {
    await pumpPage(tester);
    expect(cardTexts(tester, ledColorId), contains('3°'));
  });

  testWidgets('LED COLOR follows schema keys once the backend selects the '
      'hueSliderCustom catalog entry: labels, gradient track and thumb colour',
      (tester) async {
    // Backend fix requested: the control selects catalogComponentType
    // "hueSliderCustom" (its own component already is that type), and the
    // catalog entry carries the values the schema today only publishes in
    // the control's rightAccessory.visual.
    final patched = jsonDecode(jsonEncode(schema)) as Map<String, dynamic>;
    Map? visual;
    for (final control in (patched['controls'] as List).cast<Map>()) {
      if (control['id'] != ledColorId) continue;
      control['catalogComponentType'] = 'hueSliderCustom';
      visual = control['rightAccessory']['visual'] as Map;
    }
    for (final entry in (patched['components']['catalog'] as List).cast<Map>()) {
      if (entry['id'] != 'hueSliderCustom') continue;
      (entry['widgetTree']['properties']['props'] as Map)
          .addAll(<String, dynamic>{
        'trackGradient': visual!['trackGradient'],
        'minLabel': visual['minLabel'],
        'maxLabel': visual['maxLabel'],
        'thumbColor': visual['thumbColor'],
      });
    }
    schema = patched;
    addTearDown(() => schema = jsonDecode(
          File('test/fixtures/iot_page1_schema.json').readAsStringSync(),
        ) as Map<String, dynamic>);

    await pumpPage(tester);
    expect(cardTexts(tester, ledColorId), containsAll(['START', '3°', 'END']));

    final theme = sliderTheme(tester, ledColorId);
    expect(theme.trackShape, isNotNull,
        reason: 'trackMode "gradient" must paint the schema trackGradient');
    // hsl(180,78%,52%) from the schema's visual.thumbColor.
    final expectedThumb = HSLColor.fromAHSL(1, 180, 0.78, 0.52).toColor();
    expect(theme.thumbColor, expectedThumb);
  });

  testWidgets('SPEED (trackMode fill) is unchanged', (tester) async {
    await pumpPage(tester);
    expect(cardTexts(tester, speedId), ['MIN 1', '3', 'MAX 5']);
    final theme = sliderTheme(tester, speedId);
    expect(theme.trackShape, isNull);
    expect(theme.thumbColor, theme.activeTrackColor);
  });
}
