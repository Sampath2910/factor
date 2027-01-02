import 'dart:async';
import 'dart:convert';

import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/circle_connect_lock_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 32 bytes, base64.
final String _validKey = base64Encode(List<int>.generate(32, (i) => i));

class _FakePlatform implements CircleConnectLockPlatform {
  final List<String> calls = <String>[];
  final List<Map<String, Object?>?> args = <Map<String, Object?>?>[];
  Object? Function(String method, Map<String, Object?>? args)? answer;
  Completer<Object?>? hold;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) async {
    calls.add(method);
    args.add(arguments);
    if (hold != null) return hold!.future;
    return answer?.call(method, arguments);
  }
}

Matcher _lockError(String code) => isA<CircleConnectLockError>()
    .having((e) => e.code, 'code', code);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakePlatform fake;
  final lock = CircleConnectLockService.instance;

  setUp(() {
    fake = _FakePlatform();
    lock.platform = fake;
  });

  group('isAvailable', () {
    test('passes the phone answer through', () async {
      fake.answer = (_, __) => <String, Object?>{'available': true, 'biometric': true};
      expect(await lock.isAvailable(), <String, dynamic>{'available': true, 'biometric': true});
    });

    test('no screen lock: available false, biometric false, reason', () async {
      fake.answer = (_, __) => <String, Object?>{
            'available': false,
            'biometric': true,
            'reason': 'no_screen_lock',
          };
      expect(await lock.isAvailable(), <String, dynamic>{
        'available': false,
        'biometric': false,
        'reason': 'no_screen_lock',
      });
    });

    test('Android 7-8 style answer: passcode only', () async {
      fake.answer = (_, __) => <String, Object?>{'available': true, 'biometric': false};
      expect(await lock.isAvailable(), <String, dynamic>{'available': true, 'biometric': false});
    });

    test('a native error never throws: not available', () async {
      fake.answer = (_, __) => throw PlatformException(code: 'boom');
      final r = await lock.isAvailable();
      expect(r['available'], isFalse);
      expect(r['biometric'], isFalse);
    });
  });

  group('getKey', () {
    test('sends the account storage name and default title', () async {
      fake.answer = (_, __) => <String, Object?>{'key': _validKey, 'created': false};
      final r = await lock.getKey('user-42');
      expect(r, <String, dynamic>{'key': _validKey, 'created': false});
      expect(fake.calls, <String>['getKey']);
      expect(fake.args.single!['name'], CircleConnectLockService.storageNameFor('user-42'));
      expect(fake.args.single!['title'], CircleConnectLockService.defaultKeyTitle);
    });

    test('uses the page title and reports created', () async {
      fake.answer = (_, __) => <String, Object?>{'key': _validKey, 'created': true};
      final r = await lock.getKey(' 7 ', title: 'Open Locked chats');
      expect(r['created'], isTrue);
      expect(fake.args.single!['title'], 'Open Locked chats');
      expect(fake.args.single!['name'], CircleConnectLockService.storageNameFor('7'));
    });

    test('empty account id: failed, the phone is not asked', () async {
      await expectLater(lock.getKey('  '), throwsA(_lockError('failed')));
      expect(fake.calls, isEmpty);
    });

    for (final entry in <String, String>{
      'cancelled': 'cancelled',
      'locked_out': 'locked_out',
      'unavailable': 'unavailable',
      'failed': 'failed',
      'something_else': 'failed',
    }.entries) {
      test('native ${entry.key} -> ${entry.value}', () async {
        fake.answer = (_, __) => throw PlatformException(code: entry.key);
        await expectLater(lock.getKey('1'), throwsA(_lockError(entry.value)));
      });
    }

    test('a key that is not 32 bytes is never given to the page', () async {
      fake.answer = (_, __) => <String, Object?>{'key': base64Encode(<int>[1, 2, 3])};
      await expectLater(lock.getKey('1'), throwsA(_lockError('failed')));
      fake.answer = (_, __) => <String, Object?>{'key': 'not base64 !!'};
      await expectLater(lock.getKey('1'), throwsA(_lockError('failed')));
    });

    test('no native side: unavailable', () async {
      fake.answer = (_, __) => throw MissingPluginException();
      await expectLater(lock.getKey('1'), throwsA(_lockError('unavailable')));
    });

    test('one prompt at a time', () async {
      fake.hold = Completer<Object?>();
      final first = lock.getKey('1');
      expect(lock.promptOpen, isTrue);
      await expectLater(lock.getKey('2'), throwsA(_lockError('failed')));
      await expectLater(lock.confirm(), throwsA(_lockError('failed')));
      fake.hold!.complete(<String, Object?>{'key': _validKey, 'created': false});
      expect((await first)['key'], _validKey);
      expect(lock.promptOpen, isFalse);
      expect(fake.calls, <String>['getKey']);
    });

    test('the prompt is released after an error', () async {
      fake.answer = (_, __) => throw PlatformException(code: 'cancelled');
      await expectLater(lock.getKey('1'), throwsA(_lockError('cancelled')));
      expect(lock.promptOpen, isFalse);
    });
  });

  group('confirm (App lock)', () {
    test('defaults: title and "Use PIN"', () async {
      fake.answer = (_, __) => true;
      expect(await lock.confirm(), <String, dynamic>{'success': true});
      expect(fake.args.single!['title'], CircleConnectLockService.defaultConfirmTitle);
      expect(fake.args.single!['cancelLabel'], 'Use PIN');
    });

    test('page texts are passed', () async {
      fake.answer = (_, __) => true;
      await lock.confirm(title: 'Unlock', cancelLabel: 'PIN');
      expect(fake.args.single!['title'], 'Unlock');
      expect(fake.args.single!['cancelLabel'], 'PIN');
    });

    test('"Use PIN" / closing -> cancelled; no fingerprint -> unavailable', () async {
      fake.answer = (_, __) => throw PlatformException(code: 'cancelled');
      await expectLater(lock.confirm(), throwsA(_lockError('cancelled')));
      fake.answer = (_, __) => throw PlatformException(code: 'unavailable');
      await expectLater(lock.confirm(), throwsA(_lockError('unavailable')));
    });
  });

  group('deleteKey / deleteAllKeys', () {
    test('deleteKey sends the storage name, no prompt', () async {
      fake.answer = (_, __) => true;
      expect(await lock.deleteKey('9'), <String, dynamic>{'success': true});
      expect(fake.args.single!['name'], CircleConnectLockService.storageNameFor('9'));
      expect(lock.promptOpen, isFalse);
    });

    test('deleteKey errors are failed; empty id is failed', () async {
      fake.answer = (_, __) => throw PlatformException(code: 'unavailable');
      await expectLater(lock.deleteKey('9'), throwsA(_lockError('failed')));
      await expectLater(lock.deleteKey(''), throwsA(_lockError('failed')));
    });

    test('deleteAllKeys asks the phone to delete every key', () async {
      fake.answer = (_, __) => true;
      await lock.deleteAllKeys();
      expect(fake.calls, <String>['deleteAll']);
    });
  });

  group('names and tokens', () {
    test('storage name: stable, one per account, filename-safe', () {
      final a = CircleConnectLockService.storageNameFor('a@b.com');
      expect(a, CircleConnectLockService.storageNameFor('a@b.com'));
      expect(a, isNot(CircleConnectLockService.storageNameFor('a@b.co')));
      expect(a, startsWith('cc_lock_'));
      expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(a), isTrue);
    });

    test('page token: 32 hex characters, new every time', () {
      final t1 = CircleConnectLockService.newPageToken();
      final t2 = CircleConnectLockService.newPageToken();
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(t1), isTrue);
      expect(t1, isNot(t2));
    });
  });

  group('page script', () {
    test('object first, then the ready event; token kept inside', () {
      final js = GridInAppWebViewPage.buildCircleConnectLockJs('abc123');
      expect(js, contains('if (!window.CircleConnectLock)'));
      expect(js, contains('var pageToken = "abc123";'));
      expect(js, contains('msg.token = pageToken;'));
      expect(js.indexOf('window.CircleConnectLock = {'),
          lessThan(js.indexOf("new Event('circleconnect-lock-ready')")));
      for (final name in <String>['isAvailable', 'getKey', 'deleteKey', 'confirm']) {
        expect(js, contains('$name: function'));
      }
    });

    test('page arguments cannot replace action, callId or token', () {
      final js = GridInAppWebViewPage.buildCircleConnectLockJs('t');
      expect(js.indexOf('msg[k] = args[k]'), lessThan(js.indexOf('msg.action = action')));
    });

    test('answer script', () {
      final js = GridInAppWebViewPage.buildCircleConnectLockResolveJs(
          'lock_1', false, <String, dynamic>{'error': 'cancelled'});
      expect(js, contains('_resolve("lock_1", false, {"error":"cancelled"})'));
    });
  });

  group('which pages are answered', () {
    bool allowed(String? url, {bool offline = false}) =>
        GridInAppWebViewPage.isCircleConnectLockUrlAllowed(url,
            offlinePageLoadedByApp: offline);

    test('the online Circle Connect page', () {
      expect(allowed('https://efactor.tech/grid-chat'), isTrue);
      expect(allowed('https://efactor.tech/grid-chat/'), isTrue);
      expect(allowed('https://efactor.tech/grid-chat?x=1#c'), isTrue);
      expect(allowed('https://efactor.tech/index.php/grid-chat'), isTrue);
      expect(allowed('https://EFACTOR.tech/index.php/grid-chat/chat/5'), isTrue);
    });

    test('never http, another site, a lookalike, another page or a port', () {
      expect(allowed('http://efactor.tech/grid-chat'), isFalse);
      expect(allowed('https://evil.example/grid-chat'), isFalse);
      expect(allowed('https://efactor.tech.evil.example/grid-chat'), isFalse);
      expect(allowed('https://www.efactor.tech/grid-chat'), isFalse);
      expect(allowed('https://efactor.tech/grid-chatx'), isFalse);
      expect(allowed('https://efactor.tech/index.php/grid'), isFalse);
      expect(allowed('https://efactor.tech:8443/grid-chat'), isFalse);
      expect(allowed('data:text/html,<p>x</p>'), isFalse);
    });

    test('empty / about:blank only for the offline page the app loaded', () {
      expect(allowed(null), isFalse);
      expect(allowed(''), isFalse);
      expect(allowed('about:blank'), isFalse);
      expect(allowed('https://efactor.tech'), isFalse);
      expect(allowed(null, offline: true), isTrue);
      expect(allowed('about:blank', offline: true), isTrue);
      expect(allowed('https://efactor.tech', offline: true), isTrue);
      expect(allowed('https://efactor.tech/index.php/grid-chat', offline: true), isTrue);
      expect(allowed('http://efactor.tech', offline: true), isFalse);
      expect(allowed('https://evil.example', offline: true), isFalse);
      expect(allowed('data:text/html,x', offline: true), isFalse);
    });

    test('what ends the offline page state', () {
      bool ends(String url) => GridInAppWebViewPage.endsCircleConnectOfflinePage(url);
      expect(ends('https://efactor.tech/grid-chat'), isTrue);
      expect(ends('https://evil.example/'), isTrue);
      expect(ends('http://efactor.tech/'), isFalse);
      expect(ends('https://efactor.tech'), isFalse);
      expect(ends('about:blank'), isFalse);
      expect(ends('data:text/html,x'), isFalse);
    });
  });
}
