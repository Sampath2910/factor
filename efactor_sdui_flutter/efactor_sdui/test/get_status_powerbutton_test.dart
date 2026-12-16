import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/sdui/tap_diagnostic_inspector.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Same shape as the phone's cached schema for EF-002FMN02 page 3: the
// Get Status trigger is a `button` whose widgetTree is a PowerButton, and the
// reveal toggle is only on control.events / component.events.
const _reveal = 'state.getStatusResponse.3_command_get_status.open';
const _triggerBinding =
    'device.parameters.3_command_get_status_command_3_button';

final _frame = <String, dynamic>{
  'name': 'Command Get status',
  'trigger_ui': ['true', 'false', 'false'],
  'commands': [
    {
      'Field_description': 'CommandId',
      'default_name': 'CommandId',
      'value': 'A1',
      'byte_start_position': 1,
      'no_of_bytes': 1,
    },
    {
      'Field_description': 'Function Code',
      'default_name': 'Function Code',
      'value': 'E7',
      'byte_start_position': 2,
      'no_of_bytes': 1,
    },
  ],
};

Map<String, dynamic> _powerTrigger({bool withReveal = true}) {
  final events = <Map<String, dynamic>>[
    {
      'event': 'onTap',
      'action': {'type': 'send', 'binding': _triggerBinding},
    },
    if (withReveal)
      {
        'event': 'onTap',
        'action': {'type': 'update', 'binding': _reveal, 'toggle': true},
      },
  ];
  return <String, dynamic>{
    'id': '3:command_get_status:command-3-button',
    'parameter': 'Command Get status',
    'parameterName': 'Command Get status',
    'binding': _triggerBinding,
    'componentType': 'button',
    'controlType': 'button',
    'catalogComponentType': 'button',
    'variant': 'button',
    'valueType': 'trigger',
    'renderAs': 'ParameterCard',
    'flutterWidget': 'PowerButton',
    'deviceFrame': _frame,
    'events': events,
    'component': <String, dynamic>{
      'type': 'button',
      'catalogComponentType': 'button',
      'flutterWidget': 'PowerButton',
      'binding': _triggerBinding,
      'props': <String, dynamic>{
        if (withReveal) 'revealsResponse': true,
        if (withReveal) 'revealBinding': _reveal,
        'label': 'Command Get status',
        'buttonText': 'Check Status',
        if (withReveal) 'statusConsoleText': 'power=off\nspeed=01',
        'size': 48,
        'borderWidth': 3,
      },
      'events': events,
      'widgetTree': <String, dynamic>{
        'type': 'PowerButton',
        'properties': <String, dynamic>{
          'binding': _triggerBinding,
          'props': <String, dynamic>{
            'color': '#60A5FA',
            'shape': 'circle',
            'size': 48,
            'borderWidth': 3,
            'label': 'Check Status',
            'text': 'Check Status',
          },
          'events': [
            {
              'event': 'onTap',
              'action': {'type': 'update', 'binding': _triggerBinding},
            },
          ],
        },
      },
    },
    'rightAccessory': {
      'type': 'powerButton',
      'checked': false,
      'activeColor': '#60A5FA',
      'inactiveColor': '#D9DEEB',
      'size': 48,
      'borderWidth': 3,
      'shape': 'circle',
    },
  };
}

Map<String, dynamic> _response(int i, String line) => <String, dynamic>{
      'id': '3:command_get_status:response-$i-text',
      'parameter': 'Command Get status',
      'binding': 'device.parameters.3_command_get_status_response_${i}_text',
      'componentType': 'textField',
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
        // Server catalog entry (as on the phone): `button` → PowerButton.
        'components': {
          'catalog': [
            {
              'id': 'button',
              'label': 'Button',
              'baseType': 'button',
              'flutterWidget': 'PowerButton',
              'valueType': 'trigger',
              'position': 'trailing',
              'layout': 'row',
              'interactive': true,
              'apiTypes': ['button big', 'button'],
              'widgetTree': {
                'type': 'PowerButton',
                'properties': {
                  'binding': '{{binding}}',
                  'props': {
                    'color': '#60A5FA',
                    'shape': 'circle',
                    'size': 36,
                    'useLiveBinding': true,
                  },
                  'events': [
                    {
                      'event': 'onTap',
                      'action': {'type': 'update', 'binding': '{{binding}}'},
                    },
                  ],
                },
              },
            },
          ],
        },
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
            'buttonBg': '#60A5FA',
            'buttonText': '#FFFFFF',
            'surface': '#D9DEEB',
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
final _powerButton = find.byWidgetPredicate(
  (w) =>
      w is CustomPaint &&
      w.painter.runtimeType.toString() == '_PowerButtonPainter',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late bool inspectorWasEnabled;
  setUp(() {
    inspectorWasEnabled = TapDiagnosticInspector.instance.isEnabled;
    TapDiagnosticInspector.instance.isEnabled = false;
  });
  tearDown(() {
    TapDiagnosticInspector.instance.isEnabled = inspectorWasEnabled;
  });

  testWidgets('PowerButton Get Status tap opens and closes the console',
      (tester) async {
    final controls = [
      _powerTrigger(),
      _response(2, 'power=off'),
      _response(3, 'speed=01'),
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);

    expect(_powerButton, findsOneWidget);
    expect(_console, findsNothing);

    await tester.tap(_powerButton);
    await tester.pumpAndSettle();
    expect(state.resolveBinding(_reveal), isTrue);
    expect(_console, findsOneWidget);
    expect(_powerButton, findsOneWidget);

    await tester.tap(_powerButton);
    await tester.pumpAndSettle();
    expect(AppState.telemetryIsOn(state.resolveBinding(_reveal)), isFalse);
    expect(_console, findsNothing);
    expect(_powerButton, findsOneWidget);
    state.dispose();
  });

  testWidgets('PowerButton without revealBinding only toggles its value',
      (tester) async {
    final controls = [_powerTrigger(withReveal: false)];
    final state = _state(controls);
    await _pump(tester, state, controls);

    expect(_powerButton, findsOneWidget);
    final before = AppState.telemetryIsOn(state.resolveBinding(_triggerBinding));
    await tester.tap(_powerButton);
    await tester.pumpAndSettle();
    expect(AppState.telemetryIsOn(state.resolveBinding(_triggerBinding)),
        !before);
    expect(state.resolveBinding(_reveal), isNull);
    expect(_console, findsNothing);
    state.dispose();
  });
}
