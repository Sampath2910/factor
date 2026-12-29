import 'package:efactor_sdui/services/circle_connect_device_key_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _secureKey = 'efactor.circle_connect.device_key';
const _plainKey = 'efactor.circle_connect.device_key_unencrypted_cache';

void main() {
  late Map<String, String> secure;

  Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

  CircleConnectDeviceKeyStore store() =>
      CircleConnectDeviceKeyStore(storage: const FlutterSecureStorage());

  void start({
    Map<String, String> secureValues = const {},
    Map<String, Object> prefValues = const {},
  }) {
    secure = Map<String, String>.from(secureValues);
    FlutterSecureStorage.setMockInitialValues(secure);
    SharedPreferences.setMockInitialValues(Map<String, Object>.from(prefValues));
  }

  tearDown(() => CircleConnectDeviceKeyStore.plainKeyFallbackOverride = null);

  group('iOS (no plain copy)', () {
    setUp(() => CircleConnectDeviceKeyStore.plainKeyFallbackOverride = false);

    test('saving keeps the key only in secure storage', () async {
      start(prefValues: {_plainKey: 'old'});
      await store().setDeviceKey('new-key', 'install-1');
      expect(await const FlutterSecureStorage().read(key: _secureKey), 'new-key');
      expect((await prefs()).getString(_plainKey), isNull);
    });

    test('an old plain copy is removed when the secure key exists', () async {
      start(secureValues: {_secureKey: 'k1'}, prefValues: {_plainKey: 'k1'});
      expect(await store().getDeviceKey(), 'k1');
      expect((await prefs()).getString(_plainKey), isNull);
    });

    test('an old plain-only key is moved into secure storage, then removed',
        () async {
      start(prefValues: {_plainKey: 'only-plain'});
      expect(await store().getDeviceKey(), 'only-plain');
      expect(await const FlutterSecureStorage().read(key: _secureKey),
          'only-plain');
      expect((await prefs()).getString(_plainKey), isNull);
    });

    test('no key anywhere stays null', () async {
      start();
      expect(await store().getDeviceKey(), isNull);
    });
  });

  group('Android (plain copy kept for killed-app background actions)', () {
    setUp(() => CircleConnectDeviceKeyStore.plainKeyFallbackOverride = true);

    test('saving writes both copies, as before', () async {
      start();
      await store().setDeviceKey('a-key', 'install-1');
      expect(await const FlutterSecureStorage().read(key: _secureKey), 'a-key');
      expect((await prefs()).getString(_plainKey), 'a-key');
    });

    test('falls back to the plain copy when secure storage has none',
        () async {
      start(prefValues: {_plainKey: 'plain'});
      expect(await store().getDeviceKey(), 'plain');
      expect((await prefs()).getString(_plainKey), 'plain');
    });
  });
}
