import 'package:efactor_sdui/services/call_pip.dart';
import 'package:efactor_sdui/services/huddle_session.dart';
import 'package:efactor_sdui/services/ongoing_call_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> nativeCalls;

  setUp(() {
    // OngoingCallService talks to the native side over this channel; answer
    // it here so tests (including the fake-clock ones) never wait for a
    // platform that isn't there.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('tech.efactor/circle_connect'),
      (MethodCall call) async => true,
    );
    CallPip.resetForTesting();
    HuddleSession.instance.resetForTesting();
    nativeCalls = <String>[];
    CallPip.isAndroidOverride = true;
    CallPip.invokeOverride = (method) async {
      nativeCalls.add(method);
      return true;
    };
  });

  tearDown(() async {
    await HuddleSession.instance.ended(const <String, dynamic>{});
    await OngoingCallService.instance.stopCall();
    CallPip.resetForTesting();
    HuddleSession.instance.resetForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('tech.efactor/circle_connect'),
      null,
    );
  });

  group('HuddleMessage', () {
    test('huddleJoined, exact example from the Professional Space team', () {
      final m = HuddleMessage.fromJson(const <String, dynamic>{
        'action': 'huddleJoined',
        'channel_id': 12,
        'channel_name': 'design',
        'huddle_id': 345,
        'video': false,
      });
      expect(m.channelId, '12');
      expect(m.huddleId, '345');
      expect(m.label, '#design');
      expect(m.video, isFalse);
      expect(m.muted, isNull);
    });

    test('huddleState, exact example: muted and camera', () {
      final m = HuddleMessage.fromJson(const <String, dynamic>{
        'action': 'huddleState',
        'channel_id': 12,
        'huddle_id': 345,
        'muted': true,
        'camera': false,
      });
      expect(m.muted, isTrue);
      expect(m.cameraOn, isFalse);
      expect(m.video, isFalse);
    });

    test('a name that already has # is not doubled', () {
      expect(
          HuddleMessage.fromJson(const <String, dynamic>{'channel_name': '#ops'}).label,
          '#ops');
    });

    test('no name: falls back to the channel id, else empty', () {
      expect(HuddleMessage.fromJson(const <String, dynamic>{'channel_id': '9'}).label,
          '#9');
      expect(HuddleMessage.fromJson(const <String, dynamic>{}).label, '');
    });
  });

  group('HuddleSession', () {
    test('joined: call service as a huddle, guard on, small window on',
        () async {
      await HuddleSession.instance.joined(const <String, dynamic>{
        'channel_id': '42',
        'huddle_id': '7',
        'channel_name': 'design',
      });
      expect(HuddleSession.instance.active, isTrue);
      // The Home-refresh guard (#43) and the WebView keep-alive follow this.
      expect(OngoingCallService.instance.callActive.value, isTrue);
      expect(OngoingCallService.instance.activeCallId, 'huddle:7');
      expect(nativeCalls, contains('setHuddlePip active=true muted=false'));
    });

    test('huddleState updates the Mute / Unmute button', () async {
      await HuddleSession.instance.joined(const <String, dynamic>{'channel_id': '1'});
      await HuddleSession.instance.state(const <String, dynamic>{'muted': true});
      expect(HuddleSession.instance.muted, isTrue);
      expect(nativeCalls.last, 'setHuddlePip active=true muted=true');
    });

    test('huddleState before joining does nothing', () async {
      await HuddleSession.instance.state(const <String, dynamic>{'muted': true});
      expect(nativeCalls, isEmpty);
      expect(HuddleSession.instance.active, isFalse);
    });

    test('left / ended: window off, call service stopped, guard off',
        () async {
      await HuddleSession.instance.joined(const <String, dynamic>{'huddle_id': '7'});
      await HuddleSession.instance.ended(const <String, dynamic>{});
      expect(HuddleSession.instance.active, isFalse);
      expect(OngoingCallService.instance.callActive.value, isFalse);
      expect(nativeCalls.last, 'setHuddlePip active=false muted=false');
    });

    test('a Circle Connect call already running is not taken over', () async {
      await OngoingCallService.instance
          .startCall(callId: 'cc-1', callType: 'video', name: 'x');
      await HuddleSession.instance.joined(const <String, dynamic>{'huddle_id': '7'});
      expect(OngoingCallService.instance.activeCallId, 'cc-1');
      await HuddleSession.instance.ended(const <String, dynamic>{});
      // Ending the huddle must not end the Circle Connect call.
      expect(OngoingCallService.instance.activeCallId, 'cc-1');
      expect(OngoingCallService.instance.callActive.value, isTrue);
    });
  });

  group('camera and leave', () {
    test('camera turning on / off in huddleState updates the call service',
        () async {
      await HuddleSession.instance.joined(const <String, dynamic>{
        'channel_id': 12,
        'huddle_id': 345,
        'video': false,
      });
      expect(HuddleSession.instance.camera, isFalse);
      expect(OngoingCallService.instance.activeCallType, 'audio');
      await HuddleSession.instance
          .state(const <String, dynamic>{'muted': false, 'camera': true});
      expect(HuddleSession.instance.camera, isTrue);
      expect(OngoingCallService.instance.activeCallType, 'video');
      await HuddleSession.instance
          .state(const <String, dynamic>{'muted': false, 'camera': false});
      expect(OngoingCallService.instance.activeCallType, 'audio');
    });

    testWidgets('after Leave the session waits for huddleLeft',
        (tester) async {
      await HuddleSession.instance.joined(const <String, dynamic>{'huddle_id': 345});
      HuddleSession.instance.leaveRequested();
      await tester.pump(const Duration(seconds: 5));
      // Still running: the page is leaving on the server.
      expect(HuddleSession.instance.active, isTrue);
      expect(OngoingCallService.instance.callActive.value, isTrue);
      await HuddleSession.instance.ended(const <String, dynamic>{'huddle_id': 345});
      expect(HuddleSession.instance.active, isFalse);
      await tester.pump(HuddleSession.leaveTimeout);
      expect(HuddleSession.instance.active, isFalse);
    });

    testWidgets('no huddleLeft after Leave: the session ends by itself',
        (tester) async {
      await HuddleSession.instance.joined(const <String, dynamic>{'huddle_id': 345});
      HuddleSession.instance.leaveRequested();
      await tester.pump(HuddleSession.leaveTimeout + const Duration(seconds: 1));
      await tester.pump();
      expect(HuddleSession.instance.active, isFalse);
      expect(OngoingCallService.instance.callActive.value, isFalse);
    });
  });

  group('small window events and buttons', () {
    test('page events: exact names from the Professional Space team', () {
      expect(CallPip.huddlePipJs(true),
          contains("new CustomEvent('efactor-pip',{detail:{active:true}})"));
      expect(CallPip.huddlePipJs(false), contains('{detail:{active:false}}'));
      expect(CallPip.huddlePipActionJs('mute'),
          contains("new CustomEvent('efactor-pip-action',"));
      expect(CallPip.huddlePipActionJs('leave'),
          contains('{detail:{action:"leave"}}'));
      // Circle Connect keeps its own event.
      expect(CallPip.pipChangedJs(true), contains('circleConnectPipChanged'));
    });

    test('window buttons reach the page as actions', () async {
      final seen = <String>[];
      final sub = CallPip.actions.listen(seen.add);
      await CallPip.handleNativeCall(
          const MethodCall('pipAction', <String, dynamic>{'action': 'mute'}));
      await CallPip.handleNativeCall(
          const MethodCall('pipAction', <String, dynamic>{'action': 'leave'}));
      await Future<void>.delayed(Duration.zero);
      expect(seen, <String>['mute', 'leave']);
      await sub.cancel();
    });

    test('closing the window with X is reported; expanding back is not',
        () async {
      var dismissed = 0;
      final sub = CallPip.dismissed.listen((_) => dismissed++);
      await CallPip.handleNativeCall(const MethodCall(
          'pipChanged', <String, dynamic>{'inPip': false, 'dismissed': false}));
      await CallPip.handleNativeCall(const MethodCall(
          'pipChanged', <String, dynamic>{'inPip': false, 'dismissed': true}));
      await Future<void>.delayed(Duration.zero);
      expect(dismissed, 1);
      expect(CallPip.inPip.value, isFalse);
      await sub.cancel();
    });

    test('neither Android nor iPhone: the huddle window is never set up',
        () async {
      CallPip.isAndroidOverride = false;
      CallPip.isIOSOverride = false;
      await CallPip.setHuddlePip(active: true);
      expect(nativeCalls, isEmpty);
    });

    test('iPhone: the window gets the huddle WebView, no buttons', () async {
      CallPip.isAndroidOverride = false;
      CallPip.isIOSOverride = true;
      CallPip.huddleWebViewId = 42;
      await CallPip.setHuddlePip(active: true, muted: true);
      await CallPip.setHuddlePip(active: false);
      expect(nativeCalls, <String>[
        'setHuddlePip ios active=true webViewId=42',
        'setHuddlePip ios active=false webViewId=42',
      ]);
      expect(CallPip.huddleWebViewId, isNull);
    });

    test('iPhone Circle Connect video call: window armed, then cleared', () async {
      CallPip.isAndroidOverride = false;
      CallPip.isIOSOverride = true;
      await CallPip.setIosCallPip(active: true, webViewId: 7);
      await CallPip.setIosCallPip(active: false);
      expect(nativeCalls, <String>[
        'setIosCallPip active=true webViewId=7',
        'setIosCallPip active=false webViewId=null',
      ]);
    });

    test('Android: the iPhone call window is never set up', () async {
      CallPip.isAndroidOverride = true;
      CallPip.isIOSOverride = false;
      await CallPip.setIosCallPip(active: true, webViewId: 7);
      expect(nativeCalls, isEmpty);
    });

    test('iPhone: without the WebView id nothing is set up', () async {
      CallPip.isAndroidOverride = false;
      CallPip.isIOSOverride = true;
      await CallPip.setHuddlePip(active: true);
      expect(nativeCalls, isEmpty);
    });

    test('iPhone: closing the window with X reaches the page as Leave',
        () async {
      var dismissed = 0;
      final sub = CallPip.dismissed.listen((_) => dismissed++);
      await CallPip.handleNativeCall(const MethodCall(
          'pipChanged', <String, dynamic>{'inPip': true, 'dismissed': false}));
      expect(CallPip.inPip.value, isTrue);
      await CallPip.handleNativeCall(const MethodCall(
          'pipChanged', <String, dynamic>{'inPip': false, 'dismissed': true}));
      await Future<void>.delayed(Duration.zero);
      expect(dismissed, 1);
      await sub.cancel();
    });
  });
}
