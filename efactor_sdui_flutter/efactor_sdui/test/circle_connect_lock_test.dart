import 'dart:async';
import 'dart:convert';

import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/circle_connect_lock_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Fake phone: system prompt + protected key store.
class _FakePlatform implements CircleConnectLockPlatform {
  _FakePlatform({this.promptsOnRead = false});

  @override
  final bool promptsOnRead;

  bool screenLock = true;
  bool biometrics = true;
  CircleConnectLockError? nextPromptError;
  Completer<void>? holdPrompt;
  final Set<String> unreadable = <String>{};

  final Map<String, String> store = <String, String>{};
  final List<Map<String, Object?>> prompts = <Map<String, Object?>>[];
  int reads = 0;

  @override
  Future<bool> isDeviceSupported() async => screenLock;

  @override
  Future<bool> hasEnrolledBiometrics() async => screenLock && biometrics;

  @override
  Future<void> authenticate({
    required String reason,
    required bool biometricOnly,
    String? cancelLabel,
  }) async {
    prompts.add(<String, Object?>{
      'reason': reason,
      'biometricOnly': biometricOnly,
      'cancelLabel': cancelLabel,
    });
    if (holdPrompt != null) await holdPrompt!.future;
    final error = nextPromptError;
    nextPromptError = null;
    if (error != null) throw error;
  }

  @override
  Future<String?> readKey(String storageName, {required String title}) async {
    reads++;
    if (unreadable.remove(storageName)) {
      throw const CircleConnectKeyUnreadable();
    }
    final value = store[storageName];
    // iOS Keychain prompts only when an item exists.
    if (promptsOnRead && value != null) {
      prompts.add(<String, Object?>{'reason': title, 'keychain': true});
      final error = nextPromptError;
      nextPromptError = null;
      if (error != null) throw error;
    }
    return value;
  }

  @override
  Future<void> writeKey(
    String storageName,
    String value, {
    required String title,
  }) async {
    store[storageName] = value;
  }

