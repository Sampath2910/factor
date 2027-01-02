import 'package:efactor_sdui/services/circle_connect_lock_service.dart';
import 'package:efactor_sdui/services/fresh_install_guard.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late int wipes;

  setUp(() {
    wipes = 0;
    FreshInstallGuard.wipeOverride = () async => wipes++;
  });

  tearDown(() => FreshInstallGuard.wipeOverride = null);

  test('new install (no preferences): old sign-in data is wiped once', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    expect(await FreshInstallGuard.run(), isTrue);
    expect(wipes, 1);
    // The next launch is a normal launch.
    expect(await FreshInstallGuard.run(), isFalse);
    expect(wipes, 1);
  });

  test('existing user updating (preferences, no marker): nothing is wiped',
      () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'cached_schema_auth': '{}',
    });
    expect(await FreshInstallGuard.run(), isFalse);
    expect(wipes, 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(FreshInstallGuard.markerKey), isTrue);
  });

  test('marker already set: nothing is wiped', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      FreshInstallGuard.markerKey: true,
    });
    expect(await FreshInstallGuard.run(), isFalse);
    expect(wipes, 0);
  });

  test('new install also deletes old Locked chats keys', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    FreshInstallGuard.wipeOverride = null;
    final calls = <String>[];
    CircleConnectLockService.instance.platform = _RecordingLock(calls);
    expect(await FreshInstallGuard.run(), isTrue);
    expect(calls, <String>['deleteAll']);
  });

  test('a failing wipe never blocks startup', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FreshInstallGuard.wipeOverride = () async => throw Exception('keychain');
    expect(await FreshInstallGuard.run(), isFalse);
  });
}

class _RecordingLock implements CircleConnectLockPlatform {
  _RecordingLock(this.calls);
  final List<String> calls;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) async {
    calls.add(method);
    return true;
  }
}
