import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:efactor_sdui/sdui/component_registry.dart';
import 'package:efactor_sdui/sdui/icons.dart';
import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/state/app_state.dart';

/// EF-001SOCKET_6A01 Page 1 shape: a Get Status timer slider whose schema
/// sends `visual.icon: "clock"` for the TIMER title. The web draws that clock
/// beside "TIMER"; the app used to draw only a small hollow circle.
Future<void> _pumpTimer(
  WidgetTester tester, {
  Map<String, dynamic>? visual,
}) async {
  final sliderProps = <String, dynamic>{
    'variant': 'timer',
    'kicker': 'TIMER',
    'valueSuffix': 's',
    'min': 0,
    'max': 255,
    'step': 1,
    'activeColor': '#10B981',
    'inactiveColor': '#D1FAE5',
    'labelColor': '#64748B',
    'valueColor': '#1E293B',
    'rangeFontSize': 12,
    'currentValueFontSize': 14,
    'rangeFontWeight': 600,
    'currentValueFontWeight': 600,
    'kickerColor': '#64748B',
    'kickerFontSize': 12,
    'kickerFontWeight': 800,
    'trackHeight': 8,
    'thumbRadius': 9,
    'thumbBorderColor': '#FFFFFF',
    'thumbBorderWidth': 2,
    'showTickMarks': false,
    'label': 'Timer',
    if (visual != null) 'visual': visual,
  };
  final timer = <String, dynamic>{
    'id': 'timer-control',
    'parameter': 'Timer',
    'parameterName': 'Timer',
    'label': 'Timer',
    'binding': 'device.parameters.timer_value',
    'componentType': 'slider',
    'controlType': 'slider',
    'valueType': 'number',
    'icon': 'clock',
    'value': 0,
    'deviceFrame': {'name': 'Timer'},
    'props': sliderProps,
    'component': {'type': 'slider', 'props': sliderProps},
  };
  final controls = [timer];
  final appState = AppState(<String, dynamic>{
    'controls': controls,
    'icons': {
      'library': {
        'source': 'inline-svg',
        'paths': {
          'clock':
              '<circle cx="12" cy="12" r="10"/><polyline points="12 6 12 12 16 14"/>',
        },
      },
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
      },
      'radius': {'card': 12},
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
  });
  addTearDown(appState.dispose);
  final renderer = SduiRenderer(appState);

  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: renderer.renderControlGroup(controls: controls, embedded: false),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Finder _kickerIcon(String name) => find.byWidgetPredicate(
      (w) => w is SduiIcon && w.name == name,
    );

void main() {
  testWidgets('TIMER title draws the schema clock icon (visual.icon)',
      (tester) async {
    await _pumpTimer(tester, visual: {'icon': 'clock', 'label': 'TIMER'});

    expect(find.text('TIMER'), findsOneWidget);
    expect(_kickerIcon('clock'), findsOneWidget);
    // The clock sits in the same row as the TIMER title.
    final row =
        find.ancestor(of: find.text('TIMER'), matching: find.byType(Row));
    expect(
      find.descendant(of: row.first, matching: _kickerIcon('clock')),
      findsOneWidget,
    );
  });

  testWidgets('no visual.icon -> no icon added beside the title',
      (tester) async {
    await _pumpTimer(tester);

    expect(find.text('TIMER'), findsOneWidget);
    expect(find.byType(SduiIcon), findsNothing);
  });

  group('slider title icon from the control slider node (real schema shape)',
      () {
    Map<String, dynamic> control(String binding,
            {String? nodeIcon, String? accessoryIcon}) =>
        {
          'binding': binding,
          'componentType': 'slider',
          if (accessoryIcon != null)
            'rightAccessory': {
              'visual': {'icon': accessoryIcon},
            },
          'component': {
            'type': 'slider',
            'props': <String, dynamic>{},
            'widgetTree': {
              'type': 'ParameterCard',
              'children': [
                {
                  'type': 'metaChip',
                  'properties': {
                    'props': {'icon': 'gauge'}
                  }
                },
                {
                  'type': 'schemaSlider',
                  'properties': {
                    'binding': binding,
                    'props': {
                      if (nodeIcon != null) 'visual': {'icon': nodeIcon},
                    },
                  },
                },
              ],
            },
          },
        };

    test('reads visual.icon of the slider node with the same binding', () {
      final state = AppState({
        'controls': [control('device.parameters.timer', nodeIcon: 'clock')],
      });
      addTearDown(state.dispose);
      expect(
        ComponentRegistry.sliderVisualIconFromControl(
            state, 'device.parameters.timer'),
        'clock',
      );
    });

    test('uses the slider node, not rightAccessory, when they differ', () {
      // Resistor Calibration in EF-001SOCKET_6A01: node=settings, accessory=clock.
      final state = AppState({
        'controls': [
          control('device.parameters.resistor',
              nodeIcon: 'settings', accessoryIcon: 'clock'),
        ],
      });
      addTearDown(state.dispose);
      expect(
        ComponentRegistry.sliderVisualIconFromControl(
            state, 'device.parameters.resistor'),
        'settings',
      );
    });

    test('no visual.icon, unknown binding or empty binding -> empty', () {
      final state = AppState({
        'controls': [control('device.parameters.plain')],
      });
      addTearDown(state.dispose);
      expect(
          ComponentRegistry.sliderVisualIconFromControl(
              state, 'device.parameters.plain'),
          '');
      expect(
          ComponentRegistry.sliderVisualIconFromControl(
              state, 'device.parameters.other'),
          '');
      expect(ComponentRegistry.sliderVisualIconFromControl(state, ''), '');
    });
  });
}
