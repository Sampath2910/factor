import 'package:efactor_sdui/home_sdui/dynamic_home_sdui_page.dart';
import 'package:efactor_sdui/services/ongoing_call_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Home update during a call', () {
    test('held while a call is connected', () {
      expect(
        DynamicHomeSduiPageCallGuard.shouldDefer(
            hasCurrentState: true, callActive: true),
        isTrue,
      );
    });

    test('applied when no call is connected', () {
      expect(
        DynamicHomeSduiPageCallGuard.shouldDefer(
            hasCurrentState: true, callActive: false),
        isFalse,
      );
    });

    test('the first load is never held, even during a call', () {
      expect(
        DynamicHomeSduiPageCallGuard.shouldDefer(
            hasCurrentState: false, callActive: true),
        isFalse,
      );
    });
  });

  group('OngoingCallService.callActive', () {
    tearDown(() => OngoingCallService.instance.stopCall());

    test('true on callStarted, false on callEnded', () async {
      final seen = <bool>[];
      void listener() => seen.add(OngoingCallService.instance.callActive.value);
      OngoingCallService.instance.callActive.addListener(listener);
      await OngoingCallService.instance
          .startCall(callId: 'c1', callType: 'audio', name: 'x');
      expect(OngoingCallService.instance.callActive.value, isTrue);
      await OngoingCallService.instance.stopCall('c1');
      expect(OngoingCallService.instance.callActive.value, isFalse);
      OngoingCallService.instance.callActive.removeListener(listener);
      expect(seen, <bool>[true, false]);
    });

    test('ending a different call id leaves the current call active', () async {
      await OngoingCallService.instance
          .startCall(callId: 'c2', callType: 'video', name: 'x');
      await OngoingCallService.instance.stopCall('other');
      expect(OngoingCallService.instance.callActive.value, isTrue);
    });
  });
}
