import 'dart:async';

import 'package:flutter/foundation.dart';

import '../grid_sdui/grid_in_app_webview_page.dart';
import 'call_permission_helper.dart';
import 'json_http.dart';

/// Calls over the lock screen without unlocking (Android, like WhatsApp).
///
/// When a call is shown while the phone is locked, the app shows the call
/// screen on top of the lock screen and the phone stays locked underneath
/// (MainActivity.wakeAndUnlock no longer removes the lock). While this mode is
/// on:
/// - Back asks for the PIN / fingerprint first; cancelling keeps the call;
/// - when the call ends and the phone is still locked, the app goes back to
///   the lock screen (nothing of the app left visible);
/// - the Circle Connect page is told (`window.CircleConnectDeviceLocked`) so it
///   can hide its own way out of the call (Circle Connect team).
/// The mode ends as soon as the phone is unlocked (`deviceUnlocked`).
class LockedCallMode {
  LockedCallMode._();

  static final LockedCallMode instance = LockedCallMode._();

  bool _active = false;

  /// True while a call is shown over the locked phone.
  bool get active => _active;

  /// Test seams.
  @visibleForTesting
  Future<bool> Function()? isDeviceLockedOverride;
  @visibleForTesting
  Future<bool> Function()? requestUnlockOverride;
  @visibleForTesting
  Future<bool> Function()? finishOverLockScreenOverride;
  @visibleForTesting
  bool? isAndroidOverride;

  bool get _android =>
      isAndroidOverride ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  Future<bool> _isLocked() =>
      (isDeviceLockedOverride ?? CallPermissionHelper.isDeviceLocked)();

  /// A call is being shown: turn the mode on when the phone is locked.
  Future<void> enterIfLocked() async {
    if (!_android || _active) return;
    if (!await _isLocked()) return;
    _active = true;
    logDebug('[LOCKED_CALL] on: call shown over the locked phone');
    GridInAppWebViewPage.lockedBackGuard = _allowLeave;
    GridInAppWebViewPage.setDeviceLockedFlag(true);
  }

  /// The phone was unlocked: the app works normally again.
  void onUnlocked() {
    if (!_active) return;
    _active = false;
    logDebug('[LOCKED_CALL] off: phone unlocked');
    GridInAppWebViewPage.lockedBackGuard = null;
    GridInAppWebViewPage.setDeviceLockedFlag(false);
  }

  /// Back (or the page asking to leave the call): only after an unlock.
  Future<bool> _allowLeave() => requestUnlock();

  /// Shows the PIN / fingerprint prompt. True once the phone is unlocked.
  Future<bool> requestUnlock() async {
    if (!_active) return true;
    final ok = await (requestUnlockOverride ?? CallPermissionHelper.requestUnlock)();
    logDebug('[LOCKED_CALL] unlock ${ok ? 'done' : 'cancelled'}');
    if (ok) onUnlocked();
    return ok;
  }

  /// The call ended: if the phone is still locked, go back to the lock screen.
  Future<void> onCallEnded() async {
    if (!_active) return;
    if (await _isLocked()) {
      logDebug('[LOCKED_CALL] call ended while locked: back to the lock screen');
      await (finishOverLockScreenOverride ??
          CallPermissionHelper.finishCallOverLockScreen)();
    }
    onUnlocked();
  }

  @visibleForTesting
  void resetForTesting() {
    _active = false;
    GridInAppWebViewPage.lockedBackGuard = null;
    isDeviceLockedOverride = null;
    requestUnlockOverride = null;
    finishOverLockScreenOverride = null;
    isAndroidOverride = null;
  }
}
