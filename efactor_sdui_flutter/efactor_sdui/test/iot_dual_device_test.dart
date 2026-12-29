import 'package:efactor_sdui/iot_sdui/iot_sdui_renderer.dart';
import 'package:efactor_sdui/services/efactor_cloud_service.dart';
import 'package:efactor_sdui/iot_sdui/iot_sdui_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Backend dual contract: one Dual card -> picker of dual_components ->
// each component opens its own Device SDUI (own node_id / model number).

Map<String, dynamic> _dualDevice({
  bool withNavigate = true,
  String navigateType = 'dualDevices',
  bool isDual = true,
  List<Map<String, dynamic>>? components,
}) =>
    <String, dynamic>{
      'node_id': 'NODE_PRIMARY',
      'modelNumber': 'EF-DUAL-PARENT',
      'product_name': 'Work-Hive Dual',
      'status': 'Online',
      'online': true,
      'is_dual': isDual,
      'model_type': isDual ? 'dual' : 'normal',
      'dual_pair_source': 'hardware',
      'dual_peer_node_id': 'NODE_PEER',
      if (withNavigate)
        'actions': <String, dynamic>{
          'onCardClick': <String, dynamic>{
            'navigate': <String, dynamic>{
              'type': navigateType,
              'node_id': 'NODE_PRIMARY',
              'dual_peer_node_id': 'NODE_PEER',
              'source': 'hardware',
            },
          },
        },
      'dual_components': components ??
          <Map<String, dynamic>>[
            // Deliberately out of slot order.
            <String, dynamic>{
              'id': 2,
              'slot_no': 2,
              'node_id': 'NODE_PEER',
              'model_name': 'Peer Model',
              'model_number': 'EF-PEER-002',
              'ui_path': 'view_page_ui/2',
              'online': false,
              'power': false,
            },
            <String, dynamic>{
              'id': 1,
              'slot_no': 1,
              'node_id': 'NODE_PRIMARY',
              'model_name': 'Primary Model',
              'model_number': 'EF-PRIM-001',
              'ui_path': 'view_page_ui/1',
              'online': true,
              'power': true,
            },
          ],
    };

Map<String, dynamic> _schema(
  List<Map<String, dynamic>> devices, {
  Map<String, dynamic>? screen,
}) =>
    <String, dynamic>{
      if (screen != null)
        'schemaContract': <String, dynamic>{
          'interactions': <String, dynamic>{
            'dualDevices': <String, dynamic>{'screen': screen},
          },
        },
      'schemaType': 'efactor.iot.sdui.dashboard',
      'schemaVersion': '2.4.3',
      'theme': <String, dynamic>{
        'background': '#ececec',
        'surface': '#ffffff',
        'textPrimary': '#111827',
        'gridGap': 12,
      },
      'layout': <String, dynamic>{
        'grid': <String, dynamic>{'columns': 2, 'gap': 12},
        'card': <String, dynamic>{'minHeight': 80, 'borderRadius': 24},
      },
      'icons': <String, dynamic>{},
      'dataSources': <String, dynamic>{
        'cardClick': <String, dynamic>{
          'id': 'cardClick',
          'method': 'POST',
          'url': 'https://example.test/iot',
          'query': <String, dynamic>{'action': 'device_card_click'},
          'body': <String, dynamic>{'node_id': '{{device.node_id}}'},
        },
      },
      'page': <String, dynamic>{
        'components': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'deviceGrid',
            'id': 'iot-device-grid',
            'columns': 2,
            'gap': 12,
            'card': <String, dynamic>{
              'clickable': true,
              'onTap': <String, dynamic>{
                'action': 'callApi',
                'source': 'cardClick',
              },
              'borderRadius': 24,
              'states': <String, dynamic>{
                'online': <String, dynamic>{'background': '#1c1c1e'},
                'offline': <String, dynamic>{'background': '#ffffff'},
              },
              'zones': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'titleBlock',
                  'fields': <String>[
                    'product_name',
                    'dualBadge',
                    'statusPill',
                  ],
                },
              ],
              'fields': <String, dynamic>{
                'product_name': <String, dynamic>{
                  'type': 'text',
                  'value': '{{device.product_name}}',
                },
                'dualBadge': <String, dynamic>{
                  'type': 'badge',
                  'value': 'Dual',
                  'showWhen':
                      '{{device.is_dual == true || device.model_type == "dual"}}',
                  'borderRadius': 999,
                  'padding': <String, dynamic>{'horizontal': 8, 'vertical': 2},
                  'online': <String, dynamic>{
                    'background': '#ede9fe',
                    'color': '#5b21b6',
                  },
                  'offline': <String, dynamic>{
                    'background': '#f1f5f9',
                    'color': '#475569',
                  },
                },
                'statusPill': <String, dynamic>{
                  'type': 'text',
                  'value': '{{device.status}}',
                },
              },
            },
          },
        ],
      },
      'devices': devices,
    };