  @override
  Future<void> deleteKey(String storageName) async {
    store.remove(storageName);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final lock = CircleConnectLockService.instance;
  late _FakePlatform phone;

  void usePhone(_FakePlatform p) {
    phone = p;
    lock.platform = p;
  }

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    usePhone(_FakePlatform());
  });

  Future<String> errorCode(Future<Object?> f) async {
    try {
      await f;
    } on CircleConnectLockError catch (e) {
      return e.code;
    }
    fail('expected a CircleConnectLockError');
  }

  group('isAvailable', () {
    test('no screen lock', () async {
      phone.screenLock = false;
      expect(await lock.isAvailable(), <String, dynamic>{
        'available': false,
        'biometric': false,
        'reason': 'no_screen_lock',
      });
      expect(phone.prompts, isEmpty);
    });

    test('screen lock without fingerprint or face', () async {
      phone.biometrics = false;
      expect(await lock.isAvailable(),
          <String, dynamic>{'available': true, 'biometric': false});
    });

    test('fingerprint or face registered', () async {
      expect(await lock.isAvailable(),
          <String, dynamic>{'available': true, 'biometric': true});
      expect(phone.prompts, isEmpty);
    });
  });

  group('getKey (Android: app prompt, then Keystore read)', () {
    test('first call creates a 32-byte key, second returns the same', () async {
      final first = await lock.getKey('42');
      expect(first['created'], isTrue);
      expect(base64Decode(first['key'] as String).length, 32);

      final second = await lock.getKey('42');
      expect(second['created'], isFalse);
      expect(second['key'], first['key']);

      // Prompt every time, passcode allowed, spec title by default.
      expect(phone.prompts, hasLength(2));
      expect(phone.prompts.every((p) => p['biometricOnly'] == false), isTrue);
      expect(phone.prompts.first['reason'],
          CircleConnectLockService.defaultKeyTitle);
    });

    test('page title is used when sent', () async {
      await lock.getKey('42', title: 'Open your locked chats');
      expect(phone.prompts.single['reason'], 'Open your locked chats');
    });

    test('key is never written to SharedPreferences', () async {
      final key = (await lock.getKey('42'))['key'] as String;
      final prefs = await SharedPreferences.getInstance();
      for (final k in prefs.getKeys()) {
        expect(prefs.get(k).toString(), isNot(contains(key)));
      }
    });

    test('cancel, wrong finger, lockout: right code and no key', () async {
      for (final error in <CircleConnectLockError>[
        CircleConnectLockError.cancelled,
        CircleConnectLockError.failed,
        CircleConnectLockError.lockedOut,
      ]) {
        phone.nextPromptError = error;
        expect(await errorCode(lock.getKey('42')), error.code);
      }
      expect(phone.store, isEmpty);
      expect(phone.reads, 0);
    });

    test('no screen lock: unavailable, no prompt', () async {
      phone.screenLock = false;
      expect(await errorCode(lock.getKey('42')), 'unavailable');
      expect(phone.prompts, isEmpty);
    });

    test('one key per account', () async {
      final a = await lock.getKey('1');
      final b = await lock.getKey('2');
      expect(a['key'], isNot(b['key']));
      expect((await lock.getKey('1'))['key'], a['key']);
    });

    test('unreadable stored key: deleted and recreated (created true)',
        () async {
      final first = await lock.getKey('42');
      phone.unreadable.add(CircleConnectLockService.storageNameFor('42'));
      final again = await lock.getKey('42');
      expect(again['created'], isTrue);
      expect(again['key'], isNot(first['key']));
    });

    test('empty account id is rejected', () async {
      expect(await errorCode(lock.getKey('  ')), 'failed');
    });
  });

  group('getKey (iOS: Keychain prompts on read)', () {
    setUp(() => usePhone(_FakePlatform(promptsOnRead: true)));

    test('first call prompts, later calls prompt through the Keychain only',
        () async {
      final first = await lock.getKey('42');
      expect(first['created'], isTrue);
      expect(phone.prompts, hasLength(1));
      expect(phone.prompts.single['biometricOnly'], isFalse);

      final second = await lock.getKey('42');
      expect(second['key'], first['key']);
      expect(second['created'], isFalse);
      expect(phone.prompts, hasLength(2));
      expect(phone.prompts.last['keychain'], isTrue);
    });

    test('Keychain prompt cancelled: cancelled, key kept', () async {
      final first = await lock.getKey('42');
      phone.nextPromptError = CircleConnectLockError.cancelled;
      expect(await errorCode(lock.getKey('42')), 'cancelled');
      expect((await lock.getKey('42'))['key'], first['key']);
    });
  });

  group('deleteKey and logout', () {
    test('deleteKey removes it without a prompt; next getKey is new',
        () async {
      final first = await lock.getKey('42');
      final promptsBefore = phone.prompts.length;
      expect(await lock.deleteKey('42'), <String, dynamic>{'success': true});
      expect(phone.prompts.length, promptsBefore);
      final again = await lock.getKey('42');
      expect(again['created'], isTrue);
      expect(again['key'], isNot(first['key']));
    });

    test('logout deletes every stored key', () async {
      await lock.getKey('1');
      await lock.getKey('2');
      expect(phone.store, hasLength(2));
      await lock.deleteAllKeysOnLogout();
      expect(phone.store, isEmpty);
      expect((await lock.getKey('1'))['created'], isTrue);
    });
  });

  group('confirm (App lock)', () {
    test('fingerprint or face only, Use PIN button, spec title by default',
        () async {
      expect(await lock.confirm(), <String, dynamic>{'success': true});
      final p = phone.prompts.single;
      expect(p['biometricOnly'], isTrue);
      expect(p['reason'], CircleConnectLockService.defaultConfirmTitle);
      expect(p['cancelLabel'], CircleConnectLockService.defaultUsePinLabel);
    });

    test('page title and cancel label are used when sent', () async {
      await lock.confirm(title: 'Open app', cancelLabel: 'PIN');
      expect(phone.prompts.single['reason'], 'Open app');
      expect(phone.prompts.single['cancelLabel'], 'PIN');
    });

    test('no fingerprint or face registered: unavailable', () async {
      phone.biometrics = false;
      expect(await errorCode(lock.confirm()), 'unavailable');
      expect(phone.prompts, isEmpty);
    });

    test('Use PIN / wrong finger / lockout codes', () async {
      for (final error in <CircleConnectLockError>[
        CircleConnectLockError.cancelled,
        CircleConnectLockError.failed,
        CircleConnectLockError.lockedOut,
      ]) {
        phone.nextPromptError = error;
        expect(await errorCode(lock.confirm()), error.code);
      }
    });

    test('a second prompt while one is open is rejected with failed',
        () async {
      phone.holdPrompt = Completer<void>();
      final first = lock.confirm();
      await Future<void>.delayed(Duration.zero);
      expect(await errorCode(lock.confirm()), 'failed');
      expect(await errorCode(lock.getKey('42')), 'failed');
      phone.holdPrompt!.complete();
      expect(await first, <String, dynamic>{'success': true});
      phone.holdPrompt = null;
      expect(await lock.confirm(), <String, dynamic>{'success': true});
    });
  });

  group('error mapping', () {
    test('local_auth codes', () {
      String m(LocalAuthExceptionCode c) =>
          CircleConnectLockService.mapLocalAuthError(c).code;
      expect(m(LocalAuthExceptionCode.userCanceled), 'cancelled');
      expect(m(LocalAuthExceptionCode.userRequestedFallback), 'cancelled');
      expect(m(LocalAuthExceptionCode.systemCanceled), 'cancelled');
      expect(m(LocalAuthExceptionCode.biometricLockout), 'locked_out');
      expect(m(LocalAuthExceptionCode.temporaryLockout), 'locked_out');
      expect(m(LocalAuthExceptionCode.noBiometricsEnrolled), 'unavailable');
      expect(m(LocalAuthExceptionCode.noCredentialsSet), 'unavailable');
      expect(m(LocalAuthExceptionCode.authInProgress), 'failed');
      expect(m(LocalAuthExceptionCode.unknownError), 'failed');
    });
  });

  group('WebView bridge', () {
    const origin = 'https://efactor.tech';

    test('answers only our own pages and the offline shell', () {
      bool ok(String? url) => GridInAppWebViewPage.isCircleConnectLockUrlAllowed(
          url, appOrigin: origin);
      expect(ok('https://efactor.tech/index.php/grid-chat'), isTrue);
      expect(ok('https://www.efactor.tech/index.php/grid-chat'), isTrue);
      expect(ok(null), isTrue);
      expect(ok(''), isTrue);
      expect(ok('about:blank'), isTrue);
      expect(ok('https://example.com/'), isFalse);
      expect(ok('https://efactor.tech.evil.com/'), isFalse);
      expect(ok('https://notefactor.tech/'), isFalse);
      expect(ok('file:///sdcard/x.html'), isFalse);
    });

    test('page object: defined once, ready event, four functions', () {
      final js = GridInAppWebViewPage.buildCircleConnectLockJs();
      expect(js, contains('if (!window.CircleConnectLock)'));
      expect(js, contains("new Event('circleconnect-lock-ready')"));
      for (final name in <String>['isAvailable', 'getKey', 'deleteKey', 'confirm']) {
        expect(js, contains('$name: function'));
      }
      expect(js, contains('CircleConnectLockBridge.postMessage'));
    });

    test('resolve JS escapes values', () {
      final js = GridInAppWebViewPage.buildCircleConnectLockResolveJs(
          'lock_1"x', false, <String, dynamic>{'error': 'cancelled'});
      expect(js, contains(jsonEncode('lock_1"x')));
      expect(js, contains(', false, {"error":"cancelled"}'));
    });
  });
}
