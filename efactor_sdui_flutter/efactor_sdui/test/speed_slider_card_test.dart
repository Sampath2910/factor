import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _speedSchema({
  bool hideGroupCount = true,
  bool includeInlineSliderChild = true,
  bool omitHideLabelAndUseDarkCatalogValueColor = false,
}) {
  return <String, dynamic>{
    'theme': <String, dynamic>{
      'colors': <String, dynamic>{
        'card': '#FFFFFF',
        'cardBackground': '#FFFFFF',
        'border': '#E2E8F0',
        'cardBorder': '#E2E8F0',
        'text': '#0F172A',
        'textPrimary': '#0F172A',
        'accent': '#2563EB',
        'primary': '#2563EB',
        'chipBackground': '#1F2563EB',
        'chipText': '#2563EB',
      },
      'borders': <String, dynamic>{'size': 1},
      'radius': <String, dynamic>{'card': 16},
      'spacing': <String, dynamic>{'cardPadding': 14},
      'typography': <String, dynamic>{
        'bodySize': 14,
        'bodyWeight': 600,
      },
    },
    'extensions': <String, dynamic>{
      'universalUi': <String, dynamic>{
        'designSystem': <String, dynamic>{
          'icons': <String, dynamic>{'size': 20},
          'componentStyles': <String, dynamic>{
            'parameterCard': <String, dynamic>{
              'backgroundColor': '#FFFFFF',
              'borderColor': '#E2E8F0',
              'borderWidth': 1,
              'borderRadius': 16,
              'padding': 14,
              'parts': <String, dynamic>{
                'label': <String, dynamic>{
                  'color': '#64748B',
                  'fontSize': 12,
                  'fontWeight': 700,
                  'uppercase': true,
                },
                'metaChip': <String, dynamic>{
                  'height': 24,
                  'minWidth': 40,
                  'paddingHorizontal': 8,
                  'fontSize': 11,
                  'fontWeight': 600,
                  'backgroundColor': '#1F2563EB',
                  'color': '#2563EB',
                },
              },
            },
          },
        },
      },
    },
    'components': <String, dynamic>{
      'catalog': <Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'slider',
          'baseType': 'slider',
          'flutterWidget': 'Slider',
          'position': 'stacked',
          'layout': 'stacked',
          'widgetTree': <String, dynamic>{
            'type': 'schemaSlider',
            'properties': <String, dynamic>{
              'binding': '{{binding}}',
              'props': <String, dynamic>{
                'min': 1,
                'max': 5,
                'step': 1,
                'useLiveBinding': true,
                'showMinMaxLabels': true,
                'activeColor': '#2563EB',
                'inactiveColor': '#E2E8F0',
                'trackHeight': 8,
                'thumbRadius': 9,
                'thumbBorderColor': '#FFFFFF',
                'thumbBorderWidth': 2,
                'labelColor': '#64748B',
                'valueColor': omitHideLabelAndUseDarkCatalogValueColor
                    ? '#0F172A'
                    : '#2563EB',
                'rangeFontSize': 10,
                'rangeFontWeight': 600,
                'currentValueFontSize': 13,
                'currentValueFontWeight': 600,
                'showTickMarks': false,
                'container': <String, dynamic>{
                  'visible': true,
                  'backgroundColor': '#F8FAFC',
                  'borderColor': '#00000000',
                  'borderWidth': 0,
                  'borderRadius': 16,
                  'padding': 14,
                },
              },
            },
          },
        },
      ],
    },
    'pages': <Map<String, dynamic>>[
      <String, dynamic>{
        'id': 'page_1',
        'pageNo': '1',
        'controlIds': <String>['1:Speed:command-2-slider'],
      },
    ],
    'controls': <Map<String, dynamic>>[
      <String, dynamic>{
        'id': '1:Speed:command-2-slider',
        'parameter': 'Speed',
        'parameterName': 'Speed',
        'pageNo': '1',
        'componentType': 'slider',
        'catalogComponentType': 'slider',
        'componentTypeSource': 'api',
        'valueType': 'number',
        'binding': 'device.parameters.1_speed_command_2_slider',
        'initialValue': 3,
        'value': '01',
        'props': <String, dynamic>{
          'min': 1,
          'max': 5,
          'step': 1,
          'activeColor': '#2563EB',
          'inactiveColor': '#D9DEEB',
          if (hideGroupCount) 'showGroupCount': false,
          if (hideGroupCount) 'hideGroupCount': true,
          'hideLabel': true,
          'showTitle': false,
          'textColor': '#0F172A',
          'valueColor': '#0F172A',
        },
        'component': <String, dynamic>{
          'type': 'slider',
          'catalogComponentType': 'slider',
          'widgetTree': <String, dynamic>{
            'type': 'ParameterCard',
            'properties': <String, dynamic>{
              'binding': 'device.parameters.1_speed_command_2_slider',
              'props': <String, dynamic>{
                'label': '',
                'title': '',
                'showTitle': false,
                if (!omitHideLabelAndUseDarkCatalogValueColor) 'hideLabel': true,
                'layout': 'stacked',
                'cardStyle': <String, dynamic>{
                  'fieldLabel': <String, dynamic>{
                    'color': '#64748B',
                    'fontSize': 10,
                    'fontWeight': 600,
                    'marginBottom': 4,
                  },
                  'fieldValue': <String, dynamic>{
                    'color': '#0F172A',
                    'fontSize': 15,
                    'fontWeight': 600,
                  },
                  'iconBubble': <String, dynamic>{
                    'size': 42,
                    'width': 42,
                    'height': 42,
                    'iconSize': 22,
                    'backgroundColor': '#242563EB',
                    'iconColor': '#2563EB',
                  },
                },
              },
            },
            if (includeInlineSliderChild)
              'children': <Map<String, dynamic>>[
                <String, dynamic>{
                  'type': 'schemaSlider',
                  'properties': <String, dynamic>{
                    'binding': 'device.parameters.1_speed_command_2_slider',
                    'props': <String, dynamic>{
                      'min': 1,
                      'max': 5,
                      'step': 1,
                      'showMinMaxLabels': true,
                      'activeColor': '#2563EB',
                      'inactiveColor': '#E2E8F0',
                      'trackHeight': 8,
                      'thumbRadius': 9,
                      'thumbBorderColor': '#FFFFFF',
                      'thumbBorderWidth': 2,
                      'labelColor': '#64748B',
                      'rangeFontSize': 10,
                      'rangeFontWeight': 600,
                      'currentValueFontSize': 13,
                      'currentValueFontWeight': 600,
                      'showTickMarks': false,
                    },
                  },
                },
              ],
          },
        },
      },
    ],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'SPEED group renders blue dot, hides 1 Control badge, omits raw 01, and renders active value in blue',
      (WidgetTester tester) async {
    final state = AppState(_speedSchema());
    final renderer = SduiRenderer(state);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Builder(
              builder: (context) => renderer.build(context, <String, dynamic>{
                'type': 'schemaControlList',
                'properties': <String, dynamic>{
                  'props': <String, dynamic>{
                    'filterBy': 'pageNo',
                    'pageNo': '1',
                  },
                },
              }),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Leading 7x7 blue accent dot before SPEED header.
    final dot = tester.widgetList<Container>(find.byType(Container)).where((c) {
      final d = c.decoration;
      return d is BoxDecoration &&
          d.shape == BoxShape.circle &&
          d.color == const Color(0xFF2563EB) &&
          c.constraints?.maxWidth == 7;
    });
    expect(dot.length, 1);

    expect(find.text('SPEED'), findsOneWidget);
    expect(find.text('1 Control'), findsNothing);
    expect(find.text('01'), findsNothing);

    final valueText = tester.widget<Text>(find.text('3'));
    expect(valueText.style?.color, const Color(0xFF2563EB));

    // Updating the slider binding keeps the new value in blue (#2563EB).
    state.setBinding('device.parameters.1_speed_command_2_slider', 5,
        dispatch: false);
    await tester.pumpAndSettle();

    final updatedText = tester.widget<Text>(find.text('5'));
    expect(updatedText.style?.color, const Color(0xFF2563EB));
  });

  testWidgets(
      'Groups without hideGroupCount keep the Control badge intact',
      (WidgetTester tester) async {
    final state = AppState(
      _speedSchema(hideGroupCount: false, includeInlineSliderChild: false),
    );
    final renderer = SduiRenderer(state);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Builder(
              builder: (context) => renderer.build(context, <String, dynamic>{
                'type': 'schemaControlList',
                'properties': <String, dynamic>{
                  'props': <String, dynamic>{
                    'filterBy': 'pageNo',
                    'pageNo': '1',
                  },
                },
              }),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('SPEED'), findsOneWidget);
    expect(find.text('1 Control'), findsOneWidget);
    expect(find.text('01'), findsNothing);
    expect(tester.widget<Text>(find.text('3')).style?.color,
        const Color(0xFF2563EB));
  });

  testWidgets(
      'Cached schema with #0F172A catalog valueColor and omitted hideLabel still renders blue value and omits icon bubble',
      (WidgetTester tester) async {
    final state = AppState(
      _speedSchema(
        includeInlineSliderChild: false,
        omitHideLabelAndUseDarkCatalogValueColor: true,
      ),
    );
    final renderer = SduiRenderer(state);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Builder(
              builder: (context) => renderer.build(context, <String, dynamic>{
                'type': 'schemaControlList',
                'properties': <String, dynamic>{
                  'props': <String, dynamic>{
                    'filterBy': 'pageNo',
                    'pageNo': '1',
                  },
                },
              }),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('01'), findsNothing);
    expect(find.text('1 Control'), findsNothing);
    expect(tester.widget<Text>(find.text('3')).style?.color,
        const Color(0xFF2563EB));
    expect(find.byType(Icon), findsNothing);
  });
}
