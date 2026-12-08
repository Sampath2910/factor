import 'package:efactor_sdui/sdui/parameter_card.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> buildSendDataSchema({String initialValue = '0000'}) {
    return <String, dynamic>{
      'version': '4.0.0',
      'theme': <String, dynamic>{
        'colors': <String, dynamic>{
          'cardBackground': '#111827',
          'cardBorder': '#1F2937',
          'textPrimary': '#F9FAFB',
          'text': '#F9FAFB',
          'surface': '#0B1220',
          'border': '#4B5563',
          'accent': '#3B82F6',
          'chipBackground': '#1E3A8A',
          'chipText': '#93C5FD',
        },
        'radius': <String, dynamic>{'card': 12, 'button': 8},
        'borders': <String, dynamic>{'size': 1},
        'spacing': <String, dynamic>{'cardPadding': 12, 'cardGap': 8},
        'typography': <String, dynamic>{
          'bodySize': 14,
          'bodyWeight': 500,
          'fontFamily': 'Poppins',
        },
      },
      'pages': <dynamic>[
        <String, dynamic>{
          'id': 'page2',
          'pageNo': '2',
          'name': 'Status',
          'controls': <dynamic>[
            <String, dynamic>{
              'id': '2:send_data:command-0-enter-text',
              'parameter': 'SendData',
              'label': 'SendData',
              'binding': 'device.parameters.2_send_data_command_0_enter_text',
              'componentType': 'textField',
              'valueType': 'string',
              'access': 'Read/Write',
              'value': '--',
              'initialValue': initialValue,
              'deviceFrame': <String, dynamic>{
                'name': 'SendData',
                'commands': <dynamic>[
                  <String, dynamic>{
                    'default_name': 'Data',
                    'Field_description': 'Data',
                    'asperui_value': initialValue,
                    'ui_type': 'Text',
                  },
                ],
                'response': const <dynamic>[],
              },
              'events': <dynamic>[
                <String, dynamic>{
                  'event': 'onClick',
                  'action': <String, dynamic>{
                    'type': 'send',
                    'binding':
                        'device.parameters.2_send_data_command_0_enter_text',
                  },
                },
              ],
              'component': <String, dynamic>{
                'type': 'textField',
                'props': <String, dynamic>{
                  'binding':
                      'device.parameters.2_send_data_command_0_enter_text',
                  'value': initialValue,
                  'initialValue': initialValue,
                  'textColor': '#F9FAFB',
                  'borderColor': '#4B5563',
                  'focusedBorderColor': '#3B82F6',
                  'borderRadius': 8,
                  'horizontalPadding': 12,
                  'verticalPadding': 8,
                  'sendButton': <String, dynamic>{
                    'icon': 'send',
                    'size': 40,
                    'borderRadius': 8,
                    'iconSize': 20,
                    'backgroundColor': '#3B82F6',
                    'iconColor': '#FFFFFF',
                    'action': <String, dynamic>{
                      'type': 'send',
                      'binding':
                          'device.parameters.2_send_data_command_0_enter_text',
                    },
                  },
                },
                'widgetTree': <String, dynamic>{
                  'type': 'textField',
                  'properties': <String, dynamic>{
                    'binding':
                        'device.parameters.2_send_data_command_0_enter_text',
                    'props': <String, dynamic>{
                      'binding':
                          'device.parameters.2_send_data_command_0_enter_text',
                      'value': initialValue,
                      'initialValue': initialValue,
                      'textColor': '#F9FAFB',
                      'borderColor': '#4B5563',
                      'focusedBorderColor': '#3B82F6',
                      'borderRadius': 8,
                      'horizontalPadding': 12,
                      'verticalPadding': 8,
                      'sendButton': <String, dynamic>{
                        'icon': 'send',
                        'size': 40,
                        'borderRadius': 8,
                        'iconSize': 20,
                        'backgroundColor': '#3B82F6',
                        'iconColor': '#FFFFFF',
                        'action': <String, dynamic>{
                          'type': 'send',
                          'binding':
                              'device.parameters.2_send_data_command_0_enter_text',
                        },
                      },
                    },
                  },
                },
              },
            },
          ],
        },
      ],
      'state': <String, dynamic>{
        'device': <String, dynamic>{
          'parameters': <String, dynamic>{
            '2_send_data_command_0_enter_text': initialValue,
          },
        },
      },
    };
  }

  group('SendData TextField zero clearing & draft preservation', () {
    testWidgets(
      'deleting 0000 keeps field empty and typing new value shows only entered text',
      (tester) async {
        final state = AppState(buildSendDataSchema());
        final control = state.controlById('2:send_data:command-0-enter-text')!;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ParameterCard(
                  control: control,
                  state: state,
                  embedded: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(TextField), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller?.text,
          '0000',
        );

        // Simulate backspacing down to empty string.
        for (final partial in const ['000', '00', '0', '']) {
          await tester.enterText(find.byType(TextField), partial);
          await tester.pump();
          expect(
            tester.widget<TextField>(find.byType(TextField)).controller?.text,
            partial,
            reason: 'Clearing SendData must not snap back to 0000',
          );
        }

        // Still empty after another frame / rebuild.
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller?.text,
          '',
        );
        expect(
          state.resolveBinding(
            'device.parameters.2_send_data_command_0_enter_text',
          ),
          '',
        );

        // Background schema reload / cloud poll with old "0000" must not
        // overwrite cleared draft.
        state.replaceSchema(<String, dynamic>{
          ...buildSendDataSchema(initialValue: '0000'),
          'schemaRev': 2,
        });
        state.ingestCloudPayload(<String, dynamic>{
          'parameters': <String, dynamic>{
            '2_send_data_command_0_enter_text': '0000',
          },
        });
        await tester.pump();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller?.text,
          '',
        );

        // Typing a new value shows only what the user entered.
        await tester.enterText(find.byType(TextField), 'AB12');
        await tester.pump();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller?.text,
          'AB12',
        );

        // Background schema reload / cloud poll must not clobber unsent typed text either.
        state.replaceSchema(<String, dynamic>{
          ...buildSendDataSchema(initialValue: '0000'),
          'schemaRev': 3,
        });
        state.ingestCloudPayload(<String, dynamic>{
          'parameters': <String, dynamic>{
            '2_send_data_command_0_enter_text': '0000',
          },
        });
        await tester.pump();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller?.text,
          'AB12',
        );

        state.dispose();
      },
    );
  });
}
