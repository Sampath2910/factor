import 'dart:convert';

import 'package:efactor_sdui/services/call_lifecycle_tracker.dart';
import 'package:efactor_sdui/services/incoming_call_service.dart';
import 'package:efactor_sdui/services/native_call_ring.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, String> launch(String action, Map<String, String> data) =>
    <String, String>{'action': action, 'payload': jsonEncode(data)};

const ringPush = <String, String>{
  'type': 'INCOMING_CALL',
  'call_id': 'native_1',
  'caller_name': 'Pavan',
  'call_type': 'video',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> calls;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await CallLifecycleTracker.resetForTesting();
    calls = <String>[];
    NativeCallRing.isAndroidOverride = true;
    NativeCallRing.invokeOverride = (method, [args]) async {
      calls.add(args == null ? method : '$method:${jsonEncode(args)}');
      return null;
    };
  });

  tearDown(() async {
    NativeCallRing.isAndroidOverride = null;
    NativeCallRing.invokeOverride = null;
    IncomingCallService.instance.clearPendingRing();
    await IncomingCallService.instance
        .clearPendingAnswer(reason: 'test', callId: 'native_1');
  });

  group('rung natively marker (no double ring)', () {
    test('a fresh marker means the call was rung natively', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'efactor_native_ring_native_1': DateTime.now().millisecondsSinceEpoch,
      });
      expect(await NativeCallRing.wasRenderedNatively('native_1'), isTrue);
      expect(await NativeCallRing.wasRenderedNatively('other'), isFalse);
    });

    test('an old marker is ignored', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'efactor_native_ring_native_1': DateTime.now()
            .subtract(const Duration(minutes: 5))
            .millisecondsSinceEpoch,
      });
      expect(await NativeCallRing.wasRenderedNatively('native_1'), isFalse);
    });

    test('never on iOS', () async {
      NativeCallRing.isAndroidOverride = false;
      SharedPreferences.setMockInitialValues(<String, Object>{
        'efactor_native_ring_native_1': DateTime.now().millisecondsSinceEpoch,
      });
      expect(await NativeCallRing.wasRenderedNatively('native_1'), isFalse);
    });
  });

  group('launch payload', () {
    test('reads the call from the launch payload', () {
      final call = NativeCallRing.callFrom(launch('ring', ringPush));
      expect(call?.callId, 'native_1');
      expect(call?.callerName, 'Pavan');
      expect(call?.isVideo, isTrue);
    });

    test('bad or empty payloads give no call', () {
      expect(NativeCallRing.callFrom(null), isNull);
      expect(NativeCallRing.callFrom(<String, String>{'payload': 'not json'}),
          isNull);
      expect(
          NativeCallRing.callFrom(
              launch('ring', <String, String>{'type': 'INCOMING_CALL'})),
          isNull);
    });
  });

  group('handing a native launch to the call flow', () {
    test('full-screen tap shows the existing full-screen ring screen',
        () async {
      await NativeCallRing.handleLaunch(launch('ring', ringPush), warm: false);
      expect(IncomingCallService.instance.pendingRing?.callId, 'native_1');
    });

    test('a ring for a call that already ended is dropped and removed',
        () async {
      await CallLifecycleTracker.markCallFinished('native_1');
      await NativeCallRing.handleLaunch(launch('ring', ringPush), warm: true);
      expect(IncomingCallService.instance.pendingRing, isNull);
      expect(calls, contains(contains('cancelNativeCallNotification')));
    });

    test('Answer on a cold start is recorded for the answer hand-off',
        () async {
      await NativeCallRing.handleLaunch(launch('answer', ringPush),
          warm: false);
      expect(IncomingCallService.instance.pendingAnswer?.callId, 'native_1');
    });

    test('cold start without a native launch is not handled here', () async {
      expect(await NativeCallRing.consumeColdStartLaunch(), isFalse);
      expect(calls, <String>['getPendingNativeCallLaunch']);
    });

    test('cold start with a native launch is handled', () async {
      NativeCallRing.invokeOverride = (method, [args]) async =>
          method == 'getPendingNativeCallLaunch'
              ? launch('ring', ringPush)
              : null;
      expect(await NativeCallRing.consumeColdStartLaunch(), isTrue);
      expect(IncomingCallService.instance.pendingRing?.callId, 'native_1');
    });

    test('nothing to do on iOS', () async {
      NativeCallRing.isAndroidOverride = false;
      expect(await NativeCallRing.consumeColdStartLaunch(), isFalse);
      await NativeCallRing.cancel('native_1');
      expect(calls, isEmpty);
    });
  });

  test('cancel removes the native ring for that call', () async {
    await NativeCallRing.cancel('native_1');
    expect(calls, <String>[
      'cancelNativeCallNotification:{"callId":"native_1"}',
    ]);
  });

  group('call action token only goes to eFactor (native_action POST)', () {
    String url(String? room) =>
        IncomingCallService.nativeActionUri(room).toString();

    test('https efactor.tech and its subdomains keep their origin', () {
      expect(url('https://efactor.tech/index.php/grid-chat/room/1'),
          'https://efactor.tech/grid-chat/api/call/native_action');
      expect(url('https://app.efactor.tech/x'),
          'https://app.efactor.tech/grid-chat/api/call/native_action');
    });

    test('any other host, http, or no URL uses https://efactor.tech', () {
      const fallback = 'https://efactor.tech/grid-chat/api/call/native_action';
      expect(url('https://evil.example/room'), fallback);
      expect(url('https://efactor.tech.evil.example/room'), fallback);
      expect(url('http://efactor.tech/room'), fallback);
      expect(url(''), fallback);
      expect(url(null), fallback);
    });
  });
}
