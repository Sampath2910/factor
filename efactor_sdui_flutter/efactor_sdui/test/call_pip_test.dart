import 'package:efactor_sdui/services/call_pip.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(CallPip.resetForTesting);
  tearDown(CallPip.resetForTesting);

  group('native pipChanged', () {
    test('opened / closed updates inPip', () async {
      await CallPip.handleNativeCall(
          const MethodCall('pipChanged', <String, dynamic>{'inPip': true}));
      expect(CallPip.inPip.value, isTrue);
      await CallPip.handleNativeCall(
          const MethodCall('pipChanged', <String, dynamic>{'inPip': false}));
      expect(CallPip.inPip.value, isFalse);
    });

    test('missing or odd arguments count as closed', () async {
      CallPip.inPip.value = true;
      await CallPip.handleNativeCall(const MethodCall('pipChanged'));
      expect(CallPip.inPip.value, isFalse);
    });
  });

  group('leaveDuringCall', () {
    test('Android: asks native, true when the small window opened', () async {
      final calls = <String>[];
      CallPip.isAndroidOverride = true;
      CallPip.invokeOverride = (method) async {
        calls.add(method);
        return true;
      };
      expect(await CallPip.leaveDuringCall(), isTrue);
      expect(calls, <String>['leaveDuringCall']);
    });

    test('Android voice call: native sent the app to the background', () async {
      CallPip.isAndroidOverride = true;
      CallPip.invokeOverride = (method) async => false;
      expect(await CallPip.leaveDuringCall(), isFalse);
    });

    test('native error: no crash', () async {
      CallPip.isAndroidOverride = true;
      CallPip.invokeOverride = (method) async => throw PlatformException(code: 'x');
      expect(await CallPip.leaveDuringCall(), isFalse);
    });

    test('not Android: native is never asked', () async {
      final calls = <String>[];
      CallPip.isAndroidOverride = false;
      CallPip.invokeOverride = (method) async {
        calls.add(method);
        return true;
      };
      expect(await CallPip.leaveDuringCall(), isFalse);
      expect(calls, isEmpty);
    });
  });

  test('page event: exact name and field agreed with Circle Connect', () {
    final open = CallPip.pipChangedJs(true);
    expect(open, contains("new CustomEvent('circleConnectPipChanged',"));
    expect(open, contains('{detail:{inPip:true}}'));
    expect(CallPip.pipChangedJs(false), contains('{detail:{inPip:false}}'));
  });
}
