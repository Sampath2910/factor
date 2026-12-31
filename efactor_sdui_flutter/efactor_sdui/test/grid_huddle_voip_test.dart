import 'dart:convert';

import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/grid_huddle_voip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const String _installId = '3f2b8c1e-5a4d-4e6f-9b1a-2c3d4e5f6a7b';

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
    GridHuddleVoip.installationIdOverride = () async => _installId;
    GridHuddleVoip.fcmTokenOverride = 'fcm-1';
    GridHuddleVoip.invokeOverride = (method, [args]) async {
      channelCalls.add('$method ${args ?? ''}'.trim());
      if (method == 'getCookies') return cookie;
      if (method == 'getVoipToken') {
        return <String, String>{
          'token': 'voip-1',
          'environment': 'sandbox',
          'bundleId': 'com.efactor.sdui',
          'appVersion': '1.0.0+5',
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
    test('sends the GRID fields as JSON with the session cookie', () async {
      expect(await GridHuddleVoip.register(reason: 't'), isTrue);
      expect(posts, hasLength(1));
      final req = posts.single;
      expect(req.url.toString(),
          'https://efactor.tech/index.php/grid/api/push/device-token');
      expect(req.headers['Cookie'], contains('ci_session=abc123'));
      expect(req.headers['Content-Type'], startsWith('application/json'));
      expect(req.headers['X-Requested-With'], 'XMLHttpRequest');
      expect(jsonDecode(req.body), <String, dynamic>{
        'installation_id': _installId,
        'platform': 'ios',
        'token': 'fcm-1',
        'voip_token': 'voip-1',
        'environment': 'sandbox',
        'supports_huddle_voip': true,
        'bundle_id': 'com.efactor.sdui',
        'app_version': '1.0.0+5',
      });
    });

    test('fields meet the GRID validation rules', () {
      final f = GridHuddleVoip.registrationFields(
        voipToken: 'ab' * 32,
        fcmToken: '',
        installationId: _installId,
        environment: 'production',
        bundleId: 'com.efactor.sdui',
      );
      expect(GridHuddleVoip.installationIdPattern.hasMatch(f['installation_id']! as String), isTrue);
      expect(RegExp(r'^[0-9a-fA-F]{32,512}$').hasMatch(f['voip_token']! as String), isTrue);
      expect(f.containsKey('token'), isFalse); // VoIP only is allowed
      expect(f.containsKey('app_version'), isFalse); // omitted when unknown
      expect(f['supports_huddle_voip'], isTrue);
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
      expect(jsonDecode(posts.single.body), <String, dynamic>{
        'installation_id': _installId,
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

  test('page values the GRID page registers with (iOS, token known)', () {
    expect(GridHuddleVoip.webFlagsJs(installationId: _installId), isEmpty);
    GridHuddleVoip.noteVoipToken('voip-1', environment: 'production');
    final js = GridHuddleVoip.webFlagsJs(installationId: _installId);
    expect(js, contains('window.__efactor_voip_token = "voip-1";'));
    expect(js, contains('window.__efactor_voip_environment = "production";'));
    expect(js, contains('window.__efactor_bundle_id = "com.efactor.sdui";'));
    expect(js, contains('window.__efactor_supports_huddle_voip = true;'));
    expect(js, contains('window.__efactor_installation_id = "$_installId";'));
    GridHuddleVoip.isIOSOverride = false;
    expect(GridHuddleVoip.webFlagsJs(installationId: _installId), isEmpty);
  });

  test('an installation id the server would reject is not set', () {
    GridHuddleVoip.noteVoipToken('voip-1');
    for (final bad in <String>['', 'install-1', _installId.toUpperCase(),
        'efactor_1798700000000']) {
      expect(GridHuddleVoip.webFlagsJs(installationId: bad),
          isNot(contains('__efactor_installation_id')));
    }
  });

  test('session cookie detection', () {
    expect(GridHuddleVoip.hasSession('ci_session=x'), isTrue);
    expect(GridHuddleVoip.hasSession('a=1; ci_session=x'), isTrue);
    expect(GridHuddleVoip.hasSession('my_ci_session=x'), isFalse);
    expect(GridHuddleVoip.hasSession(''), isFalse);
  });
}
