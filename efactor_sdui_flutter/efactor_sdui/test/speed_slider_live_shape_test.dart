import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Embedded stacked SPEED slider hides protocolMeta default 01 and iconBubble when hideLabel/showTitle are on widgetTree props',
    (tester) async {
      final schema = <String, dynamic>{
        'theme': <String, dynamic>{
          'colors': <String, dynamic>{
            'primary': '#2563EB',
            'accent': '#2563EB',
            'background': '#F8FAFC',
            'surface': '#FFFFFF',
            'card': '#FFFFFF',
            'text': '#0F172A',
            'mutedText': '#64748B',
            'muted': '#64748B',
            'border': '#E2E8F0',
          },
          'radius': <String, dynamic>{'card': 16.0, 'pill': 999.0},
          'spacing': <String, dynamic>{
            'sm': 8.0,
            'md': 14.0,
            'cardPadding': 14.0,
            'cardGap': 12.0,
          },
          'borders': <String, dynamic>{
            'size': 1.0,
            'color': '#E2E8F0',
            'card': <String, dynamic>{'width': 1.0, 'color': '#E2E8F0'},
          },
          'shadows': <String, dynamic>{
            'card': <String, dynamic>{
              'color': '#0A123246',
              'offsetX': 0.0,
              'offsetY': 12.0,
              'blurRadius': 28.0,
              'spreadRadius': 0.0,
            },
          },
        },
        'extensions': <String, dynamic>{
          'universalUi': <String, dynamic>{
            'designSystem': <String, dynamic>{
              'icons': <String, dynamic>{'size': 22.0, 'color': '#2563EB'},
              'componentStyles': <String, dynamic>{
                'parameterCard': <String, dynamic>{
                  'backgroundColor': '#FFFFFF',
                  'borderColor': '#E2E8F0',
                  'borderWidth': 1.0,
                  'borderRadius': 16.0,
                  'padding': 14.0,
                  'color': '#0F172A',
                  'textColor': '#0F172A',
                  'accentColor': '#2563EB',
                  'parts': <String, dynamic>{
                    'label': <String, dynamic>{
                      'fontSize': 10.0,
                      'fontWeight': 600,
                      'marginBottom': 4.0,
                      'letterSpacing': 0.08,
                      'lineHeight': 1.15,
                      'uppercase': true,
                      'textAlign': 'left',
                      'color': '#64748B',
                    },
                    'value': <String, dynamic>{
                      'fontSize': 15.0,
                      'fontWeight': 600,
                      'lineHeight': 1.35,
                      'letterSpacing': -0.015,
                      'textAlign': 'left',
                      'color': '#0F172A',
                    },
                    'metaChip': <String, dynamic>{
                      'height': 32.0,
                      'minWidth': 40.0,
                      'paddingHorizontal': 8.0,
                      'gap': 5.0,
                      'fontSize': 11.0,
                      'fontWeight': 600,
                      'iconSize': 14.0,
                      'backgroundColor': '#1F2563EB',
                      'color': '#2563EB',
                    },
                  },
                },
              },
            },
          },
        },
        'designSystem': <String, dynamic>{
          'componentStyles': <String, dynamic>{
            'parameterCard': <String, dynamic>{
              'backgroundColor': '#FFFFFF',
              'borderColor': '#E2E8F0',
              'borderWidth': 1.0,
              'borderRadius': 16.0,
              'padding': 14.0,
              'color': '#0F172A',
              'textColor': '#0F172A',
              'accentColor': '#2563EB',
              'parts': <String, dynamic>{
                'label': <String, dynamic>{
                  'fontSize': 10.0,
                  'fontWeight': 600,
                  'marginBottom': 4.0,
                  'letterSpacing': 0.08,
                  'lineHeight': 1.15,
                  'uppercase': true,
                  'textAlign': 'left',
                  'color': '#64748B',
                },
                'value': <String, dynamic>{
                  'fontSize': 15.0,
                  'fontWeight': 600,
                  'lineHeight': 1.35,
                  'letterSpacing': -0.015,
                  'textAlign': 'left',
                  'color': '#0F172A',
                },
                'metaChip': <String, dynamic>{
                  'height': 32.0,
                  'minWidth': 40.0,
                  'paddingHorizontal': 8.0,
                  'gap': 5.0,
                  'fontSize': 11.0,
                  'fontWeight': 600,
                  'iconSize': 14.0,
                  'backgroundColor': '#1F2563EB',
                  'color': '#2563EB',
                },
              },
            },
          },
        },
        'icons': <String, dynamic>{'size': 22.0, 'color': '#2563EB'},
        'controls': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': '1:Speed:command-2-slider',
            'parameterKey': '1_speed_command_2_slider',
            'parameter': 'Speed',
            'parameterName': 'Speed',
            'pageNo': '1',
            'pageId': 'page_1',
            'componentType': 'slider',
            'controlType': 'slider',
            'catalogComponentType': 'slider',
            'flutterWidget': 'Slider',
            'renderAs': 'ParameterCard',
            'binding': 'device.parameters.1_speed_command_2_slider',
            'groupParameter': 'Speed',
            'showGroupCount': false,
            'label': '',
            'fieldLabel': '',
            'icon': 'gauge',
            'metaIcon': 'gauge',
            'protocolMeta': <String, dynamic>{
              'default': '01',
              'minimum': '01',
              'maximum': '05',
              'step': '1',
            },
            'props': <String, dynamic>{
              'min': 1,
              'max': 5,
              'step': 1,
              'activeColor': '#2563EB',
              'inactiveColor': '#D9DEEB',
              'showGroupCount': false,
              'hideGroupCount': true,
            },
            'styles': <String, dynamic>{
              'cardColor': '#FFFFFF',
              'borderColor': '#E2E8F0',
              'accentColor': '#2563EB',
              'iconColor': '#2563EB',
              'textColor': '#0F172A',
              'valueColor': '#0F172A',
              'leftAccent': <String, dynamic>{
                'width': 3.0,
                'colorStart': '#94A3B8',
                'colorEnd': '#2563EB',
              },
              'iconBubble': <String, dynamic>{
                'size': 42.0,
                'width': 42.0,
                'height': 42.0,
                'shape': 'circle',
                'iconSize': 22.0,
                'backgroundColor': '#242563EB',
                'iconColor': '#2563EB',
              },
            },
            'component': <String, dynamic>{
              'type': 'slider',
              'catalogComponentType': 'slider',
              'renderMode': 'dynamic',
              'flutterWidget': 'Slider',
              'binding': 'device.parameters.1_speed_command_2_slider',
              'props': <String, dynamic>{
                'min': 1,
                'max': 5,
                'step': 1,
                'label': '',
                'title': '',
                'showTitle': false,
                'hideLabel': true,
                'textColor': '#0F172A',
                'valueColor': '#0F172A',
              },
              'widgetTree': <String, dynamic>{
                'type': 'ParameterCard',
                'properties': <String, dynamic>{
                  'binding': 'device.parameters.1_speed_command_2_slider',
                  'props': <String, dynamic>{
                    'label': '',
                    'title': '',
                    'showTitle': false,
                    'hideLabel': true,
                    'value': '',
                    'icon': 'gauge',
                    'variant': 'slider',
                    'layout': 'stacked',
                  },
                },
                'style': <String, dynamic>{
                  'color': '#0F172A',
                  'textColor': '#0F172A',
                  'valueColor': '#0F172A',
                },
                'children': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'type': 'schemaSlider',
                    'properties': <String, dynamic>{
                      'binding': 'device.parameters.1_speed_command_2_slider',
                      'props': <String, dynamic>{
                        'min': 1,
                        'max': 5,
                        'step': 1,
                        'useLiveBinding': true,
                        'showMinMaxLabels': true,
                        'activeColor': '#2563EB',
                        'inactiveColor': '#E2E8F0',
                        'activeTrackColor': '#2563EB',
                        'inactiveTrackColor': '#E2E8F0',
                        'thumbColor': '#2563EB',
                        'labelColor': '#64748B',
                        'valueColor': '#2563EB',
                        'rangeFontSize': 10,
                        'rangeFontWeight': 600,
                        'currentValueFontSize': 13,
                        'currentValueFontWeight': 600,
                        'container': <String, dynamic>{
                          'visible': true,
                          'backgroundColor': '#F8FAFC',
                          'borderColor': '#00000000',
                          'borderWidth': 0,
                          'borderRadius': 16,
                          'padding': 14,
                        },
                        'visual': <String, dynamic>{
                          'minLabel': 'Min 1',
                          'maxLabel': 'Max 5',
                          'rangeFontSize': 10,
                          'rangeFontWeight': 600,
                          'currentValueFontSize': 13,
                          'currentValueFontWeight': 600,
                          'activeTrackColor': '#2563EB',
                          'inactiveTrackColor': '#E2E8F0',
                          'thumbColor': '#2563EB',
                        },
                      },
                    },
                  },
                ],
              },
            },
          },
          <String, dynamic>{
            'id': '1:get_status:response-3-slider',
            'parameterKey': '1_get_status_response_3_slider',
            'parameter': 'get_status',
            'parameterName': 'get_status',
            'pageNo': '1',
            'pageId': 'page_1',
            'componentType': 'slider',
            'controlType': 'slider',
            'catalogComponentType': 'slider',
            'flutterWidget': 'Slider',
            'renderAs': 'ParameterCard',
            'binding': 'device.parameters.1_get_status_response_3_slider',
            'groupParameter': 'Get status',
            'showGroupCount': false,
            'label': 'Speed',
            'fieldLabel': 'Speed',
            'readOnly': true,
            'props': <String, dynamic>{
              'min': 1,
              'max': 5,
              'step': 1,
              'hideLabel': false,
              'showTitle': true,
              'showGroupCount': false,
              'hideGroupCount': true,
            },
            'component': <String, dynamic>{
              'type': 'slider',
              'flutterWidget': 'Slider',
              'binding': 'device.parameters.1_get_status_response_3_slider',
              'widgetTree': <String, dynamic>{
                'type': 'ParameterCard',
                'properties': <String, dynamic>{
                  'binding': 'device.parameters.1_get_status_response_3_slider',
                  'props': <String, dynamic>{
                    'label': 'Speed',
                    'title': 'Speed',
                    'showTitle': true,
                    'hideLabel': false,
                    'layout': 'stacked',
                  },
                },
                'children': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'type': 'schemaSlider',
                    'properties': <String, dynamic>{
                      'binding':
                          'device.parameters.1_get_status_response_3_slider',
                      'props': <String, dynamic>{
                        'min': 1,
                        'max': 5,
                        'step': 1,
                        'activeColor': '#2563EB',
                        'inactiveColor': '#E2E8F0',
                        'valueColor': '#2563EB',
                      },
                    },
                  },
                ],
              },
            },
          },
        ],
        'state': <String, dynamic>{
          'parameters': <String, dynamic>{
            '1_speed_command_2_slider': <String, dynamic>{
              'type': 'number',
              'value': 2,
              'readOnly': false,
              'constraints': <String, dynamic>{
                'minimum': 1,
                'maximum': 5,
                'step': 1,
              },
            },
            '1_get_status_response_3_slider': <String, dynamic>{
              'type': 'number',
              'value': 3,
              'readOnly': true,
              'constraints': <String, dynamic>{
                'minimum': 1,
                'maximum': 5,
                'step': 1,
              },
            },
          },
        },
        'ui': <String, dynamic>{
          'widgetTree': <String, dynamic>{
            'type': 'schemaControlList',
            'properties': <String, dynamic>{
              'renderMode': 'schemaControls',
              'source': 'controls',
              'pageNo': '1',
              'pageId': 'page_1',
              'controlIds': <String>[
                '1:Speed:command-2-slider',
                '1:get_status:response-3-slider',
              ],
            },
          },
        },
      };

      final state = AppState(schema);
      state.setBinding(
        'device.parameters.1_speed_command_2_slider',
        2,
        dispatch: false,
      );
      final renderer = SduiRenderer(state);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => SingleChildScrollView(
                child: renderer.build(
                  context,
                  Map<String, dynamic>.from(
                    (schema['ui'] as Map)['widgetTree'] as Map,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // Standalone SPEED title + the GET STATUS Speed row caption (schema
      // label.uppercase). The standalone slider's hidden inner label must not
      // add a third.
      expect(find.text('SPEED'), findsNWidgets(2));
      expect(find.text('01'), findsNothing);
      expect(find.text('1 Control'), findsNothing);

      final valueText = tester.widget<Text>(find.text('2'));
      expect(valueText.style?.color, const Color(0xFF2563EB));

      // Embedded standalone SPEED slider should not wrap in a 42x42 iconBubble.
      final speedContainers = tester
          .widgetList<Container>(
            find.descendant(
              of: find.byKey(const ValueKey('1:Speed:command-2-slider')),
              matching: find.byType(Container),
            ),
          )
          .where((c) {
            final b = c.constraints;
            return b != null && b.maxWidth == 42.0 && b.maxHeight == 42.0;
          });
      expect(speedContainers, isEmpty);
    },
  );
}
