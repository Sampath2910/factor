import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/screen_share_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePlatform implements ScreenSharePlatform {
  final List<String> calls = <String>[];
  final List<Object?> args = <Object?>[];
  Object? Function(String method)? answer;
  Future<Object?> Function(MethodCall call)? handler;

  @override
  Future<Object?> invoke(String method, [Object? arguments]) async {
    calls.add(method);
    args.add(arguments);
    return answer?.call(method);
  }

  @override
  void setHandler(Future<Object?> Function(MethodCall call) h) => handler = h;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakePlatform fake;
  final share = ScreenShareService.instance;

  setUp(() {
    fake = _FakePlatform();
    share.platform = fake;
    ScreenShareService.isAndroidOverride = true;
  });

  tearDown(() => ScreenShareService.isAndroidOverride = null);

  group('service', () {
    test('Android only (iPhone needs a broadcast extension, later)', () {
      expect(share.supported, isTrue);
      ScreenShareService.isAndroidOverride = false;
      expect(share.supported, isFalse);
    });

    test('start asks the phone; consent declined -> cancelled', () async {
      await share.start();
      expect(fake.calls, <String>['start']);
      fake.answer = (_) => throw PlatformException(code: 'cancelled');
      await expectLater(share.start(),
          throwsA(isA<ScreenShareError>().having((e) => e.code, 'code', 'cancelled')));
    });

    test('not supported: start fails, nothing sent', () async {
      ScreenShareService.isAndroidOverride = false;
      await expectLater(share.start(),
          throwsA(isA<ScreenShareError>().having((e) => e.code, 'code', 'unavailable')));
      await share.stop();
      expect(fake.calls, isEmpty);
    });

    test('only answers and candidates are relayed to the phone', () async {
      await share.signal(<String, dynamic>{'type': 'answer', 'sdp': 'v=0'});
      await share.signal(<String, dynamic>{
        'type': 'candidate',
        'candidate': 'candidate:1 1 udp 1 10.0.0.2 5000 typ host',
        'sdpMid': '0',
        'sdpMLineIndex': 0,
      });
      await share.signal(<String, dynamic>{'type': 'offer', 'sdp': 'x'});
      expect(fake.calls, <String>['signal', 'signal']);
      expect((fake.args[0]! as Map)['sdp'], 'v=0');
      expect((fake.args[1]! as Map)['sdpMLineIndex'], 0);
    });

    test('offer / candidates and "ended" from the phone reach the page streams',
        () async {
      final signals = <Map<String, dynamic>>[];
      final ended = <String>[];
      final a = share.signals.listen(signals.add);
      final b = share.ended.listen(ended.add);
      await share.handleNativeCall(const MethodCall(
          'screenShareSignal', <String, dynamic>{'type': 'offer', 'sdp': 'v=0'}));
      await share.handleNativeCall(const MethodCall(
          'screenShareEnded', <String, dynamic>{'reason': 'notification'}));
      await Future<void>.delayed(Duration.zero);
      expect(signals.single['type'], 'offer');
      expect(ended, <String>['notification']);
      await a.cancel();
      await b.cancel();
    });

    test('page token: 32 hex characters, new every time', () {
      final t1 = ScreenShareService.newPageToken();
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(t1), isTrue);
      expect(t1, isNot(ScreenShareService.newPageToken()));
    });
  });

  group('page script', () {
    test('provides getDisplayMedia with the page token kept inside', () {
      final js = GridInAppWebViewPage.buildScreenShareJs('tok123');
      expect(js, contains('var pageToken = "tok123";'));
      expect(js, contains('navigator.mediaDevices.getDisplayMedia = getDisplayMedia'));
      expect(js, contains('msg.token = pageToken;'));
      expect(js, contains('if (!window.__efactorScreenShare'));
    });

    test('a phone-side stop ends the track like the desktop "Stop sharing"', () {
      final js = GridInAppWebViewPage.buildScreenShareJs('t');
      expect(js, contains("t.dispatchEvent(new Event('ended'))"));
      expect(js, contains("new DOMException('Permission denied', 'NotAllowedError')"));
    });

    test('calls into the page', () {
      expect(
        GridInAppWebViewPage.buildScreenShareCallJs(
            'onSignal', <String, dynamic>{'type': 'offer'}),
        contains('window.__efactorScreenShare.onSignal({"type":"offer"})'),
      );
      expect(GridInAppWebViewPage.buildScreenShareCallJs('onEnded', 'system'),
          contains('onEnded("system")'));
    });

    test('resolves only after the first picture (10 s limit)', () {
      final js = GridInAppWebViewPage.buildScreenShareJs('t');
      expect(js, contains("track.addEventListener('unmute', deliver, { once: true })"));
      expect(js, contains('}, 10000);'));
    });

    test('the offline page the app loaded: empty / about:blank allowed', () {
      bool ok(String? u, {bool offline = false}) =>
          GridInAppWebViewPage.isScreenShareUrlAllowed(u, offlinePageLoadedByApp: offline);
      expect(ok(null), isFalse);
      expect(ok('about:blank'), isFalse);
      expect(ok(null, offline: true), isTrue);
      expect(ok('about:blank', offline: true), isTrue);
      expect(ok('https://evil.example/', offline: true), isFalse);
      expect(ok('data:text/html,x', offline: true), isFalse);
    });

    test('only the main page on https://efactor.tech', () {
      bool ok(String? u) => GridInAppWebViewPage.isScreenShareUrlAllowed(u);
      expect(ok('https://efactor.tech/index.php/grid/team'), isTrue);
      expect(ok('https://efactor.tech/grid/huddle/5'), isTrue);
      expect(ok('http://efactor.tech/index.php/grid'), isFalse);
      expect(ok('https://evil.example/'), isFalse);
      expect(ok('https://efactor.tech.evil.example/'), isFalse);
      expect(ok('https://efactor.tech:8443/'), isFalse);
      expect(ok(null), isFalse);
      expect(ok('about:blank'), isFalse);
    });
  });
}
