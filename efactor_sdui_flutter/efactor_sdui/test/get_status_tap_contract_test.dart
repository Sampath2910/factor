import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/sdui/tap_diagnostic_inspector.dart';
import 'package:efactor_sdui/services/device_command_transport.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Backend Get Status tap contract (18 Dec):
// - tap handlers only in controls[].events (onTap send + onTap update toggle)
// - component.events is empty
// - one write action in control.action
// - revealsResponse only on the command control
// - response rows: no revealsResponse, no tap/send events
// Accept: one tap = one device write, panel opens / closes on each tap,
// button shows "Check Status", no power icon.

class _RecordingTransport implements DeviceCommandTransport {
  final List<DeviceCommandRequest> requests = [];

  @override
  Future<DeviceCommandResult> send(DeviceCommandRequest request) async {
    requests.add(request);
    return const DeviceCommandResult(status: DeviceCommandStatus.accepted);
  }
}

const _reveal = 'state.getStatusResponse.3_command_get_status.open';
const _binding = 'device.parameters.3_command_get_status_command_3_button';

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
      'ui_type': 'Button',
    },
    {
      'Field_description': 'Terminator',
      'default_name': 'Terminator',
      'value': '0A',
      'byte_start_position': 3,
      'no_of_bytes': 1,
    },
  ],
  'response': [
    {'default_name': 'Power', 'ui_type': 'Toggle Switch'},
  ],
};

Map<String, dynamic> _command({required bool revealBindingProp}) =>
    <String, dynamic>{
      'id': '3:command_get_status:command-3-button',
      'parameter': 'Command Get Status',
      'parameterName': 'Command Get Status',
      'label': 'Check Status',
      'binding': _binding,
      'componentType': 'elevatedButton',
      'flutterWidget': 'ElevatedButton',
      'valueType': 'trigger',
      'icon': 'refresh',
      'value': 'OFF',
      'revealsResponse': true,
      'deviceFrame': _frame,
      'rightAccessory': {'type': 'elevatedButton', 'label': 'Check Status'},
      'action': {'type': 'send', 'binding': _binding},
      'events': [
        {
          'event': 'onTap',
          'action': {'type': 'send', 'binding': _binding},
        },
        {
          'event': 'onTap',
          'action': {'type': 'update', 'binding': _reveal, 'toggle': true},
        },
      ],
      'component': <String, dynamic>{
        'displayValue': 'Check Status',
        'props': <String, dynamic>{
          'label': 'Check Status',
          if (revealBindingProp) 'revealBinding': _reveal,
          'backgroundColor': '#2563EB',
          'textColor': '#FFFFFF',
          'borderRadius': 10,
          'padding': 8,
        },
        'events': const <dynamic>[],
      },
    };

Map<String, dynamic> _responseRow() => <String, dynamic>{
      'id': '3:command_get_status:response-0-switch',
      'parameter': 'Command Get Status',
      'binding': 'device.parameters.3_command_get_status_response_0_switch',
      'componentType': 'switch',
      'flutterWidget': 'Switch',
      'rightAccessory': {'type': 'switch'},
      'value': 'OFF',
      'deviceFrame': _frame,
      'visibleWhen': _reveal,
      'component': <String, dynamic>{
        'props': <String, dynamic>{'statusConsoleLine': 'power=off'},
        'events': const <dynamic>[],
      },
    };

AppState _state(
  List<Map<String, dynamic>> controls,
  DeviceCommandTransport transport,
) =>
    AppState(
      <String, dynamic>{
        '_clientConnection': {'modelId': 'M1', 'nodeId': 'N1'},
        'state': {'online': true},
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
      transport: transport,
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

bool _isOpen(AppState state) =>
    AppState.telemetryIsOn(state.resolveBinding(_reveal));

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

  for (final revealBindingProp in [true, false]) {
    final label = revealBindingProp
        ? 'with props.revealBinding'
        : 'reveal only in controls[].events';

    testWidgets('$label: Check Status button, no power icon', (tester) async {
      final transport = _RecordingTransport();
      final controls = [
        _command(revealBindingProp: revealBindingProp),
        _responseRow(),
      ];
      final state = _state(controls, transport);
      await _pump(tester, state, controls);

      expect(find.text('Check Status'), findsOneWidget);
      expect(find.byIcon(Icons.power_settings_new), findsNothing);
      expect(find.byType(ElevatedButton), findsOneWidget);
      state.dispose();
    });

    testWidgets('$label: one tap = one write, panel toggles each tap',
        (tester) async {
      final transport = _RecordingTransport();
      final controls = [
        _command(revealBindingProp: revealBindingProp),
        _responseRow(),
      ];
      final state = _state(controls, transport);
      await _pump(tester, state, controls);
      expect(_isOpen(state), isFalse);

      await tester.tap(find.text('Check Status'));
      await tester.pumpAndSettle();
      expect(transport.requests, hasLength(1), reason: 'first tap writes once');
      expect(_isOpen(state), isTrue, reason: 'first tap opens the panel');
      expect(_console, findsOneWidget);

      await tester.tap(find.text('Check Status'));
      await tester.pumpAndSettle();
      expect(transport.requests, hasLength(2),
          reason: 'second tap writes once more');
      expect(_isOpen(state), isFalse, reason: 'second tap closes the panel');
      expect(_console, findsNothing);
      state.dispose();
    });
  }
}
