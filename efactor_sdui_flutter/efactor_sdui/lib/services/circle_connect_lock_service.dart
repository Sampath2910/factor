import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:biometric_storage/biometric_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';
import 'package:local_auth_darwin/local_auth_darwin.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Rejection reason sent back to the Circle Connect page
/// (`window.CircleConnectLock` contract).
class CircleConnectLockError implements Exception {
  const CircleConnectLockError(this.code);

  /// cancelled | failed | locked_out | unavailable
  final String code;

  static const cancelled = CircleConnectLockError('cancelled');
  static const failed = CircleConnectLockError('failed');
  static const lockedOut = CircleConnectLockError('locked_out');
  static const unavailable = CircleConnectLockError('unavailable');

  @override
  String toString() => 'CircleConnectLockError($code)';
}

/// The stored key exists but can no longer be read (for example the phone's
/// screen lock was removed and Android invalidated the Keystore key).
class CircleConnectKeyUnreadable implements Exception {
  const CircleConnectKeyUnreadable();
}

/// Phone side of the lock: system prompt and the protected key store.
/// Replaced in tests.
abstract class CircleConnectLockPlatform {
  /// True when reading the stored key shows the system prompt by itself
  /// (iOS Keychain with user presence). On Android the app shows the prompt
  /// first and the Keystore key opens only right after that unlock.
  bool get promptsOnRead;

  /// The phone has a screen lock (fingerprint, face, PIN, pattern, password).
  Future<bool> isDeviceSupported();

  /// A fingerprint or face is registered and usable.
  Future<bool> hasEnrolledBiometrics();

  /// Shows the system prompt. Throws [CircleConnectLockError].
  Future<void> authenticate({
    required String reason,
    required bool biometricOnly,
    String? cancelLabel,
  });

  /// Null when no key is stored. Throws [CircleConnectLockError] or
  /// [CircleConnectKeyUnreadable].
  Future<String?> readKey(String storageName, {required String title});

  Future<void> writeKey(
    String storageName,
    String value, {
    required String title,
  });

  Future<void> deleteKey(String storageName);
}

/// Native support for `window.CircleConnectLock` (Circle Connect App lock and
/// Locked chats).
///
/// - Locked chats: one random 32-byte key per account, protected by the
///   phone (Android Keystore key that needs user authentication, iOS
///   Keychain item with user presence, this device only). Given to the page
///   only after fingerprint, face or the phone passcode. Never written to
///   SharedPreferences, logs or the server.
/// - App lock: a yes/no fingerprint or face check, no passcode (the page's
///   own 6-digit PIN is the other way in).
/// - One prompt at a time.
class CircleConnectLockService {
  CircleConnectLockService._();

  static final CircleConnectLockService instance = CircleConnectLockService._();

  /// Fallback prompt texts from the Circle Connect spec, used only when the
  /// page does not send its own `title` / `cancelLabel`.
  static const String defaultKeyTitle = 'Unlock Locked chats';
  static const String defaultConfirmTitle = 'Unlock Circle Connect';
  static const String defaultUsePinLabel = 'Use PIN';

  /// Names of the stored key files (not the keys), so logout can delete them.
  static const String _storageNamesPrefKey = 'circle_connect_lock_storage_names';

  static const int _keyLength = 32;

  @visibleForTesting
  CircleConnectLockPlatform platform = _DefaultCircleConnectLockPlatform();

  bool _promptOpen = false;

  /// Storage file name for an account. Filename-safe and one per account.
  static String storageNameFor(String accountId) =>
      'cc_lock_${base64Url.encode(utf8.encode(accountId)).replaceAll('=', '')}';

  /// `{available, biometric[, reason]}`. Never shows a prompt.
  Future<Map<String, dynamic>> isAvailable() async {
    bool supported;
    try {
      supported = await platform.isDeviceSupported();
    } catch (_) {
      supported = false;
    }
    if (!supported) {
      return <String, dynamic>{
        'available': false,
        'biometric': false,
        'reason': 'no_screen_lock',
      };
    }
    bool biometric;
    try {
      biometric = await platform.hasEnrolledBiometrics();
    } catch (_) {
      biometric = false;
    }
    return <String, dynamic>{'available': true, 'biometric': biometric};
  }