class _Harness {
  _Harness(
    List<Map<String, dynamic>> devices, {
    Map<String, dynamic>? screen,
    void Function(Map<String, dynamic> schema)? mutate,
  }) {
    final schema = _schema(devices, screen: screen);
    mutate?.call(schema);
    state = IotSduiState(
      schema: schema,
      accessToken: 'test-token',
      client: MockClient((request) async {
        cardClicks.add(request.body);
        return http.Response('{"success":true}', 200);
      }),
    );
    state.deviceOpenHandler = ({
      required String modelId,
      required String nodeId,
      required Map<String, dynamic> device,
    }) async {
      opened.add('$modelId|$nodeId');
      return true;
    };
  }

  late final IotSduiState state;
  final List<String> opened = <String>[];
  final List<String> cardClicks = <String>[];

  Future<void> pump(WidgetTester tester) async {
    final renderer = IotSduiRenderer(state);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SafeArea(child: Builder(builder: renderer.build)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
  tearDown(() =>
      EfactorCloudService.instance.liveNodes.value = const <String, dynamic>{});

  group('state', () {
    test('navigate.type dualDevices / is_dual / model_type mark a dual card',
        () {
      final s = _Harness(const <Map<String, dynamic>>[]).state;
      expect(s.isDualDevice(_dualDevice()), isTrue);
      expect(s.isDualDevice(_dualDevice(withNavigate: false)), isTrue);
      final byType = _dualDevice(withNavigate: false)..remove('is_dual');
      expect(s.isDualDevice(byType), isTrue);
    });

    test('not dual: other navigate type, no flags, or no components', () {
      final s = _Harness(const <Map<String, dynamic>>[]).state;
      expect(s.isDualDevice(_dualDevice(navigateType: 'device')), isFalse);
      expect(
          s.isDualDevice(_dualDevice(withNavigate: false, isDual: false)),
          isFalse);
      expect(
          s.isDualDevice(
              _dualDevice(components: const <Map<String, dynamic>>[])),
          isFalse);
      expect(
          s.isDualDevice(<String, dynamic>{
            'node_id': 'N1',
            'modelNumber': 'M1',
            'product_name': 'Plain',
          }),
          isFalse);
    });

    test('components are ordered by slot and mapped for the card/open path',
        () {
      final s = _Harness(const <Map<String, dynamic>>[]).state;
      final parent = _dualDevice();
      final comps = s.dualComponentsOf(parent);
      expect(comps.map((c) => c['node_id']), <String>['NODE_PRIMARY', 'NODE_PEER']);

      final peer = s.dualComponentDevice(parent, comps[1]);
      expect(peer['node_id'], 'NODE_PEER');
      expect(peer['modelNumber'], 'EF-PEER-002');
      expect(peer['product_name'], 'Peer Model');
      expect(peer['online'], isFalse);
      expect(peer.containsKey('dual_components'), isFalse);
      expect(s.isDualDevice(peer), isFalse);
    });
  });

  group('render', () {
    testWidgets('Dual card opens the picker, each model opens its own node',
        (tester) async {
      final h = _Harness(<Map<String, dynamic>>[_dualDevice()]);
      await h.pump(tester);

      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();

      // Picker: title + both models, no device opened yet.
      expect(find.text('Primary Model'), findsOneWidget);
      expect(find.text('Peer Model'), findsOneWidget);
      expect(h.opened, isEmpty);
      // Legacy card-click event still sent for the dual card.
      expect(h.cardClicks.single, contains('NODE_PRIMARY'));

      await tester.tap(find.text('Peer Model'));
      await tester.pumpAndSettle();
      expect(h.opened, <String>['EF-PEER-002|NODE_PEER']);

      await tester.tap(find.text('Primary Model'));
      await tester.pumpAndSettle();
      expect(h.opened.last, 'EF-PRIM-001|NODE_PRIMARY');
    });

    testWidgets('Normal device still opens directly (no picker)',
        (tester) async {
      final h = _Harness(<Map<String, dynamic>>[
        <String, dynamic>{
          'node_id': 'NODE_PLAIN',
          'modelNumber': 'EF-PLAIN-1',
          'product_name': 'Plain Switch',
          'status': 'Online',
          'online': true,
        },
      ]);
      await h.pump(tester);

      await tester.tap(find.text('Plain Switch'));
      await tester.pumpAndSettle();
      expect(h.opened, <String>['EF-PLAIN-1|NODE_PLAIN']);
    });

    testWidgets('Dual flags without components fall back to a normal open',
        (tester) async {
      final h = _Harness(<Map<String, dynamic>>[
        _dualDevice(components: const <Map<String, dynamic>>[]),
      ]);
      await h.pump(tester);

      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();
      expect(h.opened, <String>['EF-DUAL-PARENT|NODE_PRIMARY']);
    });
  });
  group('conditions (|| and &&)', () {
    test('|| / && evaluate each side; quoted || is not split', () {
      final s = _Harness(const <Map<String, dynamic>>[]).state;
      final dual = <String, dynamic>{'is_dual': true, 'model_type': 'dual'};
      final byType = <String, dynamic>{'model_type': 'dual'};
      final plain = <String, dynamic>{'is_dual': false, 'model_type': 'normal'};
      const badge =
          '{{device.is_dual == true || device.model_type == "dual"}}';
      expect(s.resolveCondition(badge, device: dual, fallback: false), isTrue);
      expect(
          s.resolveCondition(badge, device: byType, fallback: false), isTrue);
      expect(
          s.resolveCondition(badge, device: plain, fallback: false), isFalse);

      const both = '{{device.is_dual == true && device.model_type == "dual"}}';
      expect(s.resolveCondition(both, device: dual, fallback: false), isTrue);
      expect(
          s.resolveCondition(both, device: byType, fallback: false), isFalse);

      final quoted = <String, dynamic>{'label': 'a || b'};
      expect(
          s.resolveCondition('{{device.label == "a || b"}}',
              device: quoted, fallback: false),
          isTrue);
    });

    test('existing model_no showWhen still shows when a model is present', () {
      final s = _Harness(const <Map<String, dynamic>>[]).state;
      const cond = '{{device.model_no != "" || device.model_number != ""}}';
      expect(
          s.resolveCondition(cond,
              device: <String, dynamic>{'model_no': 'X1'}, fallback: false),
          isTrue);
      expect(
          s.resolveCondition(cond,
              device: <String, dynamic>{'model_no': '', 'model_number': 'Y'},
              fallback: false),
          isTrue);
      expect(
          s.resolveCondition(cond,
              device: <String, dynamic>{'model_no': '', 'model_number': ''},
              fallback: false),
          isFalse);
    });

    test('single | modifier templates are unchanged', () {
      final s = _Harness(const <Map<String, dynamic>>[]).state;
      expect(
          s.resolveTemplate('{{toggle_next|off:on}}',
              event: <String, dynamic>{'toggle_next': true}),
          'on');
    });

    test('list index paths read dual_components entries', () {
      final s = _Harness(const <Map<String, dynamic>>[]).state;
      final device = <String, dynamic>{
        'is_dual': true,
        'product_name': 'Model A + Model B',
        'dual_components': <Map<String, dynamic>>[
          <String, dynamic>{
            'model_name': 'Model A',
            'model_number': 'A-1',
            'node_id': 'N1',
          },
          <String, dynamic>{
            'model_name': '',
            'description': 'Desc B',
            'model_number': 'B-2',
            'node_id': 'N2',
          },
        ],
      };
      expect(
          s.resolveTemplate('{{device.dual_components.0.model_name}}',
              device: device),
          'Model A');
      expect(
          s.resolveTemplate('{{device.dual_components.1.model_number}}',
              device: device),
          'B-2');
      // model_name or description, using the existing | fallback.
      expect(
          s.resolveTemplate(
              '{{device.dual_components.1.model_name|device.dual_components.1.description}}',
              device: device),
          'Desc B');
      // Out of range / non-numeric / non-dual device: empty, as before.
      expect(
          s.readBinding('device.dual_components.5.model_name', device: device),
          isNull);
      expect(
          s.readBinding('device.dual_components.x.model_name', device: device),
          isNull);
      expect(
          s.readBinding('device.dual_components.0.model_name',
              device: <String, dynamic>{'product_name': 'Fan'}),
          isNull);
      // showWhen on a list entry.
      expect(
          s.resolveCondition(
              '{{device.dual_components.1.model_number == "B-2"}}',
              device: device,
              fallback: false),
          isTrue);
      // Normal map paths unchanged.
      expect(s.resolveTemplate('{{device.product_name}}', device: device),
          'Model A + Model B');
    });
  });

  group('dual screen contract', () {
    final screen = <String, dynamic>{
      'eyebrow': 'Dual model',
      'title': '{{device.product_name}}',
      'subtitle': 'Choose a model to open its controls',
      'topBar': <String, dynamic>{
        'type': 'standard',
        'showBack': true,
        'title': '{{device.product_name}}',
        'eyebrow': 'Dual model',
      },
      'layout': <String, dynamic>{
        'type': 'grid',
        'columns': 2,
        'gap': 12,
        'padding': <String, dynamic>{
          'top': 12,
          'right': 12,
          'bottom': 16,
          'left': 12,
        },
        'sort': 'slot_no',
      },
      'card': 'components.deviceGrid.card',
      'hideFields': <String>['dualBadge'],
    };

    testWidgets('badge on the Dual card only, not on a normal card',
        (tester) async {
      final h = _Harness(<Map<String, dynamic>>[
        _dualDevice(),
        <String, dynamic>{
          'node_id': 'NODE_PLAIN',
          'modelNumber': 'EF-PLAIN-1',
          'product_name': 'Plain Switch',
          'status': 'Online',
          'online': true,
        },
      ], screen: screen);
      await h.pump(tester);
      expect(find.text('Dual'), findsOneWidget);
      // The badge style comes from the field (online state).
      final pill = tester.widget<Container>(find
          .ancestor(of: find.text('Dual'), matching: find.byType(Container))
          .first);
      expect((pill.decoration as BoxDecoration?)?.color,
          const Color(0xFFEDE9FE));
    });

    testWidgets('screen eyebrow/title/subtitle from schema, badge hidden',
        (tester) async {
      final h =
          _Harness(<Map<String, dynamic>>[_dualDevice()], screen: screen);
      await h.pump(tester);
      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();

      expect(find.text('Dual model'), findsOneWidget);
      expect(find.text('Choose a model to open its controls'), findsOneWidget);
      expect(find.text('Primary Model'), findsOneWidget);
      expect(find.text('Peer Model'), findsOneWidget);
      // hideFields: the selection cards never show the Dual badge.
      expect(find.text('Dual'), findsNothing);

      // Grid: 2 columns -> both cards on one row.
      final a = tester.getTopLeft(find.text('Primary Model'));
      final b = tester.getTopLeft(find.text('Peer Model'));
      expect(a.dy, b.dy);
      expect(b.dx, greaterThan(a.dx));
    });

    testWidgets('hideFields hides a field that would otherwise show',
        (tester) async {
      final hideStatus = <String, dynamic>{
        ...screen,
        'hideFields': <String>['statusPill'],
      };
      final withStatus = _dualDevice(components: <Map<String, dynamic>>[
        <String, dynamic>{
          'slot_no': 1,
          'node_id': 'NODE_A',
          'model_name': 'Model A',
          'model_number': 'EF-A',
          'online': false,
          'status': 'Offline',
        },
      ]);
      final h = _Harness(<Map<String, dynamic>>[withStatus],
          screen: hideStatus);
      await h.pump(tester);
      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();
      expect(find.text('Model A'), findsOneWidget);
      expect(find.text('Offline'), findsNothing);

      // Same data without hideFields: the status line is shown.
      await tester.pageBack();
      await tester.pumpAndSettle();
      final h2 = _Harness(<Map<String, dynamic>>[withStatus], screen: screen);
      await h2.pump(tester);
      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();
      expect(find.text('Offline'), findsOneWidget);
    });

    testWidgets('peer status follows live node updates', (tester) async {
      final h =
          _Harness(<Map<String, dynamic>>[_dualDevice()], screen: screen);
      await h.pump(tester);
      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();

      // Peer starts offline; no "Offline" wording exists yet in the data, so
      // the status line is empty until the live update arrives.
      EfactorCloudService.instance.liveNodes.value = <String, dynamic>{
        'NODE_PEER': <String, dynamic>{
          'status': <String, dynamic>{
            'connectivity': <String, dynamic>{'connected': true},
          },
        },
      };
      await tester.pumpAndSettle();
      expect(h.state.liveStatusForNode('NODE_PEER'),
          <String, bool>{'online': true});
      // "Online" is the server wording of the online parent device.
      expect(find.text('Online'), findsNWidgets(2));
    });
  });
  group('live schema 2.4.3 shapes (17 Dec)', () {
    // Shapes copied from the phone's IoT schema: card.onTap is deviceCardTap
    // with a callApi fallback; dualBadge styles sit under style.online/offline.
    void realCard(Map<String, dynamic> schema) {
      final card = ((schema['page'] as Map)['components'] as List).first['card']
          as Map<String, dynamic>;
      card['onTap'] = <String, dynamic>{
        'action': 'deviceCardTap',
        'preferNavigate': 'device.actions.onCardClick.navigate',
        'fallback': <String, dynamic>{
          'action': 'callApi',
          'source': 'cardClick',
        },
      };
      (card['fields'] as Map<String, dynamic>)['dualBadge'] =
          <String, dynamic>{
        'type': 'badge',
        'value': 'Dual',
        'showWhen':
            '{{device.is_dual == true || device.model_type == "dual"}}',
        'typography': <String, dynamic>{
          'fontSize': 9,
          'fontWeight': 800,
          'textTransform': 'uppercase',
        },
        'style': <String, dynamic>{
          'display': 'inline-flex',
          'marginLeft': 6,
          'padding': <String, dynamic>{
            'top': 1,
            'right': 6,
            'bottom': 1,
            'left': 6,
          },
          'borderRadius': 999,
          'online': <String, dynamic>{
            'background': '#123456',
            'color': '#ffffff',
          },
          'offline': <String, dynamic>{
            'background': '#dbeafe',
            'color': '#1d4ed8',
          },
        },
      };
    }

    final realScreen = <String, dynamic>{
      'eyebrow': 'Dual model',
      'title': '{{device.product_name}}',
      'subtitle': 'Choose a model to open its controls',
      'emptyText': 'No models linked',
      'topBar': <String, dynamic>{
        'style': 'standard',
        'showBack': true,
        'title': '{{device.product_name}}',
        'eyebrow': 'Dual model',
      },
      'layout': <String, dynamic>{
        'type': 'grid',
        'columns': 2,
        'gap': 12,
        'padding': <String, dynamic>{
          'top': 12,
          'right': 12,
          'bottom': 16,
          'left': 12,
        },
        'sort': 'slot_no',
      },
      'card': <String, dynamic>{
        'reuse': 'components.deviceGrid.card',
        'map': <String, dynamic>{
          'product_name': 'description|model_name',
          'model_no': 'model_number|model_name',
          'status': 'status',
        },
        'hideFields': <String>['dualBadge'],
      },
    };

    testWidgets('deviceCardTap: normal card still opens its device',
        (tester) async {
      final h = _Harness(<Map<String, dynamic>>[
        <String, dynamic>{
          'node_id': 'NODE_PLAIN',
          'modelNumber': 'EF-PLAIN-1',
          'product_name': 'Plain Switch',
          'status': 'Online',
          'online': true,
        },
      ], screen: realScreen, mutate: realCard);
      await h.pump(tester);

      await tester.tap(find.text('Plain Switch'));
      await tester.pumpAndSettle();
      expect(h.opened, <String>['EF-PLAIN-1|NODE_PLAIN']);
      // The fallback card-click event is still sent.
      expect(h.cardClicks.single, contains('NODE_PLAIN'));
    });

    testWidgets('deviceCardTap: Dual card -> picker -> model opens',
        (tester) async {
      final h = _Harness(<Map<String, dynamic>>[_dualDevice()],
          screen: realScreen, mutate: realCard);
      await h.pump(tester);

      // Badge: uppercase text, inline next to the name, style from style.online.
      expect(find.text('DUAL'), findsOneWidget);
      final nameY = tester.getCenter(find.text('Work-Hive Dual')).dy;
      final badgeY = tester.getCenter(find.text('DUAL')).dy;
      expect((nameY - badgeY).abs(), lessThan(4));
      final pill = tester.widget<Container>(find
          .ancestor(of: find.text('DUAL'), matching: find.byType(Container))
          .first);
      expect((pill.decoration as BoxDecoration?)?.color,
          const Color(0xFF123456));

      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();
      expect(find.text('Dual model'), findsOneWidget);
      expect(find.text('Choose a model to open its controls'), findsOneWidget);
      expect(find.text('DUAL'), findsNothing);
      expect(h.opened, isEmpty);

      await tester.tap(find.text('Peer Model'));
      await tester.pumpAndSettle();
      expect(h.opened, <String>['EF-PEER-002|NODE_PEER']);
    });

    test('card.map fills fields from the component', () {
      final h = _Harness(const <Map<String, dynamic>>[], screen: realScreen);
      final parent = _dualDevice();
      final comp = <String, dynamic>{
        'node_id': 'N2',
        'model_name': 'fan',
        'model_number': 'EFACT V1.0',
        'description': 'Bedroom fan',
        'status': 'Offline',
        'online': false,
      };
      final d = h.state.dualComponentDevice(parent, comp);
      expect(d['product_name'], 'Bedroom fan');
      expect(d['model_no'], 'EFACT V1.0');
      expect(d['status'], 'Offline');
      final noDesc = Map<String, dynamic>.from(comp)..remove('description');
      expect(h.state.dualComponentDevice(parent, noDesc)['product_name'],
          'fan');
    });
  });

  group('2.4.8 dual page header = My Devices header', () {
    // My Devices header shape from the live IoT schema (page.header).
    Map<String, dynamic> pageHeader({bool addShowWhen = true}) =>
        <String, dynamic>{
          'eyebrow': 'Smart Home',
          'title': 'My Devices',
          'subtitle': '9 products · 0 online',
          'subtitleBind': <String, dynamic>{
            'template':
                '{{page.summary.total}} products · {{page.summary.online}} online',
          },
          'style': <String, dynamic>{'gap': 8},
          'action': <String, dynamic>{
            'id': 'addDevice',
            'type': 'iconButton',
            'icon': 'addDevice',
            'ariaLabel': 'Scan QR to add device',
            if (addShowWhen) 'showWhen': '{{screen.id != "dualDevices"}}',
            'placement': <String, dynamic>{
              'align': 'right',
              'replacesAvatar': true,
            },
            // Executable in the test (no overlay registry), so the button
            // gets its Semantics label and "add hidden" checks are real.
            'onTap': <String, dynamic>{
              'action': 'toggle',
              'target': 'runtime.addDeviceTest',
            },
          },
          'search': <String, dynamic>{
            'enabled': true,
            'matchField': 'product_name',
            'button': <String, dynamic>{
              'id': 'searchDevices',
              'type': 'iconButton',
              'icon': 'search',
              'ariaLabel': 'Search devices',
              'placement': <String, dynamic>{
                'align': 'right',
                'before': 'addDevice',
              },
              'onTap': <String, dynamic>{
                'action': 'toggle',
                'target': 'page.header.search',
              },
            },
          },
        };

    final screen = <String, dynamic>{
      'eyebrow': 'Smart Home',
      'title': 'Dual Devices',
      'subtitle': '{{device.dual_page_summary}}',
      'topBar': <String, dynamic>{
        'showBack': true,
        'backAlign': 'center',
        'showAdd': false,
        'eyebrow': 'Smart Home',
        'title': 'Dual Devices',
      },
      'layout': <String, dynamic>{'columns': 2, 'gap': 12},
      'hideFields': <String>['dualBadge'],
    };

    Map<String, dynamic> dual() => _dualDevice()
      ..['dual_page_title'] = 'Model 1 · fan · 0300 + Model 2 · fan · 1C00'
      ..['dual_page_summary'] = '2 models · 0 online';

    _Harness harness({bool addShowWhen = true, Map<String, dynamic>? s}) =>
        _Harness(<Map<String, dynamic>>[dual()], screen: s ?? screen,
            mutate: (schema) {
          (schema['page'] as Map<String, dynamic>)['header'] =
              pageHeader(addShowWhen: addShowWhen);
        });

    Future<void> openDual(WidgetTester tester, _Harness h) async {
      await h.pump(tester);
      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();
    }

    testWidgets('My Devices header still shows add and search',
        (tester) async {
      final h = harness();
      await h.pump(tester);
      expect(find.text('My Devices'), findsOneWidget);
      expect(_semantic('Scan QR to add device'), findsOneWidget);
      expect(_semantic('Search devices'), findsOneWidget);
    });

    testWidgets('dual page: shared header, topBar text, back, no add',
        (tester) async {
      final h = harness();
      await openDual(tester, h);

      // Same header as My Devices with the dual screen's own text.
      expect(find.text('Dual Devices'), findsOneWidget);
      expect(find.text('Smart Home'), findsOneWidget);
      expect(find.text('2 models · 0 online'), findsOneWidget);
      // No joined model names and no My Devices count in the header.
      expect(find.text('Model 1 · fan · 0300 + Model 2 · fan · 1C00'),
          findsNothing);
      expect(find.text('9 products · 0 online'), findsNothing);
      expect(find.text('My Devices'), findsNothing);
      // Back on, search kept, add hidden.
      expect(find.byType(BackButton), findsOneWidget);
      expect(_semantic('Search devices'), findsOneWidget);
      expect(_semantic('Scan QR to add device'), findsNothing);
      expect(find.byType(AppBar), findsNothing);
      // Cards unchanged.
      expect(find.text('Primary Model'), findsOneWidget);
      expect(find.text('Peer Model'), findsOneWidget);

      // Back returns to My Devices.
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('My Devices'), findsOneWidget);
    });

    testWidgets('add hidden by topBar.showAdd false alone', (tester) async {
      final h = harness(addShowWhen: false);
      await openDual(tester, h);
      expect(_semantic('Scan QR to add device'), findsNothing);
      expect(_semantic('Search devices'), findsOneWidget);
    });

    testWidgets('add hidden by showWhen alone (showAdd not sent)',
        (tester) async {
      final topBar = Map<String, dynamic>.from(screen['topBar'] as Map)
        ..remove('showAdd');
      final h = harness(s: <String, dynamic>{...screen, 'topBar': topBar});
      await openDual(tester, h);
      expect(_semantic('Scan QR to add device'), findsNothing);
    });

    testWidgets('header search filters the model cards', (tester) async {
      final h = harness();
      await openDual(tester, h);
      h.state.toggleRuntimeTarget('page.header.search');
      h.state.setSearchQuery('peer');
      await tester.pumpAndSettle();
      expect(find.text('Peer Model'), findsOneWidget);
      expect(find.text('Primary Model'), findsNothing);
    });

    // Same rebuild wiring as DynamicIotSduiPage (AnimatedBuilder on state).
    Future<void> pumpLive(WidgetTester tester, _Harness h) async {
      final renderer = IotSduiRenderer(h.state);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SafeArea(
              child: AnimatedBuilder(
                animation: h.state,
                builder: (context, _) => renderer.build(context),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('search used to find the dual card does not hide its models',
        (tester) async {
      final h = harness();
      await pumpLive(tester, h);
      h.state.toggleRuntimeTarget('page.header.search');
      h.state.setSearchQuery('Work-Hive');
      await tester.pumpAndSettle();
      expect(find.text('Work-Hive Dual'), findsOneWidget);

      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();
      // Both models show; the picker search box starts empty.
      expect(find.text('Dual Devices'), findsOneWidget);
      expect(find.text('Primary Model'), findsOneWidget);
      expect(find.text('Peer Model'), findsOneWidget);
      expect(h.state.searchQuery, isEmpty);
      expect(h.state.isSearchVisible, isFalse);
      expect(find.byType(TextField), findsNothing);

      // Back: the My Devices search is kept.
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('My Devices'), findsOneWidget);
      expect(h.state.searchQuery, 'Work-Hive');
      expect(h.state.isSearchVisible, isTrue);
      expect(find.widgetWithText(TextField, 'Work-Hive'), findsOneWidget);
      expect(find.text('Work-Hive Dual'), findsOneWidget);
    });

    testWidgets('picker search filters only there; My Devices search returns',
        (tester) async {
      final h = harness();
      await pumpLive(tester, h);
      h.state.toggleRuntimeTarget('page.header.search');
      h.state.setSearchQuery('Work-Hive');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Work-Hive Dual'));
      await tester.pumpAndSettle();

      // Search starts closed on the picker; the search button opens it.
      expect(h.state.isSearchVisible, isFalse);
      h.state.toggleRuntimeTarget('page.header.search');
      h.state.setSearchQuery('peer');
      await tester.pumpAndSettle();
      expect(find.text('Peer Model'), findsOneWidget);
      expect(find.text('Primary Model'), findsNothing);

      // Closing search on the picker must not close it on My Devices.
      h.state.toggleRuntimeTarget('page.header.search');
      await tester.pumpAndSettle();

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(h.state.searchQuery, 'Work-Hive');
      expect(h.state.isSearchVisible, isTrue);
      expect(find.text('Work-Hive Dual'), findsOneWidget);
    });

    testWidgets('no search on My Devices: picker and back unchanged',
        (tester) async {
      final h = harness();
      await openDual(tester, h);
      expect(find.text('Primary Model'), findsOneWidget);
      expect(find.text('Peer Model'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(h.state.searchQuery, isEmpty);
      expect(h.state.isSearchVisible, isFalse);
    });

    Map<String, dynamic> summaryCard() => <String, dynamic>{
          'type': 'summaryCard',
          'id': 'dual-summary-card',
          'style': <String, dynamic>{'borderRadius': 24, 'marginBottom': 14},
          'layout': <String, dynamic>{
            'type': 'row',
            'justify': 'space-between',
            'align': 'center',
          },
          'zones': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'left',
              'fields': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'dateLabel',
                  'type': 'text',
                  'value': '{{device.summary_date}} · '
                      '{{screen.summary.total}} total',
                },
                <String, dynamic>{
                  'id': 'title',
                  'type': 'text',
                  'value': 'Models',
                },
                <String, dynamic>{
                  'id': 'onlineValue',
                  'type': 'metric',
                  'bind': 'screen.summary.online',
                  'suffix': 'online',
                },
              ],
            },
            <String, dynamic>{
              'id': 'right',
              'fields': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'connectionIcon',
                  'type': 'icon',
                  'icon': 'wifi',
                  'container': <String, dynamic>{'width': 58, 'height': 58},
                },
              ],
            },
          ],
        };

    _Harness summaryHarness() => _Harness(
          <Map<String, dynamic>>[
            dual()..['summary_date'] = '28 December 2026',
          ],
          screen: <String, dynamic>{...screen, 'summaryCard': summaryCard()},
          mutate: (schema) {
            (schema['page'] as Map<String, dynamic>)['header'] = pageHeader();
          },
        );

    testWidgets('dual page draws screen.summaryCard with its own counts',
        (tester) async {
      final h = summaryHarness();
      await openDual(tester, h);
      expect(find.text('28 December 2026 · 2 total'), findsOneWidget);
      expect(find.text('Models'), findsOneWidget);
      // Primary online, peer offline.
      expect(find.text('1 online'), findsOneWidget);
      // Cards still drawn.
      expect(find.text('Primary Model'), findsOneWidget);
      expect(find.text('Peer Model'), findsOneWidget);
    });

    testWidgets('summary online count follows live node updates',
        (tester) async {
      final h = summaryHarness();
      await openDual(tester, h);
      expect(find.text('1 online'), findsOneWidget);
      EfactorCloudService.instance.liveNodes.value = <String, dynamic>{
        'NODE_PEER': <String, dynamic>{
          'status': <String, dynamic>{
            'connectivity': <String, dynamic>{'connected': true},
          },
        },
      };
      await tester.pumpAndSettle();
      expect(find.text('2 online'), findsOneWidget);
    });

    testWidgets('no screen.summaryCard: no summary card on the dual page',
        (tester) async {
      final h = harness();
      await openDual(tester, h);
      expect(find.text('Models'), findsNothing);
      expect(find.textContaining('online'), findsOneWidget); // header only
      expect(find.text('Primary Model'), findsOneWidget);
    });

    testWidgets('no page.header: previous app bar is kept', (tester) async {
      final h = _Harness(<Map<String, dynamic>>[dual()], screen: screen);
      await openDual(tester, h);
      expect(find.byType(AppBar), findsOneWidget);
      expect(find.text('Dual Devices'), findsOneWidget);
    });

    test('screen.* resolves only inside withScreen', () {
      final s = harness().state;
      const cond = '{{screen.id != "dualDevices"}}';
      expect(s.resolveCondition(cond, fallback: false), isTrue);
      expect(
          s.withScreen(<String, dynamic>{'id': 'dualDevices'},
              () => s.resolveCondition(cond, fallback: true)),
          isFalse);
      expect(
          s.withScreen(<String, dynamic>{'id': 'iot-devices'},
              () => s.resolveCondition(cond, fallback: false)),
          isTrue);
    });
  });
}

Finder _semantic(String label) => find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.label == label);
