import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'json_http.dart' show logDebug;

/// Off switch: build with `--dart-define=CC_LOCK=false` and the app never adds
/// `window.CircleConnectLock`, so the Circle Connect page works exactly as
/// before (PIN only).
const bool kCircleConnectLockEnabled =
    bool.fromEnvironment('CC_LOCK', defaultValue: true);

/// Rejection reason sent to the Circle Connect page.
class CircleConnectLockError implements Exception {
  const CircleConnectLockError._(this.code);

  /// cancelled | failed | locked_out | unavailable
  final String code;

  static const cancelled = CircleConnectLockError._('cancelled');
  static const failed = CircleConnectLockError._('failed');
  static const lockedOut = CircleConnectLockError._('locked_out');
  static const unavailable = CircleConnectLockError._('unavailable');

  static CircleConnectLockError fromCode(String? code) {
    switch (code) {
      case 'cancelled':
        return cancelled;
      case 'locked_out':
        return lockedOut;
      case 'unavailable':
        return unavailable;
      default:
        return failed;
    }
  }

  @override
  String toString() => 'CircleConnectLockError($code)';
}

/// The native side (`tech.efactor/cc_lock`). Replaced in tests.
abstract class CircleConnectLockPlatform {
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]);
}

class _ChannelPlatform implements CircleConnectLockPlatform {
  static const MethodChannel _channel = MethodChannel('tech.efactor/cc_lock');

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? arguments]) =>
      _channel.invokeMethod<Object?>(method, arguments);
}

/// `window.CircleConnectLock` for the Circle Connect page (contract confirmed
/// by the Circle Connect team, 31 Dec 2026):
/// - `isAvailable()` -> `{available, biometric[, reason]}`; `available` is
///   false while the phone has no screen lock.
/// - `getKey({accountId, title})` -> `{key, created}` after fingerprint, face
///   or the phone passcode. One 32-byte key per account. `created: true` when
///   a new key was made (first time, after logout, or when the screen lock
///   was removed and set again).
/// - `deleteKey({accountId})` -> `{success: true}`, no prompt.
/// - `confirm({title, cancelLabel})` -> `{success: true}` after fingerprint or
///   face only (App lock); "Use PIN" and closing reject with `cancelled`.
///
/// The prompt and the key store are native (Android Keystore / iOS
/// Keychain). The key only passes through here on its way to the page; it is
/// never logged or stored by Dart.
class CircleConnectLockService {
  CircleConnectLockService._();

  static final CircleConnectLockService instance = CircleConnectLockService._();

  static const String defaultKeyTitle = 'Unlock Locked chats';
  static const String defaultConfirmTitle = 'Unlock Circle Connect';
  static const String defaultUsePinLabel = 'Use PIN';

  static const int _keyLength = 32;

  @visibleForTesting
  CircleConnectLockPlatform platform = _ChannelPlatform();

  bool _promptOpen = false;

  /// True while a fingerprint / face / passcode prompt is open.
  bool get promptOpen => _promptOpen;

  /// Native storage name for an account (one per account, filename-safe).
  static String storageNameFor(String accountId) =>
      'cc_lock_${base64Url.encode(utf8.encode(accountId)).replaceAll('=', '')}';

  /// A new random value for one page load. Only the main page gets it, so a
  /// frame cannot send requests that the app answers.
  static String newPageToken() {
    final random = Random.secure();
    return List<String>.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<Map<String, dynamic>> isAvailable() async {
    try {
      final raw = await platform.invoke('isAvailable');
      if (raw is Map) {
        final available = raw['available'] == true;
        final result = <String, dynamic>{
          'available': available,
          'biometric': available && raw['biometric'] == true,
        };
        if (!available) {
          result['reason'] = raw['reason']?.toString() ?? 'no_screen_lock';
        }
        return result;
      }
    } catch (e) {
      logDebug('[CC_LOCK] isAvailable failed: ${e.runtimeType}');
    }
    return const <String, dynamic>{
      'available': false,
      'biometric': false,
      'reason': 'unavailable',
    };
  }

  /// Throws [CircleConnectLockError].
  Future<Map<String, dynamic>> getKey(String accountId, {String? title}) {
    final id = accountId.trim();
    if (id.isEmpty) return Future.error(CircleConnectLockError.failed);
    return _withPrompt(() async {
      final raw = await _call('getKey', <String, Object?>{
        'name': storageNameFor(id),
        'title': _text(title, defaultKeyTitle),
      });
      if (raw is! Map) throw CircleConnectLockError.failed;
      final key = raw['key'];
      if (key is! String || !_isValidKey(key)) {
        throw CircleConnectLockError.failed;
      }
      return <String, dynamic>{'key': key, 'created': raw['created'] == true};
    });
  }

  /// Throws [CircleConnectLockError].
  Future<Map<String, dynamic>> deleteKey(String accountId) async {
    final id = accountId.trim();
    if (id.isEmpty) throw CircleConnectLockError.failed;
    try {
      await _call('deleteKey', <String, Object?>{'name': storageNameFor(id)});
    } on CircleConnectLockError {
      throw CircleConnectLockError.failed;
    }
    return const <String, dynamic>{'success': true};
  }

  /// Throws [CircleConnectLockError].
  Future<Map<String, dynamic>> confirm({String? title, String? cancelLabel}) {
    return _withPrompt(() async {
      await _call('confirm', <String, Object?>{
        'title': _text(title, defaultConfirmTitle),
        'cancelLabel': _text(cancelLabel, defaultUsePinLabel),
      });
      return const <String, dynamic>{'success': true};
    });
  }

  /// Logout and new install: deletes every Locked chats key on this phone.
  Future<void> deleteAllKeys() async {
    try {
      await platform.invoke('deleteAll');
    } catch (e) {
      logDebug('[CC_LOCK] deleteAll failed: ${e.runtimeType}');
      rethrow;
    }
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

  Future<Object?> _call(String method, Map<String, Object?> arguments) async {
    try {
      return await platform.invoke(method, arguments);
    } on PlatformException catch (e) {
      throw CircleConnectLockError.fromCode(e.code);
    } on MissingPluginException {
      throw CircleConnectLockError.unavailable;
    } on CircleConnectLockError {
      rethrow;
    } catch (_) {
      throw CircleConnectLockError.failed;
    }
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
}
