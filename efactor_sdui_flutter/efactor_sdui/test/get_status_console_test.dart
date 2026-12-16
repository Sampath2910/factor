import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/sdui/tap_diagnostic_inspector.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _reveal = 'state.getStatusResponse.3_command_get_status.open';
const _triggerBinding =
    'device.parameters.3_command_get_status_command_3_button';

final _responseDefinitions = [
  {'default_name': 'Power', 'ui_type': 'Toggle Switch'},
  {'default_name': 'ChildLock', 'ui_type': 'Text'},
];

final _frame = <String, dynamic>{
  'name': 'Command Get Status',
  'trigger_ui': [true, false, false],
  'commands': [
    {
      'Field_description': 'CommandId',
      'default_name': 'CommandId',
      'value': 'A1',
      'byte_start_position': 1,
      'no_of_bytes': 1,
    },
    {
      'Field_description': 'Function code',
      'default_name': 'Function code',
      'value': 'E7',
      'byte_start_position': 2,
      'no_of_bytes': 1,
    },
    {
      'Field_description': 'Terminator',
      'default_name': 'Terminator',
      'value': '0A',
      'byte_start_position': 3,
      'no_of_bytes': 1,
    },
  ],
  'response': _responseDefinitions,
};

Map<String, dynamic> _trigger({Map<String, dynamic> extraProps = const {}}) =>
    <String, dynamic>{
      'id': '3:command_get_status:command-3-button',
      'parameter': 'Command Get Status',
      'parameterName': 'Command Get Status',
      'binding': _triggerBinding,
      'componentType': 'elevatedButton',
      'valueType': 'trigger',
      'icon': 'refresh',
      'value': 'OFF',
      'deviceFrame': _frame,
      'component': <String, dynamic>{
        'props': <String, dynamic>{
          'buttonText': 'Check Status',
          'revealBinding': _reveal,
          'backgroundColor': '#2563EB',
          'textColor': '#FFFFFF',
          'borderRadius': 10,
          'padding': 8,
          ...extraProps,
        },
        'events': [
          {
            'event': 'onPressed',
            'action': {'type': 'send', 'binding': _triggerBinding},
          },
          {
            'event': 'onTap',
            'action': {'type': 'update', 'binding': _reveal, 'toggle': true},
          },
        ],
      },
    };

Map<String, dynamic> _response(int i, String line) => <String, dynamic>{
      'id': '3:command_get_status:response-$i-text',
      'parameter': 'Command Get Status',
      'binding': 'device.parameters.3_command_get_status_response_${i}_text',
      'componentType': i == 0 ? 'switch' : 'textField',
      'value': 'OFF',
      'deviceFrame': _frame,
      'component': <String, dynamic>{
        'props': <String, dynamic>{'statusConsoleLine': line},
      },
    };

AppState _state(List<Map<String, dynamic>> controls) => AppState(
      <String, dynamic>{
        '_clientConnection': {'modelId': 'M1', 'nodeId': 'N1'},
        'state': {'online': false},
        'controls': controls,
        'theme': {
          'colors': {
            'cardBackground': '#FFFFFF',
            'cardBorder': '#E2E8F0',
            'textPrimary': '#1E293B',
            'accent': '#3B82F6',
            'accentEnd': '#2563EB',
            'chipBackground': '#F1F5F9',
            'chipText': '#64748B',
            'shell': '#0F172A',
            'text': '#F8FAFC',
            'border': '#334155',
          },
          'radius': {'card': 12, 'button': 10},
          'borders': {'size': 1},
          'spacing': {'cardPadding': 16},
          'typography': {'bodySize': 14, 'bodyWeight': 600},
          'metaChip': {
            'height': 24,
            'minWidth': 40,
            'paddingHorizontal': 8,
            'fontSize': 11,
            'fontWeight': 600,
          },
        },
      },
    );

