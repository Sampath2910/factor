import 'package:efactor_sdui/iot_sdui/iot_sdui_renderer.dart';
import 'package:efactor_sdui/iot_sdui/iot_sdui_state.dart';
import 'package:efactor_sdui/services/alexa_link_service.dart';
import 'package:efactor_sdui/services/google_link_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> _buildIotSchema({String? displayMode}) {
  const waveformSvg =
      '<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg" fill="none" stroke="#0f766e" stroke-width="2.2" stroke-linecap="round"><path d="M5 9v6"/><path d="M9 5v14"/><path d="M13 8v8"/><path d="M17 6v12"/><path d="M21 10v4"/></svg>';
  const brandSvg =
      '<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><circle cx="12" cy="12" r="10" fill="#2563eb"/></svg>';

  return <String, dynamic>{
    'schemaType': 'efactor.iot.sdui.dashboard',
    'schemaVersion': '2.4.3',
    'theme': <String, dynamic>{
      'background': '#f8fafc',
      'accent': '#2563eb',
    },
    'icons': <String, dynamic>{
      'search': <String, dynamic>{'type': 'svg', 'svgMarkup': brandSvg},
      'addDevice': <String, dynamic>{'type': 'svg', 'svgMarkup': brandSvg},
      'alexaBrand': <String, dynamic>{'type': 'svg', 'svgMarkup': brandSvg},
      'googleHomeBrand': <String, dynamic>{'type': 'svg', 'svgMarkup': brandSvg},
    },
    'page': <String, dynamic>{
      'header': <String, dynamic>{
        'eyebrow': 'Smart Home',
        'title': 'My Devices',
        'subtitle': '0 products',
        'style': <String, dynamic>{
          'gap': 10,
          'avatarSize': 42,
          'avatarRadius': 14,
          'avatarIconSize': 22,
        },
        'action': <String, dynamic>{
          'id': 'addDevice',
          'type': 'iconButton',
          'icon': 'addDevice',
        },
        'search': <String, dynamic>{
          'enabled': true,
          'button': <String, dynamic>{
            'id': 'searchDevices',
            'type': 'iconButton',
            'icon': 'search',
            'placement': <String, dynamic>{'before': 'addDevice'},
            'onTap': <String, dynamic>{
              'action': 'toggle',
              'target': 'page.header.search',
            },
          },
        },
      },
      'components': <Map<String, dynamic>>[
        <String, dynamic>{
          'type': 'integrationShortcuts',
          'id': 'iot-integration-shortcuts',
          if (displayMode != null) 'displayMode': displayMode,
          'trigger': <String, dynamic>{
            'id': 'voice-assistants',
            'placement': 'header',
            'title': 'Voice assistants',
            'ariaLabel': 'Voice assistants',
            'icon': <String, dynamic>{
              'id': 'voice-assistant',
              'type': 'svg',
              'svgMarkup': waveformSvg,
            },
            'style': <String, dynamic>{
              'size': 42,
              'borderRadius': 14,
              'color': '#0f766e',
              'colorDark': '#5eead4',
              'background': '#ffffff',
              'backgroundDark': '#151b2e',
            },
          },
          'sheet': <String, dynamic>{
            'id': 'voice-assistants-sheet',
            'title': 'Voice Assistants',
            'subtitle':
                'Connect your EFACTOR account to control your smart devices using voice commands.',
            'footer': 'Powered by EFACTOR®',
            'heroIcon': <String, dynamic>{
              'id': 'voice-assistant-hero',
              'type': 'svg',
              'svgMarkup': waveformSvg,
            },
            'itemDefaults': <String, dynamic>{
              'statusLabel': 'Not linked',
              'actionLabel': 'Link account',
              'actionStyle': <String, dynamic>{
                'variant': 'outline',
                'color': '#34d399',
                'borderColor': 'rgba(16,185,129,.55)',
                'borderRadius': 12,
              },
            },
            'style': <String, dynamic>{
              'background': '#121826',
              'backgroundDark': '#121826',
              'borderRadius': 26,
              'titleColor': '#f8fafc',
              'subtitleColor': '#94a3b8',
              'footerColor': '#64748b',
            },
          },
          'items': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'alexa',
              'label': 'Alexa',
              'icon': 'alexaBrand',
              'background': '#e8f1fd',
              'backgroundDark': '#13233b',
              'labelColor': '#111827',
              'labelColorDark': '#f8fafc',
              'chevron': true,
              'url': 'https://efactor.tech/alexa-link',
              'onTap': <String, dynamic>{
                'action': 'openUrl',
                'url': 'https://efactor.tech/alexa-link',
                'external': true,
              },
            },
            <String, dynamic>{
              'id': 'google-home',
              'label': 'Google Home',
              'icon': 'googleHomeBrand',
              'background': '#eaf7e8',
              'backgroundDark': '#13291c',
              'labelColor': '#111827',
              'labelColorDark': '#f8fafc',
              'chevron': true,
              'url': '',
              'onTap': <String, dynamic>{
                'action': 'openUrl',
                'url': '',
                'external': true,
              },
            },
          ],
        },
      ],
    },
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const urlChannel = MethodChannel('plugins.flutter.io/url_launcher');
  late List<String> launchedUrls;

  setUp(() {
    launchedUrls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(urlChannel, (MethodCall call) async {
      if (call.method == 'canLaunch') return true;
      if (call.method == 'launch') {
        final args = call.arguments as Map?;
        final url = args?['url']?.toString();
        if (url != null) launchedUrls.add(url);
        return true;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(urlChannel, null);
  });

  testWidgets(
      'voiceAssistantSheet renders header button instead of inline row and opens styled bottom sheet',
      (WidgetTester tester) async {
    final state = IotSduiState(
      schema: _buildIotSchema(displayMode: 'voiceAssistantSheet'),
      accessToken: 'test-token',
    );
    final renderer = IotSduiRenderer(state);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SafeArea(
            child: Builder(builder: renderer.build),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Legacy 2-card row must NOT be rendered inline.
    expect(find.text('Alexa'), findsNothing);
    expect(find.text('Google Home'), findsNothing);

    // Header trigger button must be present.
    final triggerFinder = find.byTooltip('Voice assistants');
    expect(triggerFinder, findsOneWidget);

    await tester.tap(triggerFinder);
    await tester.pumpAndSettle();

    // Sheet content must be visible with rows, status, button, and footer.
    expect(find.text('Voice Assistants'), findsOneWidget);
    expect(
      find.text(
        'Connect your EFACTOR account to control your smart devices using voice commands.',
      ),
      findsOneWidget,
    );
    expect(find.text('Alexa'), findsOneWidget);
    expect(find.text('Google Home'), findsOneWidget);
    expect(find.text('Not linked'), findsNWidgets(2));
    expect(find.text('Link account'), findsNWidgets(2));
    expect(find.text('Powered by EFACTOR®'), findsOneWidget);

    // Tapping "Link account" for Alexa opens the external URL and closes sheet.
    await tester.tap(find.text('Link account').first);
    await tester.pumpAndSettle();

    expect(launchedUrls, <String>['https://efactor.tech/alexa-link']);
    expect(find.text('Voice Assistants'), findsNothing);
  });

  testWidgets(
      'voiceAssistantSheet checks alexaLinkStatus on load, links via Custom Tab, and unlinks after confirmation',
      (WidgetTester tester) async {
    var serverState = 'UNLINKED';
    final requests = <String>[];
    AlexaLinkService.testHttpClient = MockClient((request) async {
      requests.add('${request.method} ${request.url.queryParameters['action']}');
      final action = request.url.queryParameters['action'];
      if (action == 'alexaLinkStatus') {
        return http.Response('{"success":true,"state":"$serverState"}', 200);
      }
      if (action == 'alexaUnlink' && request.method == 'POST') {
        serverState = 'UNLINKED';
        return http.Response('{"success":true,"state":"UNLINKED"}', 200);
      }
      return http.Response('{"success":false}', 404);
    });
    AlexaLinkService.testAuthenticate = (url, callbackScheme) async {
      expect(url, 'https://efactor.tech/alexa/link/?token=test-token');
      expect(callbackScheme, 'efactorapp');
      serverState = 'LINKED';
      return 'efactorapp://alexa/linked';
    };
    addTearDown(() {
      AlexaLinkService.testHttpClient = null;
      AlexaLinkService.testAuthenticate = null;
    });

    final schema = _buildIotSchema(displayMode: 'voiceAssistantSheet');
    final components = schema['page']['components'] as List;
    final items = components[0]['items'] as List;
    items[0] = <String, dynamic>{
      'id': 'alexa',
      'label': 'Alexa',
      'icon': 'alexaBrand',
      'url': 'https://efactor.tech/alexa/link/',
    };

    final state = IotSduiState(schema: schema, accessToken: 'test-token');
    final renderer = IotSduiRenderer(state);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SafeArea(child: Builder(builder: renderer.build)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Opening sheet fetches alexaLinkStatus -> UNLINKED -> "Link account".
    await tester.tap(find.byTooltip('Voice assistants'));
    await tester.pumpAndSettle();
    expect(requests, <String>['GET alexaLinkStatus']);
    expect(find.text('Link account'), findsNWidgets(2));

    // Tap Alexa's "Link account" -> runs Custom Tab flow -> re-checks status -> shows "Unlink".
    await tester.tap(find.text('Link account').first);
    await tester.pumpAndSettle();
    expect(requests, <String>['GET alexaLinkStatus', 'GET alexaLinkStatus']);
    expect(find.text('Linked'), findsOneWidget);
    expect(find.text('Unlink'), findsOneWidget);

    // Tap "Unlink" -> confirmation dialog -> confirm -> POST alexaUnlink -> "Link account".
    await tester.tap(find.text('Unlink'));
    await tester.pumpAndSettle();
    expect(find.text('Unlink Alexa?'), findsOneWidget);

    await tester.tap(find.text('Unlink').last);
    await tester.pumpAndSettle();
    expect(
      requests,
      <String>[
        'GET alexaLinkStatus',
        'GET alexaLinkStatus',
        'POST alexaUnlink',
        'GET alexaLinkStatus',
      ],
    );
    expect(find.text('Link account'), findsNWidgets(2));
  });

  testWidgets(
      'absent or unknown displayMode keeps legacy 2-card shortcut row intact',
      (WidgetTester tester) async {
    for (final mode in <String?>[null, 'unknownFutureMode']) {
      final state = IotSduiState(
        schema: _buildIotSchema(displayMode: mode),
        accessToken: 'test-token',
      );
      final renderer = IotSduiRenderer(state);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SafeArea(
              child: Builder(builder: renderer.build),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Voice assistants'), findsNothing);
      expect(find.text('Alexa'), findsOneWidget);
      expect(find.text('Google Home'), findsOneWidget);
    }
  });

  testWidgets(
      'Google Home row (googleAccountLink + onTap.linkUrl) opens the Google Home app, never the Alexa OAuth flow',
      (WidgetTester tester) async {
    const linkUrl =
        'https://home.google.com/home-app/?deeplink=setup%2Fha_linking%3Fagent_id%3Defactor-internet-of-everything';
    var alexaAuthCalls = 0;
    AlexaLinkService.testAuthenticate = (url, callbackScheme) async {
      alexaAuthCalls++;
      return 'efactorapp://alexa/linked';
    };
    AlexaLinkService.testHttpClient = MockClient(
        (request) async => http.Response('{"success":true,"state":"UNLINKED"}', 200));
    GoogleLinkService.testHttpClient = MockClient((request) async => http.Response(
        '{"status":"success","google_linked":false,"connection_status":"NOT_LINKED"}',
        200));
    const nativeChannel = MethodChannel('tech.efactor/circle_connect');
    final nativeCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (MethodCall call) async {
      nativeCalls.add(call);
      return call.method == 'openUrlInPackage';
    });
    addTearDown(() {
      AlexaLinkService.testAuthenticate = null;
      AlexaLinkService.testHttpClient = null;
      GoogleLinkService.testHttpClient = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, null);
    });

    final schema = _buildIotSchema(displayMode: 'voiceAssistantSheet');
    final items = (schema['page']['components'] as List)[0]['items'] as List;
    items[0] = <String, dynamic>{
      'id': 'alexa',
      'label': 'Alexa',
      'icon': 'alexaBrand',
      'url': 'https://efactor.tech/alexa/link/',
    };
    // Exact block from the Google Home backend contract.
    items[1] = <String, dynamic>{
      'id': 'google-home',
      'label': 'Google Home',
      'icon': 'googleHomeBrand',
      'onTap': <String, dynamic>{
        'action': 'googleAccountLink',
        'external': true,
        'linkUrl': linkUrl,
        'api': <String, dynamic>{
          'base': 'https://efactor.tech/ask-sdk/google-link-status.php',
          'status': <String, dynamic>{'method': 'GET', 'authScheme': 'raw'},
        },
        'statusBindings': <String, dynamic>{
          'linked': <String>['CONNECTED'],
          'unlinked': <String>['NOT_LINKED'],
          'relinkRequired': <String>['RELINK_REQUIRED'],
        },
        'manage': <String, dynamic>{
          'package': 'com.google.android.apps.chromecast.app',
          'fallbackUrl': 'https://home.google.com/home-app/',
        },
        'labels': <String, dynamic>{
          'link': 'Link Google',
          'notLinked': 'Not connected',
          'manage': 'Manage in Google Home',
        },
      },
    };

    final state = IotSduiState(schema: schema, accessToken: 'test-token');
    final renderer = IotSduiRenderer(state);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: SafeArea(child: Builder(builder: renderer.build))),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Voice assistants'));
    await tester.pumpAndSettle();

    // Google row uses the Google labels (not Alexa's defaults).
    expect(find.text('Not connected'), findsOneWidget);
    expect(find.text('Link Google'), findsOneWidget);

    await tester.tap(find.text('Link Google'));
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();

    // Never the Alexa OAuth / Custom Tab flow.
    expect(alexaAuthCalls, 0);
    // Opened directly in the Google Home app.
    final open = nativeCalls.where((c) => c.method == 'openUrlInPackage').toList();
    expect(open, hasLength(1));
    expect((open.single.arguments as Map)['url'], linkUrl);
    expect((open.single.arguments as Map)['package'],
        'com.google.android.apps.chromecast.app');
    // No browser launch.
    expect(launchedUrls, isEmpty);
  });
}
