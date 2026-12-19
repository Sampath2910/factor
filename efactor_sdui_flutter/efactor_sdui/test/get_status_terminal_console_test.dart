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

// WEB terminal look for the Get Status console. Every colour, the prompt and
// the font come from the response control's component.props (variant
// "terminal"); nothing is fixed in Flutter.
Map<String, dynamic> _terminalResponse(int i, String line) {
  final control = _response(i, line);
  (control['component'] as Map)['props'] = <String, dynamic>{
    'statusConsoleLine': line,
    'variant': 'terminal',
    'promptSymbol': '>',
    'fontFamily': 'monospace',
    'fillColor': '#0B0F17',
    'textColor': '#E5E7EB',
    'valueColor': '#5EEAD4',
  };
  return control;
}

List<TextSpan> _spans(WidgetTester tester) {
  final text = tester.widget<SelectableText>(
    find.descendant(of: _console, matching: find.byType(SelectableText)),
  );
  final root = text.textSpan!;
  return root.children!.whereType<TextSpan>().toList();
}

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

  testWidgets('terminal variant: prompt, key and value colours from schema',
      (tester) async {
    final controls = [
      _trigger(extraProps: {'statusConsoleText': 'power=off\nchildlock=on'}),
      _terminalResponse(0, 'power=off'),
      _terminalResponse(1, 'childlock=on'),
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);

    expect(find.text('Check Status'), findsOneWidget);
    await tester.tap(find.text('Check Status'));
    await tester.pumpAndSettle();
    expect(_console, findsOneWidget);

    final box = tester.widget<Container>(_console);
    expect((box.decoration as BoxDecoration).color, const Color(0xFF0B0F17));

    final spans = _spans(tester);
    final visible = spans.where((s) => s.text != '\n').toList();
    expect(visible.map((s) => s.text).toList(), [
      '> ', 'power=', 'off',
      '> ', 'childlock=', 'on',
    ]);
    // Prompt and key use textColor (no promptColor published); values cyan.
    expect(visible[0].style!.color, const Color(0xFFE5E7EB));
    expect(visible[1].style!.color, const Color(0xFFE5E7EB));
    expect(visible[2].style!.color, const Color(0xFF5EEAD4));
    expect(visible[5].style!.color, const Color(0xFF5EEAD4));

    final text = tester.widget<SelectableText>(
      find.descendant(of: _console, matching: find.byType(SelectableText)),
    );
    expect(text.style!.fontFamily, 'monospace');
    expect(text.style!.color, const Color(0xFFE5E7EB));
    state.dispose();
  });

  testWidgets('a line already starting with the prompt keeps one prompt',
      (tester) async {
    final controls = [
      _trigger(extraProps: {
        'statusConsoleText': '> power=off',
        'variant': 'terminal',
        'promptSymbol': '>',
        'textColor': '#E5E7EB',
        'valueColor': '#5EEAD4',
      }),
      _response(0, 'power=off'),
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);
    await tester.tap(find.text('Check Status'));
    await tester.pumpAndSettle();

    final texts = _spans(tester).map((s) => s.text).toList();
    // Every line has exactly one prompt span and no text repeats it.
    final lines = texts.where((t) => t != '\n').toList();
    expect(lines.where((t) => t == '> ').length, greaterThan(0));
    expect(lines.where((t) => t != '> ' && t!.trimLeft().startsWith('>')),
        isEmpty);
    expect(texts, contains('off'));
    state.dispose();
  });

  testWidgets('without variant terminal the console is unchanged',
      (tester) async {
    final controls = [
      _trigger(extraProps: {'statusConsoleText': 'power=off\nchildlock=on'}),
      _response(0, 'power=off'),
      // Styling on a non-terminal row must not leak into the console.
      _response(1, 'childlock=on')
        ..['component'] = <String, dynamic>{
          'props': <String, dynamic>{
            'statusConsoleLine': 'childlock=on',
            'valueColor': '#FF0000',
            'promptSymbol': '#',
          },
        },
    ];
    final state = _state(controls);
    await _pump(tester, state, controls);
    await tester.tap(find.text('Check Status'));
    await tester.pumpAndSettle();

    expect(find.text('power=off\nchildlock=on'), findsOneWidget);
    final text = tester.widget<SelectableText>(
      find.descendant(of: _console, matching: find.byType(SelectableText)),
    );
    expect(text.textSpan, isNull);
    // Theme colours as before.
    expect(text.style!.color, const Color(0xFFF8FAFC));
    state.dispose();
  });
}