Future<void> _pump(
  WidgetTester tester,
  AppState state,
  List<Map<String, dynamic>> controls,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SduiRenderer(state).renderControlGroup(
            controls: controls,
            embedded: false,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final _console = find.byKey(const ValueKey('sdui-status-console'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The debug tap banner would cover the button between taps.
  late bool inspectorWasEnabled;
  setUp(() {
    inspectorWasEnabled = TapDiagnosticInspector.instance.isEnabled;
    TapDiagnosticInspector.instance.isEnabled = false;
  });
  tearDown(() {
    TapDiagnosticInspector.instance.isEnabled = inspectorWasEnabled;
  });

  testWidgets('button says Check Status, title keeps the parameter name',
      (tester) async {
    final controls = [
      _trigger(extraProps: {'statusConsoleText': 'power=off\nchildlock=on'}),
      _response(0, 'power=off'),
      _response(1, 'childlock=on'),
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);

    expect(find.text('Check Status'), findsOneWidget);
    expect(find.textContaining(RegExp('Command Get Status', caseSensitive: false)),
        findsWidgets);
    state.dispose();
  });

  testWidgets('tap toggles one read-only console; button never hides',
      (tester) async {
    final controls = [
      _trigger(extraProps: {'statusConsoleText': 'power=off\nchildlock=on'}),
      _response(0, 'power=off'),
      _response(1, 'childlock=on'),
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);

    // Starts closed.
    expect(_console, findsNothing);
    expect(find.byType(Switch), findsNothing);

    await tester.tap(find.text('Check Status'));
    await tester.pumpAndSettle();
    expect(state.resolveBinding(_reveal), isTrue);
    expect(_console, findsOneWidget);
    expect(find.text('power=off\nchildlock=on'), findsOneWidget);
    // Response fields are not drawn as switch / text-field cards.
    expect(find.byType(Switch), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Check Status'), findsOneWidget);

    // Second tap closes it (toggle, not "set true once").
    await tester.tap(find.text('Check Status'));
    await tester.pumpAndSettle();
    expect(AppState.telemetryIsOn(state.resolveBinding(_reveal)), isFalse);
    expect(_console, findsNothing);
    expect(find.text('Check Status'), findsOneWidget);
    state.dispose();
  });

  testWidgets('statusConsoleLines are joined with new lines', (tester) async {
    final controls = [
      _trigger(extraProps: {
        'statusConsoleLines': ['power=on', 'childlock=off'],
      }),
      _response(0, ''),
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);
    state.setBinding(_reveal, true);
    await tester.pumpAndSettle();
    expect(find.text('power=on\nchildlock=off'), findsOneWidget);
    state.dispose();
  });

  testWidgets('falls back to each response statusConsoleLine', (tester) async {
    final controls = [
      _trigger(),
      _response(0, 'power=off'),
      _response(1, 'childlock=on'),
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);
    state.setBinding(_reveal, true);
    await tester.pumpAndSettle();
    expect(find.text('power=off\nchildlock=on'), findsOneWidget);
    state.dispose();
  });

  testWidgets('console follows live response values after a reply',
      (tester) async {
    final controls = [
      _trigger(extraProps: {'statusConsoleText': 'power=off\nchildlock=on'}),
      _response(0, 'power=off'),
      _response(1, 'childlock=on'),
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);
    state.setBinding(_reveal, true);
    await tester.pumpAndSettle();
    expect(find.text('power=off\nchildlock=on'), findsOneWidget);

    // Device replies: values change, no new schema. (A reply equal to the
    // schema's starting value counts as no reply yet - existing app rule.)
    state.setBinding(
        'device.parameters.3_command_get_status_response_0_text', 'on',
        dispatch: false);
    state.setBinding(
        'device.parameters.3_command_get_status_response_1_text', '0',
        dispatch: false);
    await tester.pumpAndSettle();
    expect(find.text('power=on\nchildlock=0'), findsOneWidget);
    state.dispose();
  });

  testWidgets('name falls back to the response field name', (tester) async {
    final controls = [
      _trigger(extraProps: {'statusConsoleText': 'snapshot'}),
      _response(0, ''),
      _response(1, ''),
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);
    state.setBinding(_reveal, true);
    state.setBinding(
        'device.parameters.3_command_get_status_response_1_text', '42',
        dispatch: false);
    await tester.pumpAndSettle();
    expect(find.textContaining('ChildLock=42'), findsOneWidget);
    state.dispose();
  });
}
