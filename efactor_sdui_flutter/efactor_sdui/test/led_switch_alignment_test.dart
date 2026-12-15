import 'package:efactor_sdui/sdui/renderer.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, dynamic> baseThemeAndDesign() => <String, dynamic>{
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
            'toggleOn': '#2563EB',
            'toggleOff': '#CBD5E1',
          },
          'radius': <String, dynamic>{'card': 16.0, 'button': 14.0, 'pill': 999.0},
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
        'icons': <String, dynamic>{'size': 22.0, 'color': '#2563EB'},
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
                  'layout': <String, dynamic>{
                    'type': 'grid',
                    'columns': <String>['auto', '1fr', 'auto'],
                    'gap': 10.0,
                    'alignItems': 'center',
                  },
                  'parts': <String, dynamic>{
                    'label': <String, dynamic>{
                      'fontSize': 10.0,
                      'fontWeight': 600,
                      'marginBottom': 4.0,
                      'uppercase': true,
                      'color': '#64748B',
                    },
                    'value': <String, dynamic>{
                      'fontSize': 15.0,
                      'fontWeight': 600,
                      'color': '#0F172A',
                    },
                    'switch': <String, dynamic>{
                      'trackWidth': 52.0,
                      'trackHeight': 28.0,
                      'thumbSize': 22.0,
                      'onTrackColor': '#2563EB',
                      'offTrackColor': '#CBD5E1',
                      'onThumbColor': '#FFFFFF',
                      'offThumbColor': '#FFFFFF',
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
      };

  testWidgets(
    'Row Switch accessory stays aligned to trailing right edge instead of middle',
    (tester) async {
      final schema = <String, dynamic>{
        ...baseThemeAndDesign(),
        'controls': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': '1:Led:command-2-toggle-switch',
            'parameterKey': '1_led_command_2_toggle_switch',
            'parameter': 'Led',
            'parameterName': 'Led',
            'pageNo': '1',
            'pageId': 'page_1',
            'componentType': 'switch',
            'controlType': 'switch',
            'flutterWidget': 'Switch',
            'renderAs': 'ParameterCard',
            'binding': 'device.parameters.1_led_command_2_toggle_switch',
            'groupParameter': 'Led',
            'showGroupCount': false,
            'label': '',
            'fieldLabel': '',
            'icon': 'lightbulb',
            'styles': <String, dynamic>{
              'iconBubble': <String, dynamic>{
                'size': 42.0,
                'width': 42.0,
                'height': 42.0,
                'iconSize': 22.0,
                'backgroundColor': '#242563EB',
                'iconColor': '#2563EB',
              },
            },
            'component': <String, dynamic>{
              'type': 'switch',
              'flutterWidget': 'Switch',
              'binding': 'device.parameters.1_led_command_2_toggle_switch',
              'widgetTree': <String, dynamic>{
                'type': 'ParameterCard',
                'properties': <String, dynamic>{
                  'binding': 'device.parameters.1_led_command_2_toggle_switch',
                  'props': <String, dynamic>{
                    'label': '',
                    'title': '',
                    'showTitle': false,
                    'hideLabel': true,
                    'value': 'ON',
                    'icon': 'lightbulb',
                    'variant': 'switch',
                    'layout': 'row',
                  },
                },
                'children': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'type': 'Switch',
                    'properties': <String, dynamic>{
                      'binding':
                          'device.parameters.1_led_command_2_toggle_switch',
                      'props': <String, dynamic>{
                        'activeTrackColor': '#2563EB',
                        'inactiveTrackColor': '#CBD5E1',
                        'activeThumbColor': '#FFFFFF',
                        'inactiveThumbColor': '#FFFFFF',
                        'trackWidth': 52.0,
                        'trackHeight': 28.0,
                        'thumbSize': 22.0,
                      },
                    },
                  },
                ],
              },
            },
          },
          <String, dynamic>{
            'id': '1:name:command-0-text',
            'parameterKey': '1_name_command_0_text',
            'parameter': 'name',
            'parameterName': 'name',
            'pageNo': '1',
            'pageId': 'page_1',
            'componentType': 'textField',
            'controlType': 'textField',
            'flutterWidget': 'TextField',
            'renderAs': 'ParameterCard',
            'binding': 'device.parameters.1_name_command_0_text',
            'groupParameter': 'name',
            'showGroupCount': false,
            'label': 'name',
            'fieldLabel': 'name',
            'icon': 'cpu',
            'styles': <String, dynamic>{
              'iconBubble': <String, dynamic>{
                'size': 42.0,
                'width': 42.0,
                'height': 42.0,
                'iconSize': 22.0,
                'backgroundColor': '#242563EB',
                'iconColor': '#2563EB',
              },
            },
            'component': <String, dynamic>{
              'type': 'textField',
              'flutterWidget': 'TextField',
              'binding': 'device.parameters.1_name_command_0_text',
              'widgetTree': <String, dynamic>{
                'type': 'ParameterCard',
                'properties': <String, dynamic>{
                  'binding': 'device.parameters.1_name_command_0_text',
                  'props': <String, dynamic>{
                    'label': 'name',
                    'layout': 'row',
                  },
                },
                'children': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'type': 'TextField',
                    'properties': <String, dynamic>{
                      'binding': 'device.parameters.1_name_command_0_text',
                      'props': <String, dynamic>{
                        'textColor': '#0F172A',
                        'borderColor': '#E2E8F0',
                        'focusedBorderColor': '#2563EB',
                        'borderRadius': 12.0,
                        'horizontalPadding': 12.0,
                        'verticalPadding': 10.0,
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
            '1_led_command_2_toggle_switch': <String, dynamic>{
              'type': 'boolean',
              'value': true,
              'readOnly': false,
            },
            '1_name_command_0_text': <String, dynamic>{
              'type': 'string',
              'value': 'motor',
              'readOnly': false,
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
                '1:Led:command-2-toggle-switch',
                '1:name:command-0-text',
              ],
            },
          },
        },
      };

      final state = AppState(schema);
      final renderer = SduiRenderer(state);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 390,
              child: Builder(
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
        ),
      );
      await tester.pump();

      final ledCard = find.byKey(
        const ValueKey('1:Led:command-2-toggle-switch'),
      );
      final switchBox = find.descendant(
        of: ledCard,
        matching: find.byWidgetPredicate(
          (w) => w is SizedBox && w.width == 52.0 && w.height == 28.0,
        ),
      );
      expect(ledCard, findsOneWidget);
      expect(switchBox, findsOneWidget);

      final cardRect = tester.getRect(ledCard);
      final switchRect = tester.getRect(switchBox);
      // Trailing edge of the switch must align flush with the card's right edge.
      expect(switchRect.right, closeTo(cardRect.right, 0.5));
      expect(find.byType(TextField), findsOneWidget);
    },
  );
}
