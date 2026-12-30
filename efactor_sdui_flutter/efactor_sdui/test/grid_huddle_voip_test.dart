import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/grid_huddle_voip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> channelCalls;
  late List<http.Request> posts;
  late String cookie;
  late String serverReply;

  setUp(() {
    GridHuddleVoip.resetForTesting();
    GridInAppWebViewPage.clearPendingTargetUrl();
    channelCalls = <String>[];
    posts = <http.Request>[];
    cookie = 'ci_session=abc123; other=1';
    serverReply = '{"success":true,"data":{"registered":true,"platform":"ios"}}';
    GridHuddleVoip.isIOSOverride = true;
    GridHuddleVoip.installationIdOverride = () async => 'install-1';
    GridHuddleVoip.fcmTokenOverride = 'fcm-1';
    GridHuddleVoip.invokeOverride = (method, [args]) async {
      channelCalls.add('$method ${args ?? ''}'.trim());
      if (method == 'getCookies') return cookie;
      if (method == 'getVoipToken') {
        return <String, String>{
          'token': 'voip-1',
          'environment': 'sandbox',
          'bundleId': 'com.efactor.sdui',
        };
      }
      return null;
    };
    GridHuddleVoip.httpClientOverride = MockClient((request) async {
      posts.add(request);
      return http.Response(serverReply, 200);
    });
  });

  tearDown(GridHuddleVoip.resetForTesting);

  group('register with GRID', () {
    test('sends the agreed fields with the ci_session cookie', () async {
      expect(await GridHuddleVoip.register(reason: 't'), isTrue);
      expect(posts, hasLength(1));
      final req = posts.single;
      expect(req.url.toString(),
          'https://efactor.tech/index.php/grid/api/push/device-token');
      expect(req.headers['Cookie'], contains('ci_session=abc123'));
      expect(req.bodyFields, <String, String>{
        'platform': 'ios',
        'token': 'fcm-1',
        'voip_token': 'voip-1',
        'environment': 'sandbox',
        'bundle_id': 'com.efactor.sdui',
        'installation_id': 'install-1',
        'supports_huddle_voip': 'true',
      });
    });

    test('no web session yet: nothing is sent (retried on page load)',
        () async {
      cookie = 'other=1';
      expect(await GridHuddleVoip.register(), isFalse);
      expect(posts, isEmpty);
    });

    test('nothing changed since the last success: not sent again', () async {
      await GridHuddleVoip.register();
      await GridHuddleVoip.register();
      expect(posts, hasLength(1));
    });

    test('server says success false: not marked registered', () async {
      serverReply = '{"success":false,"code":"x"}';
      expect(await GridHuddleVoip.register(), isFalse);
      expect(await GridHuddleVoip.register(), isFalse);
      expect(posts, hasLength(2));
    });

    test('no VoIP token: nothing is sent', () async {
      GridHuddleVoip.invokeOverride = (method, [args]) async =>
          method == 'getCookies' ? cookie : null;
      expect(await GridHuddleVoip.register(), isFalse);
      expect(posts, isEmpty);
    });

    test('Android: never registers', () async {
      GridHuddleVoip.isIOSOverride = false;
      expect(await GridHuddleVoip.register(), isFalse);
      expect(posts, isEmpty);
      expect(channelCalls, isEmpty);
    });
  });

  group('logout', () {
    test('marks the phone signed out, then unregisters with the cookie',
        () async {
      GridHuddleVoip.noteVoipToken('voip-1');
      await GridHuddleVoip.unregister();
      expect(channelCalls.first, contains('setVoipSignedIn'));
      expect(channelCalls.first, contains('false'));
      expect(posts.single.url.toString(),
          'https://efactor.tech/index.php/grid/api/push/device-token/unregister');
      expect(posts.single.bodyFields, <String, String>{
        'installation_id': 'install-1',
        'voip_token': 'voip-1',
      });
    });

    test('no session left: still marked signed out, nothing sent', () async {
      cookie = '';
      await GridHuddleVoip.unregister();
      expect(channelCalls.first, contains('setVoipSignedIn'));
      expect(posts, isEmpty);
    });
  });

  group('huddle accept / leave', () {
    test('cold start: the huddle opens as the first screen', () async {
      await GridHuddleVoip.openOnAnswer(<String, dynamic>{
        'target_url': 'https://efactor.tech/index.php/grid/huddle/42',
      }, cold: true);
      expect(GridInAppWebViewPage.pendingTargetUrl,
          'https://efactor.tech/index.php/grid/huddle/42');
    });

    test('a non-eFactor URL opens nothing', () async {
      await GridHuddleVoip.openOnAnswer(<String, dynamic>{
        'target_url': 'https://evil.example/huddle',
      }, cold: true);
      expect(GridInAppWebViewPage.pendingTargetUrl, isNull);
    });

    test('huddleLeft / huddleEnded end the CallKit call for that channel',
        () async {
      await GridHuddleVoip.endHuddleCall(channelId: '42', huddleId: '7');
      expect(channelCalls.single, contains('endHuddleCall'));
      expect(channelCalls.single, contains('42'));
    });
  });

  test('web page fallback flags (iOS, token known)', () {
    expect(GridHuddleVoip.webFlagsJs(), isEmpty);
    GridHuddleVoip.noteVoipToken('voip-1', environment: 'production');
    final js = GridHuddleVoip.webFlagsJs();
    expect(js, contains('window.__efactor_voip_token = "voip-1";'));
    expect(js, contains('window.__efactor_voip_environment = "production";'));
    expect(js, contains('window.__efactor_supports_huddle_voip = true;'));
    GridHuddleVoip.isIOSOverride = false;
    expect(GridHuddleVoip.webFlagsJs(), isEmpty);
  });

  test('session cookie detection', () {
    expect(GridHuddleVoip.hasSession('ci_session=x'), isTrue);
    expect(GridHuddleVoip.hasSession('a=1; ci_session=x'), isTrue);
    expect(GridHuddleVoip.hasSession('my_ci_session=x'), isFalse);
    expect(GridHuddleVoip.hasSession(''), isFalse);
  });
}