  /// `{key, created}` after fingerprint, face or phone passcode.
  /// Throws [CircleConnectLockError].
  Future<Map<String, dynamic>> getKey(String accountId, {String? title}) async {
    final id = accountId.trim();
    if (id.isEmpty) throw CircleConnectLockError.failed;
    final reason = _text(title, defaultKeyTitle);
    if (!await _deviceSupported()) throw CircleConnectLockError.unavailable;

    return _withPrompt(() async {
      final name = storageNameFor(id);
      if (!platform.promptsOnRead) {
        await platform.authenticate(reason: reason, biometricOnly: false);
      }

      String? existing;
      try {
        existing = await platform.readKey(name, title: reason);
      } on CircleConnectKeyUnreadable {
        await _safeDelete(name);
        existing = null;
      }

      if (existing != null) {
        if (_isValidKey(existing)) {
          await _rememberStorageName(name);
          return <String, dynamic>{'key': existing, 'created': false};
        }
        await _safeDelete(name);
      }

      // No key yet. On iOS the read above did not prompt (nothing stored),
      // so the person is asked here; on Android they were asked already.
      if (platform.promptsOnRead) {
        await platform.authenticate(reason: reason, biometricOnly: false);
      }
      final key = _newKey();
      await platform.writeKey(name, key, title: reason);
      await _rememberStorageName(name);
      return <String, dynamic>{'key': key, 'created': true};
    });
  }

  /// Deletes this account's key, without a prompt.
  Future<Map<String, dynamic>> deleteKey(String accountId) async {
    final id = accountId.trim();
    if (id.isEmpty) throw CircleConnectLockError.failed;
    final name = storageNameFor(id);
    try {
      await platform.deleteKey(name);
    } catch (_) {
      throw CircleConnectLockError.failed;
    }
    await _forgetStorageName(name);
    return <String, dynamic>{'success': true};
  }

  /// App lock: `{success: true}` after fingerprint or face only.
  /// Throws [CircleConnectLockError]; "Use PIN" and closing are `cancelled`.
  Future<Map<String, dynamic>> confirm({
    String? title,
    String? cancelLabel,
  }) async {
    final reason = _text(title, defaultConfirmTitle);
    final usePin = _text(cancelLabel, defaultUsePinLabel);
    bool enrolled;
    try {
      enrolled = await platform.hasEnrolledBiometrics();
    } catch (_) {
      enrolled = false;
    }
    if (!enrolled) throw CircleConnectLockError.unavailable;

    return _withPrompt(() async {
      await platform.authenticate(
        reason: reason,
        biometricOnly: true,
        cancelLabel: usePin,
      );
      return <String, dynamic>{'success': true};
    });
  }

  /// Logout: delete every Locked chats key this app stored.
  Future<void> deleteAllKeysOnLogout() async {
    final prefs = await SharedPreferences.getInstance();
    final names = prefs.getStringList(_storageNamesPrefKey) ?? const <String>[];
    for (final name in names) {
      await _safeDelete(name);
    }
    await prefs.remove(_storageNamesPrefKey);
  }

  Future<Map<String, dynamic>> _withPrompt(
    Future<Map<String, dynamic>> Function() body,
  ) async {
    if (_promptOpen) throw CircleConnectLockError.failed;
    _promptOpen = true;
    try {
      return await body();
    } finally {
      _promptOpen = false;
    }
  }

  Future<bool> _deviceSupported() async {
    try {
      return await platform.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  Future<void> _safeDelete(String name) async {
    try {
      await platform.deleteKey(name);
    } catch (_) {}
  }

  Future<void> _rememberStorageName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    final names = prefs.getStringList(_storageNamesPrefKey) ?? <String>[];
    if (names.contains(name)) return;
    await prefs.setStringList(_storageNamesPrefKey, <String>[...names, name]);
  }

  Future<void> _forgetStorageName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    final names = prefs.getStringList(_storageNamesPrefKey);
    if (names == null || !names.contains(name)) return;
    await prefs.setStringList(
      _storageNamesPrefKey,
      names.where((n) => n != name).toList(),
    );
  }

  static String _text(String? value, String fallback) {
    final v = value?.trim() ?? '';
    return v.isEmpty ? fallback : v;
  }

  static bool _isValidKey(String value) {
    try {
      return base64Decode(value).length == _keyLength;
    } catch (_) {
      return false;
    }
  }

  static String _newKey() {
    final random = Random.secure();
    final bytes = List<int>.generate(_keyLength, (_) => random.nextInt(256));
    return base64Encode(bytes);
  }

