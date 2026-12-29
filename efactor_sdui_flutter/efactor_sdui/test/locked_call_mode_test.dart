import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/locked_call_mode.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final mode = LockedCallMode.instance;
  late bool locked;
  late List<String> events;

  setUp(() {
    mode.resetForTesting();
    locked = true;
    events = <String>[];
    mode.isAndroidOverride = true;
    mode.isDeviceLockedOverride = () async => locked;
    mode.requestUnlockOverride = () async {
      events.add('unlock prompt');
      return false;
    };
    mode.finishOverLockScreenOverride = () async {
      events.add('back to lock screen');
      return true;
    };
  });

  tearDown(mode.resetForTesting);

  group('call shown over the lock screen', () {
    test('locked phone: mode on, Back is guarded', () async {
      await mode.enterIfLocked();
      expect(mode.active, isTrue);
      expect(GridInAppWebViewPage.lockedBackGuard, isNotNull);
    });

    test('unlocked phone: nothing changes', () async {
      locked = false;
      await mode.enterIfLocked();
      expect(mode.active, isFalse);
      expect(GridInAppWebViewPage.lockedBackGuard, isNull);
    });

    test('never on iOS (CallKit handles the lock screen)', () async {
      mode.isAndroidOverride = false;
      await mode.enterIfLocked();
      expect(mode.active, isFalse);
    });
  });

  group('Back during a locked call', () {
    test('asks for the unlock; cancelled keeps the call', () async {
      await mode.enterIfLocked();
      final allowed = await GridInAppWebViewPage.lockedBackGuard!();
      expect(allowed, isFalse);
      expect(events, <String>['unlock prompt']);
      expect(mode.active, isTrue);
    });

    test('unlocked: leaves and the mode ends', () async {
      mode.requestUnlockOverride = () async => true;
      await mode.enterIfLocked();
      expect(await GridInAppWebViewPage.lockedBackGuard!(), isTrue);
      expect(mode.active, isFalse);
      expect(GridInAppWebViewPage.lockedBackGuard, isNull);
    });
  });

  group('call ends', () {
    test('still locked: back to the lock screen', () async {
      await mode.enterIfLocked();
      await mode.onCallEnded();
      expect(events, <String>['back to lock screen']);
      expect(mode.active, isFalse);
    });

    test('unlocked meanwhile: app stays as it is', () async {
      await mode.enterIfLocked();
      locked = false;
      await mode.onCallEnded();
      expect(events, isEmpty);
      expect(mode.active, isFalse);
    });

    test('no locked call: nothing happens', () async {
      await mode.onCallEnded();
      expect(events, isEmpty);
    });
  });

  test('phone unlocked (USER_PRESENT) ends the mode', () async {
    await mode.enterIfLocked();
    mode.onUnlocked();
    expect(mode.active, isFalse);
    expect(GridInAppWebViewPage.lockedBackGuard, isNull);
  });

  test('Circle Connect page flag script', () {
    expect(GridInAppWebViewPage.buildDeviceLockedJs(true),
        contains('window.CircleConnectDeviceLocked = true;'));
    expect(GridInAppWebViewPage.buildDeviceLockedJs(false),
        contains('detail: { locked: false }'));
  });
}
