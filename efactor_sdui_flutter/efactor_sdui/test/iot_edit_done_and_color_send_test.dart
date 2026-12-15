import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/sdui/tap_diagnostic_inspector.dart';
import 'package:efactor_sdui/services/device_command_transport.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Backend contract (EF-002FMN02, schema 2026-12-11):
/// - Enter Text: commitMode / sendButton.mode = editDone. Field opens locked,
///   Edit unlocks, Done or Enter is the only write, Escape restores without
///   writing, then the field locks again.
/// - Colour sliders: `onChanged → send` writes while dragging; sliders
///   without it write only on release.
class _RecordingTransport implements DeviceCommandTransport {
  final List<DeviceCommandRequest> requests = [];

  @override
  Future<DeviceCommandResult> send(DeviceCommandRequest request) async {
    requests.add(request);
    return const DeviceCommandResult(status: DeviceCommandStatus.accepted);
  }
}

Map<String, dynamic> _load(String name) =>
    jsonDecode(File('test/fixtures/$name').readAsStringSync())
        as Map<String, dynamic>;

Map<String, dynamic> _control(Map<String, dynamic> schema, String id) =>
    (schema['controls'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((c) => c['id'] == id);

Future<void> _pumpControls(
  WidgetTester tester,
  AppState state,
  String pageNo,
  List<String> ids,
) async {
  final prevInspector = TapDiagnosticInspector.instance.isEnabled;
  TapDiagnosticInspector.instance.isEnabled = false;
  addTearDown(() => TapDiagnosticInspector.instance.isEnabled = prevInspector);
  tester.view.physicalSize = const Size(1080, 4000);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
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
                'pageNo': pageNo,
                'pageId': 'page_$pageNo',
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
  group('Enter Text edit gate (Page 2 tuning)', () {
    const id = '2:tuning:command-2-text';
    late Map<String, dynamic> schema;
    late _RecordingTransport transport;
    late AppState state;

    setUp(() {
      schema = _load('iot_page2_edit_done_schema.json');
      transport = _RecordingTransport();
      state = AppState(schema, transport: transport);
    });

    EditableText editable(WidgetTester tester) =>
        tester.widget<EditableText>(find.byType(EditableText).first);

    testWidgets('opens locked showing the value with an Edit button',
        (tester) async {
      await _pumpControls(tester, state, '2', const [id]);
      expect(editable(tester).readOnly, isTrue);
      expect(editable(tester).controller.text, '0.1');
      expect(find.byTooltip('Edit'), findsOneWidget);
      expect(find.byTooltip('Done'), findsNothing);
    });

    testWidgets('Edit unlocks, typing does not send, Done sends once and locks',
        (tester) async {
      await _pumpControls(tester, state, '2', const [id]);
      await tester.tap(find.byTooltip('Edit'));
      await tester.pump();
      expect(editable(tester).readOnly, isFalse);
      expect(find.byTooltip('Done'), findsOneWidget);

      await tester.enterText(find.byType(EditableText).first, '0.5');
      await tester.pump(const Duration(milliseconds: 50));
      expect(transport.requests, isEmpty);

      await tester.tap(find.byTooltip('Done'));
      await tester.pumpAndSettle();
      expect(transport.requests, hasLength(1));
      expect(editable(tester).readOnly, isTrue);
      expect(find.byTooltip('Edit'), findsOneWidget);
    });

    testWidgets('Enter acts as Done', (tester) async {
      await _pumpControls(tester, state, '2', const [id]);
      await tester.tap(find.byTooltip('Edit'));
      await tester.pump();
      await tester.enterText(find.byType(EditableText).first, '0.7');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(transport.requests, hasLength(1));
      expect(editable(tester).readOnly, isTrue);
    });

    testWidgets('Escape restores the previous text without writing',
        (tester) async {
      await _pumpControls(tester, state, '2', const [id]);
      await tester.tap(find.byTooltip('Edit'));
      await tester.pump();
      await tester.enterText(find.byType(EditableText).first, '9');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(transport.requests, isEmpty);
      expect(editable(tester).controller.text, '0.1');
      expect(editable(tester).readOnly, isTrue);
      expect(find.byTooltip('Edit'), findsOneWidget);
    });

    testWidgets('text field without editDone keeps its old send button',
        (tester) async {
      final control = _control(schema, id);
      for (final props in <dynamic>[
        control['props'],
        control['component']?['props'],
        ((control['component']?['widgetTree']?['children'] as List?)?.first
            as Map?)?['properties']?['props'],
      ]) {
        if (props is! Map) continue;
        props.remove('commitMode');
        props.remove('editGate');
        final send = props['sendButton'];
        if (send is Map) send.remove('mode');
      }
      final plain = AppState(schema, transport: transport);
      await _pumpControls(tester, plain, '2', const [id]);
      expect(editable(tester).readOnly, isFalse);
      expect(find.byTooltip('Edit'), findsNothing);
    });
  });

  group('colour slider send while dragging (Page 1, live schema)', () {
    const ledColor = '1:Led Color:command-2-hue-slider-custom';
    const speed = '1:Speed:command-2-slider';
    late Map<String, dynamic> schema;

    setUp(() => schema = _load('iot_page1_color_slider_schema.json'));

    test('LED COLOR declares onChanged → send and 150 ms; Speed does not', () {
      final state = AppState(schema);
      final led = _control(schema, ledColor);
      expect(state.controlSendsOnChange(led['binding'] as String), isTrue);
      expect((led['interaction'] as Map)['debounceMs'], 150);
      expect(
        state.controlSendsOnChange(_control(schema, speed)['binding'] as String),
        isFalse,
      );
    });

    /// Drags slider [index] with [moves] steps [stepMs] apart, then lifts.
    Future<({int whileDragging, int total})> drag(
      WidgetTester tester,
      AppState state,
      _RecordingTransport transport,
      int index, {
      int moves = 8,
      int stepMs = 20,
    }) async {
      // Both Page 1 sliders render in schema order: Speed, then LED COLOR.
      await _pumpControls(tester, state, '1', const [speed, ledColor]);
      final slider = find.byType(Slider).at(index);
      final size = tester.getSize(slider);
      final gesture = await tester.startGesture(
        tester.getTopLeft(slider) + Offset(size.width * 0.1, size.height / 2),
      );
      for (var i = 0; i < moves; i++) {
        await gesture.moveBy(Offset(size.width * 0.1, 0));
        await tester.pump(Duration(milliseconds: stepMs));
      }
      final whileDragging = transport.requests.length;
      await gesture.up();
      await tester.pumpAndSettle();
      // Nothing queued may fire after the release frame.
      await tester.pump(const Duration(milliseconds: 500));
      return (whileDragging: whileDragging, total: transport.requests.length);
    }

    testWidgets('fast drag sends at most one frame per 150 ms, then one on release',
        (tester) async {
      final transport = _RecordingTransport();
      final state = AppState(schema, transport: transport);
      // 8 moves in 160 ms: frames at 0 ms and 150 ms only.
      final r = await drag(tester, state, transport, 1);
      expect(r.whileDragging, inInclusiveRange(1, 2));
      expect(r.total, r.whileDragging + 1);
    });

    testWidgets('slow drag keeps sending while the finger moves',
        (tester) async {
      final transport = _RecordingTransport();
      final state = AppState(schema, transport: transport);
      final r = await drag(tester, state, transport, 1, moves: 6, stepMs: 200);
      expect(r.whileDragging, greaterThanOrEqualTo(4));
      expect(r.total, r.whileDragging + 1);
    });

    testWidgets('Speed slider writes only on release', (tester) async {
      final transport = _RecordingTransport();
      final state = AppState(schema, transport: transport);
      final r = await drag(tester, state, transport, 0);
      expect(r.whileDragging, 0);
      expect(r.total, 1);
    });
  });
}
