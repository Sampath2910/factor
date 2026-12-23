import 'package:efactor_sdui/iot_sdui/iot_sdui_state.dart';
import 'package:efactor_sdui/services/google_link_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  tearDown(() => GoogleLinkService.testHttpClient = null);

  group('parseConnectionStatus', () {
    test('reads connection_status as the authority', () {
      expect(
        GoogleLinkService.parseConnectionStatus(
            '{"status":"success","connection_status":"NOT_LINKED"}'),
        GoogleLinkStatus.notLinked,
      );
      expect(
        GoogleLinkService.parseConnectionStatus(
            '{"connection_status":"CONNECTED"}'),
        GoogleLinkStatus.connected,
      );
      expect(
        GoogleLinkService.parseConnectionStatus(
            '{"connection_status":"RELINK_REQUIRED"}'),
        GoogleLinkStatus.relinkRequired,
      );
    });

    test('falls back to google_linked only when connection_status absent', () {
      expect(
        GoogleLinkService.parseConnectionStatus('{"google_linked":true}'),
        GoogleLinkStatus.connected,
      );
      expect(
        GoogleLinkService.parseConnectionStatus('{"google_linked":false}'),
        GoogleLinkStatus.notLinked,
      );
    });

    test('malformed JSON returns null (caller treats as transient)', () {
      expect(GoogleLinkService.parseConnectionStatus('not json'), isNull);
    });
  });

  group('fetchStatus', () {
    test('sends the token RAW (no Bearer prefix)', () async {
      String? sentAuth;
      GoogleLinkService.testHttpClient = MockClient((req) async {
        sentAuth = req.headers['Authorization'];
        return http.Response('{"connection_status":"CONNECTED"}', 200);
      });
      final r = await GoogleLinkService.instance.fetchStatus(token: 'TOK123');
      expect(sentAuth, 'TOK123');
      expect(r.status, GoogleLinkStatus.connected);
      expect(r.transientError, isFalse);
      expect(r.authExpired, isFalse);
    });

    test('401 → authExpired (keep last-known, never not-linked)', () async {
      GoogleLinkService.testHttpClient =
          MockClient((req) async => http.Response('', 401));
      final r = await GoogleLinkService.instance.fetchStatus(token: 't');
      expect(r.authExpired, isTrue);
      expect(r.transientError, isFalse);
    });

    test('405, 500, malformed and network error are all transient', () async {
      GoogleLinkService.testHttpClient =
          MockClient((req) async => http.Response('', 405));
      expect((await GoogleLinkService.instance.fetchStatus(token: 't'))
          .transientError, isTrue);

      GoogleLinkService.testHttpClient =
          MockClient((req) async => http.Response('oops', 500));
      expect((await GoogleLinkService.instance.fetchStatus(token: 't'))
          .transientError, isTrue);

      GoogleLinkService.testHttpClient =
          MockClient((req) async => http.Response('<<<not json', 200));
      expect((await GoogleLinkService.instance.fetchStatus(token: 't'))
          .transientError, isTrue);

      GoogleLinkService.testHttpClient =
          MockClient((req) async => throw Exception('network down'));
      expect((await GoogleLinkService.instance.fetchStatus(token: 't'))
          .transientError, isTrue);
    });
  });

  group('googleAccountLink schema block (backend contract)', () {
    final item = <String, dynamic>{
      'id': 'anything',
      'onTap': {
        'action': 'googleAccountLink',
        'external': true,
        'linkUrl': 'https://home.google.com/home-app/?deeplink=x',
        'api': {
          'base': 'https://example.test/google-link-status.php',
          'status': {'method': 'GET', 'authScheme': 'raw'}
        },
        'statusBindings': {
          'linked': ['CONNECTED'],
          'unlinked': ['NOT_LINKED'],
          'relinkRequired': ['RELINK_REQUIRED']
        },
        'manage': {
          'package': 'com.example.home',
          'fallbackUrl': 'https://example.test/manage'
        },
        'labels': {
          'link': 'Link account',
          'relink': 'Relink',
          'manage': 'Manage in Google Home',
          'loading': 'Connecting…'
        }
      }
    };

    test('reads every key from onTap', () {
      final c = GoogleLinkConfig.fromItem(item);
      expect(c.statusUrl, 'https://example.test/google-link-status.php');
      expect(c.authScheme, 'raw');
      expect(c.linkUrl, 'https://home.google.com/home-app/?deeplink=x');
      expect(c.managePackage, 'com.example.home');
      expect(c.manageUrl, 'https://example.test/manage');
      expect(c.statusBindings!['relinkRequired'], ['RELINK_REQUIRED']);
      expect(c.label('link'), 'Link account');
      expect(c.label('loading'), 'Connecting…');
      expect(c.label('missing'), isNull);
    });

    test('old flat keys still win (no behaviour change for old schemas)', () {
      final c = GoogleLinkConfig.fromItem({
        'statusUrl': 'https://old.test/s',
        'manageUrl': 'https://old.test/m',
        'onTap': {'action': 'googleLinkStatus'}
      });
      expect(c.statusUrl, 'https://old.test/s');
      expect(c.manageUrl, 'https://old.test/m');
      expect(c.authScheme, isNull);
      expect(c.statusBindings, isNull);
    });

    test('statusBindings map custom server values', () {
      final b = {
        'linked': ['OK'],
        'unlinked': ['NONE'],
        'relinkRequired': ['REAUTH']
      };
      expect(
          GoogleLinkService.parseConnectionStatus(
              '{"connection_status":"REAUTH"}',
              statusBindings: b),
          GoogleLinkStatus.relinkRequired);
      expect(
          GoogleLinkService.parseConnectionStatus('{"connection_status":"ok"}',
              statusBindings: b),
          GoogleLinkStatus.connected);
      // Built-in names still work as fallback.
      expect(
          GoogleLinkService.parseConnectionStatus(
              '{"connection_status":"NOT_LINKED"}',
              statusBindings: b),
          GoogleLinkStatus.notLinked);
    });

    test('authScheme bearer adds the prefix; raw/default does not', () async {
      String? sent;
      GoogleLinkService.testHttpClient = MockClient((req) async {
        sent = req.headers['Authorization'];
        return http.Response('{"connection_status":"CONNECTED"}', 200);
      });
      await GoogleLinkService.instance
          .fetchStatus(token: 'T', authScheme: 'bearer');
      expect(sent, 'Bearer T');
      await GoogleLinkService.instance
          .fetchStatus(token: 'T', authScheme: 'raw');
      expect(sent, 'T');
    });

    test('openAppByPackage is false off Android (falls back to URL)', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(
          await GoogleLinkService.instance.openAppByPackage('com.example.home'),
          isFalse);
    });
  });
  group('401 re-login', () {
    test('401 asks the host to re-login once and keeps last-known', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      var calls = 0;
      var code = 200;
      GoogleLinkService.testHttpClient = MockClient((req) async =>
          http.Response('{"connection_status":"CONNECTED"}', code));
      final state =
          IotSduiState(schema: const <String, dynamic>{}, accessToken: 't');
      state.authFailureHandler = () async => calls++;
      await state.refreshGoogleLinkStatus();
      expect(state.googleLinkStatus, GoogleLinkStatus.connected);
      code = 401;
      await state.refreshGoogleLinkStatus();
      await state.refreshGoogleLinkStatus();
      expect(calls, 1);
      expect(state.googleLinkStatus, GoogleLinkStatus.connected);
    });

    test('no handler set: 401 behaves as before', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      GoogleLinkService.testHttpClient =
          MockClient((req) async => http.Response('', 401));
      final state =
          IotSduiState(schema: const <String, dynamic>{}, accessToken: 't');
      await state.refreshGoogleLinkStatus();
      expect(state.googleLinkStatus, GoogleLinkStatus.unknown);
      expect(state.isGoogleStatusUnavailable, isFalse);
    });
  });
  group('open link in the Google Home app', () {
    test('linkPackage falls back to manage.package', () {
      final c = GoogleLinkConfig.fromItem({
        'onTap': {
          'action': 'googleAccountLink',
          'manage': {'package': 'com.example.home'},
        },
      });
      expect(c.linkPackage, 'com.example.home');
    });

    test('schema linkPackage wins; none set gives null (plain URL)', () {
      expect(
          GoogleLinkConfig.fromItem({
            'onTap': {
              'linkPackage': 'com.example.link',
              'manage': {'package': 'com.example.home'},
            },
          }).linkPackage,
          'com.example.link');
      expect(GoogleLinkConfig.fromItem({'onTap': {}}).linkPackage, isNull);
    });

    test('openUrlInPackage is false off Android (browser fallback)', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(
          await GoogleLinkService.instance
              .openUrlInPackage('https://example.test/x', 'com.example.home'),
          isFalse);
    });
  });
  test('openInNonBrowserApp returns false when no app handles it (browser fallback)', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    expect(
        await GoogleLinkService.instance.openInNonBrowserApp('https://example.test/x'),
        isFalse);
  });
}
