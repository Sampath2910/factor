import 'package:efactor_sdui/core/app_theme.dart';
import 'package:efactor_sdui/core/theme_controller.dart';
import 'package:efactor_sdui/iot_sdui/iot_sdui_renderer.dart';
import 'package:efactor_sdui/iot_sdui/iot_sdui_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _sampleIotDarkSchema() {
  const simpleSvg =
      '<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><circle cx="12" cy="12" r="8"/></svg>';
  return <String, dynamic>{
    'schemaType': 'efactor.iot.sdui.dashboard',
    'schemaVersion': '2.4.3',
    'theme': <String, dynamic>{
      'background': '#ececec',
      'surface': '#ffffff',
      'surfaceOnline': '#1c1c1e',
      'surfaceOffline': '#ffffff',
      'textPrimary': '#111827',
      'textOnDark': '#ffffff',
      'cardRadius': 24,
      'gridGap': 12,
    },
    'themes': <String, dynamic>{
      'presets': <String, dynamic>{
        'light': <String, dynamic>{
          'color': <String, dynamic>{
            'background': '#ececec',
            'surface': '#ffffff',
            'surfaceOnline': '#1c1c1e',
            'surfaceOffline': '#ffffff',
            'textPrimary': '#111827',
            'textOnDark': '#ffffff',
          },
        },
        'dark': <String, dynamic>{
          'color': <String, dynamic>{
            'background': '#0b0f1a',
            'surface': '#151b2e',
            'surfaceOnline': '#1c1c1e',
            'surfaceOffline': '#1e293b',
            'textPrimary': '#ffffff',
            'textOnDark': '#ffffff',
          },
        },
      },
    },
    'layout': <String, dynamic>{
      'grid': <String, dynamic>{'columns': 2, 'gap': 12},
      'card': <String, dynamic>{
        'minHeight': 120,
        'borderRadius': 24,
        'padding': <String, dynamic>{
          'top': 12,
          'right': 12,
          'bottom': 12,
          'left': 12,
        },
      },
    },
    'typography': <String, dynamic>{
      'productTitle': <String, dynamic>{
        'fontSize': 13.5,
        'fontWeight': 800,
        'colorOnline': '#ffffff',
        'colorOffline': '#111827',
        'colorOfflineDark': '#f8fafc',
      },
      'summaryTitle': <String, dynamic>{
        'fontSize': 13,
        'fontWeight': 800,
        'color': '#111827',
        'colorDark': '#f8fafc',
      },
    },
    'icons': <String, dynamic>{},
    'page': <String, dynamic>{
      'components': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'summaryCard',
          'id': 'iot-summary-card',
          'style': <String, dynamic>{
            'background': '#ffffff',
            'borderRadius': 24,
          },
          'styleDark': <String, dynamic>{
            'background': '#1e293b',
            'borderRadius': 24,
            'border': '1px solid rgba(255,255,255,.08)',
          },
          'layout': <String, dynamic>{'type': 'row'},
          'zones': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'left',
              'fields': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'title',
                  'type': 'text',
                  'value': 'Connected Devices',
                  'typography': 'summaryTitle',
                },
              ],
            },
          ],
        },
        <String, dynamic>{
          'type': 'deviceGrid',
          'id': 'iot-device-grid',
          'columns': 2,
          'gap': 12,
          'card': <String, dynamic>{
            'borderRadius': 24,
            'states': <String, dynamic>{
              'online': <String, dynamic>{
                'background': '#1c1c1e',
                'color': '#ffffff',
              },
              'offline': <String, dynamic>{
                'background': '#ffffff',
                'color': '#111827',
                'border': '1.5px solid #e5e7eb',
              },
            },
            'statesDark': <String, dynamic>{
              'online': <String, dynamic>{
                'background': '#1c1c1e',
                'color': '#ffffff',
              },
              'offline': <String, dynamic>{
                'background': '#1e293b',
                'color': '#f8fafc',
                'border': '1.5px solid rgba(255,255,255,.10)',
              },
            },
            'zones': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'topRow',
                'layout': <String, dynamic>{'type': 'row'},
                'fields': <String>['wifiSignal'],
              },
              <String, dynamic>{
                'id': 'titleBlock',
                'fields': <String>['product_name'],
              },
            ],
            'fields': <String, dynamic>{
              'wifiSignal': <String, dynamic>{
                'type': 'svg',
                'svgMarkup': simpleSvg,
                'containerSize': 18,
                'iconSize': 16,
                'colorOnline': '#ffffff',
                'colorOffline': '#111827',
              },
              'product_name': <String, dynamic>{
                'type': 'text',
                'value': '{{device.product_name}}',
                'typography': 'productTitle',
              },
            },
          },
        },
      ],
    },
    'devices': <Map<String, dynamic>>[
      <String, dynamic>{
        'node_id': 'NODE_ON',
        'model_id': 'M1',
        'product_name': 'Online Switch',
        'online': true,
      },
      <String, dynamic>{
        'node_id': 'NODE_OFF',
        'model_id': 'M2',
        'product_name': 'Offline Fan',
        'online': false,
      },
    ],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await ThemeController.instance.setMode(
      AppThemeMode.system,
      userInitiated: false,
    );
  });

  tearDown(() async {
    await ThemeController.instance.setMode(
      AppThemeMode.system,
      userInitiated: false,
    );
  });

  testWidgets(
      'Dark mode renders both online and offline IoT device cards + summaryCard in dark palette',
      (WidgetTester tester) async {
    await ThemeController.instance.setMode(AppThemeMode.dark);

    final state = IotSduiState(
      schema: _sampleIotDarkSchema(),
      accessToken: 'test-token',
    );
    final renderer = IotSduiRenderer(state);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: ThemeController.instance.materialThemeMode,
        home: Scaffold(
          body: SafeArea(child: Builder(builder: renderer.build)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // SummaryCard must use dark #1e293b background and #f8fafc title.
    final summaryText = tester.widget<Text>(find.text('Connected Devices'));
    expect(summaryText.style?.color, const Color(0xFFF8FAFC));

    // Offline card title must use colorOfflineDark (#f8fafc), not #111827.
    final offlineTitle = tester.widget<Text>(find.text('Offline Fan'));
    expect(offlineTitle.style?.color, const Color(0xFFF8FAFC));

    // Verify online card uses the green-to-charcoal radial gradient + subtle
    // green border in dark mode, offline card + summaryCard use #1e293b,
    // rgba(...) dark borders are parsed properly, and NO white #ffffff card
    // container is rendered.
    final containers = tester.widgetList<Container>(find.byType(Container));
    final decorations =
        containers.map((c) => c.decoration).whereType<BoxDecoration>().toList();
    final boxColors = decorations.map((d) => d.color).whereType<Color>().toList();
    final gradients =
        decorations.map((d) => d.gradient).whereType<Gradient>().toList();

    expect(gradients.length, 1);
    expect(gradients.single, isA<RadialGradient>());
    expect(
      (gradients.single as RadialGradient).colors,
      containsAllInOrder(<Color>[
        const Color(0xFF395B27),
        const Color(0xFF22351A),
        const Color(0xFF121513),
      ]),
    );

    expect(boxColors, contains(const Color(0xFF1E293B)));
    expect(boxColors, isNot(contains(const Color(0xFFFFFFFF))));

    final borderTopColors = decorations
        .map((d) => d.border)
        .whereType<Border>()
        .map((b) => b.top.color)
        .toList();
    expect(
      borderTopColors,
      contains(const Color.fromRGBO(163, 230, 53, 0.22)),
    );
    expect(
      borderTopColors,
      contains(const Color.fromRGBO(255, 255, 255, 0.10)),
    );
    expect(
      borderTopColors,
      contains(const Color.fromRGBO(255, 255, 255, 0.08)),
    );
  });

  testWidgets(
      'Dark mode parses explicit CSS linear-gradient with rgba stops on online cards',
      (WidgetTester tester) async {
    await ThemeController.instance.setMode(AppThemeMode.dark);

    final schema = _sampleIotDarkSchema();
    final comps = schema['page']['components'] as List<Map<String, dynamic>>;
    final grid = comps.firstWhere((c) => c['type'] == 'deviceGrid');
    final statesDark = grid['card']['statesDark'] as Map<String, dynamic>;
    statesDark['online'] = <String, dynamic>{
      'background':
          'linear-gradient(155deg, rgba(45, 71, 34, 1) 0%, #121513 100%)',
      'color': '#ffffff',
      'border': '1px solid rgba(132,204,22,.35)',
    };

    final state = IotSduiState(schema: schema, accessToken: 'test-token');
    final renderer = IotSduiRenderer(state);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: ThemeController.instance.materialThemeMode,
        home: Scaffold(
          body: SafeArea(child: Builder(builder: renderer.build)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final containers = tester.widgetList<Container>(find.byType(Container));
    final decorations =
        containers.map((c) => c.decoration).whereType<BoxDecoration>().toList();
    final gradients =
        decorations.map((d) => d.gradient).whereType<LinearGradient>().toList();

    expect(gradients.length, 1);
    expect(gradients.single.colors, const <Color>[
      Color.fromRGBO(45, 71, 34, 1),
      Color(0xFF121513),
    ]);
    expect(gradients.single.stops, const <double>[0.0, 1.0]);
  });

  test('User dark mode override is not overwritten by applyServerMode', () async {
    await ThemeController.instance.setMode(AppThemeMode.dark);
    expect(ThemeController.instance.userOverride, isTrue);
    expect(ThemeController.instance.mode, AppThemeMode.dark);

    await ThemeController.instance.applyServerMode('system');
    expect(ThemeController.instance.mode, AppThemeMode.dark);

    await ThemeController.instance.applyServerMode('light');
    expect(ThemeController.instance.mode, AppThemeMode.dark);
  });

  testWidgets(
      'Light mode preserves white offline card and light summaryCard unchanged',
      (WidgetTester tester) async {
    await ThemeController.instance.setMode(AppThemeMode.light);

    final state = IotSduiState(
      schema: _sampleIotDarkSchema(),
      accessToken: 'test-token',
    );
    final renderer = IotSduiRenderer(state);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: ThemeController.instance.materialThemeMode,
        home: Scaffold(
          body: SafeArea(child: Builder(builder: renderer.build)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final summaryText = tester.widget<Text>(find.text('Connected Devices'));
    expect(summaryText.style?.color, const Color(0xFF111827));

    final offlineTitle = tester.widget<Text>(find.text('Offline Fan'));
    expect(offlineTitle.style?.color, const Color(0xFF111827));

    final containers = tester.widgetList<Container>(find.byType(Container));
    final decorations =
        containers.map((c) => c.decoration).whereType<BoxDecoration>().toList();
    final boxColors = decorations.map((d) => d.color).whereType<Color>().toList();
    final gradients =
        decorations.map((d) => d.gradient).whereType<Gradient>().toList();

    expect(boxColors, contains(const Color(0xFFFFFFFF)));
    expect(boxColors, contains(const Color(0xFF1C1C1E)));
    expect(gradients, isEmpty);
  });
}