  /// local_auth error -> page error code.
  @visibleForTesting
  static CircleConnectLockError mapLocalAuthError(LocalAuthExceptionCode code) {
    switch (code) {
      case LocalAuthExceptionCode.userCanceled:
      case LocalAuthExceptionCode.systemCanceled:
      case LocalAuthExceptionCode.userRequestedFallback:
      case LocalAuthExceptionCode.uiUnavailable:
        return CircleConnectLockError.cancelled;
      case LocalAuthExceptionCode.temporaryLockout:
      case LocalAuthExceptionCode.biometricLockout:
        return CircleConnectLockError.lockedOut;
      case LocalAuthExceptionCode.noCredentialsSet:
      case LocalAuthExceptionCode.noBiometricsEnrolled:
      case LocalAuthExceptionCode.noBiometricHardware:
      case LocalAuthExceptionCode.biometricHardwareTemporarilyUnavailable:
        return CircleConnectLockError.unavailable;
      case LocalAuthExceptionCode.authInProgress:
      case LocalAuthExceptionCode.timeout:
      case LocalAuthExceptionCode.deviceError:
      case LocalAuthExceptionCode.unknownError:
        return CircleConnectLockError.failed;
    }
  }

  /// biometric_storage auth error -> page error code.
  @visibleForTesting
  static CircleConnectLockError mapStorageAuthError(AuthExceptionCode code) {
    switch (code) {
      case AuthExceptionCode.userCanceled:
      case AuthExceptionCode.canceled:
        return CircleConnectLockError.cancelled;
      case AuthExceptionCode.timeout:
      case AuthExceptionCode.unknown:
      case AuthExceptionCode.linuxAppArmorDenied:
        return CircleConnectLockError.failed;
    }
  }
}

class _DefaultCircleConnectLockPlatform implements CircleConnectLockPlatform {
  final LocalAuthentication _auth = LocalAuthentication();

  /// Android: the Keystore key accepts reads for this many seconds after a
  /// successful fingerprint / face / passcode unlock. The app always shows
  /// its own prompt right before reading, so a read never happens without
  /// one. Needed so the phone passcode can be used (Android 11+).
  static const int _androidUnlockWindowSeconds = 10;

  @override
  bool get promptsOnRead => defaultTargetPlatform == TargetPlatform.iOS;

  @override
  Future<bool> isDeviceSupported() => _auth.isDeviceSupported();

  @override
  Future<bool> hasEnrolledBiometrics() async {
    if (!await _auth.canCheckBiometrics) return false;
    return (await _auth.getAvailableBiometrics()).isNotEmpty;
  }

  @override
  Future<void> authenticate({
    required String reason,
    required bool biometricOnly,
    String? cancelLabel,
  }) async {
    bool ok;
    try {
      ok = await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: biometricOnly,
        authMessages: <AuthMessages>[
          AndroidAuthMessages(signInTitle: reason, cancelButton: cancelLabel),
          // App lock: the fallback button is the page's own PIN.
          IOSAuthMessages(
            localizedFallbackTitle: biometricOnly ? cancelLabel : null,
          ),
        ],
      );
    } on LocalAuthException catch (e) {
      throw CircleConnectLockService.mapLocalAuthError(e.code);
    }
    if (!ok) throw CircleConnectLockError.failed;
  }

  Future<BiometricStorageFile> _storage(String name, String title) {
    return BiometricStorage().getStorage(
      name,
      options: StorageFileInitOptions(
        authenticationRequired: true,
        // iOS: -1 = prompt on every read (userPresence, this device only).
        // Android: time-bound key so the phone passcode is allowed.
        authenticationValidityDurationSeconds:
            defaultTargetPlatform == TargetPlatform.android
                ? _androidUnlockWindowSeconds
                : -1,
        androidBiometricOnly: false,
        darwinBiometricOnly: false,
      ),
      promptInfo: PromptInfo(
        androidPromptInfo: AndroidPromptInfo(title: title),
        iosPromptInfo: IosPromptInfo(saveTitle: title, accessTitle: title),
      ),
    );
  }

  @override
  Future<String?> readKey(String storageName, {required String title}) async {
    try {
      final file = await _storage(storageName, title);
      return await file.read();
    } on AuthException catch (e) {
      throw CircleConnectLockService.mapStorageAuthError(e.code);
    } catch (_) {
      throw const CircleConnectKeyUnreadable();
    }
  }

  @override
  Future<void> writeKey(
    String storageName,
    String value, {
    required String title,
  }) async {
    try {
      final file = await _storage(storageName, title);
      await file.write(value);
    } on AuthException catch (e) {
      throw CircleConnectLockService.mapStorageAuthError(e.code);
    } catch (_) {
      throw CircleConnectLockError.failed;
    }
  }

  @override
  Future<void> deleteKey(String storageName) async {
    final file = await _storage(storageName, CircleConnectLockService.defaultKeyTitle);
    await file.delete();
  }
}
