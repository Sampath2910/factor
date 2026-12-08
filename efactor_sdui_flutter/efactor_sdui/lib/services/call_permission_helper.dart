import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Helper to request WhatsApp-like incoming call & floating banner permissions on Android.
class CallPermissionHelper {
  CallPermissionHelper._();

  static const MethodChannel _channel = MethodChannel('tech.efactor/circle_connect');
  static const String _prefPromptShown = 'has_seen_call_permission_prompt_v4';

  static bool get _isAndroid => isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);

  @visibleForTesting
  static bool? isAndroidOverride;

  /// Checks whether "Display over other apps" (System Alert Window) is granted on Android.
  static Future<bool> canDrawOverlays() async {
    if (!_isAndroid) return true;
    try {
      final res = await _channel.invokeMethod<bool>('canDrawOverlays');
      return res ?? false;
    } catch (e) {
      debugPrint('[CallPermissionHelper] canDrawOverlays error: $e');
      return false;
    }
  }

  /// Opens the Android Notification Channel Settings directly for incoming calls.
  /// On Vivo FuntouchOS, Samsung, and Xiaomi, this screen contains the
  /// "Floating notifications / Banner" and "Lock screen" toggle.
  static Future<bool> openCallNotificationChannelSettings({
    String channelId = 'calls',
  }) async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>(
        'openNotificationChannelSettings',
        {'channelId': channelId},
      );
      return res ?? false;
    } catch (e) {
      debugPrint('[CallPermissionHelper] openCallNotificationChannelSettings error: $e');
      return false;
    }
  }

  /// Opens the "Display over other apps" settings page for this app.
  static Future<bool> openOverlaySettings() async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('openOverlaySettings');
      return res ?? false;
    } catch (e) {
      debugPrint('[CallPermissionHelper] openOverlaySettings error: $e');
      return false;
    }
  }

  /// Checks whether full-screen incoming call notifications are allowed (Android 14+ / API 34+).
  static Future<bool> canUseFullScreenIntent() async {
    if (!_isAndroid) return true;
    try {
      final res = await _channel.invokeMethod<bool>('canUseFullScreenIntent');
      return res ?? true;
    } catch (e) {
      debugPrint('[CallPermissionHelper] canUseFullScreenIntent error: $e');
      return true;
    }
  }

  /// On Android 14+, opens the special "Full Screen Intent" settings page.
  static Future<bool> openFullScreenIntentSettings() async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('openFullScreenIntentSettings');
      return res ?? false;
    } catch (e) {
      debugPrint('[CallPermissionHelper] openFullScreenIntentSettings error: $e');
      return false;
    }
  }

  /// Checks whether app is exempt from battery optimizations (Doze mode whitelist).
  static Future<bool> isBatteryOptimizationIgnored() async {
    if (!_isAndroid) return true;
    try {
      final res =
          await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return res ?? false;
    } catch (e) {
      debugPrint('[CallPermissionHelper] isIgnoringBatteryOptimizations error: $e');
      return false;
    }
  }

  /// Triggers system battery optimization exemption dialog.
  static Future<bool> requestIgnoreBatteryOptimizations() async {
    if (!_isAndroid) return true;
    try {
      final res = await _channel
          .invokeMethod<bool>('requestIgnoreBatteryOptimizations');
      return res ?? false;
    } catch (e) {
      debugPrint('[CallPermissionHelper] requestIgnoreBatteryOptimizations error: $e');
      return false;
    }
  }

  /// Opens OEM specific Autostart settings (Vivo, Xiaomi, Oppo, Samsung, Huawei).
  static Future<bool> openAutostartSettings() async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('openAutostartSettings');
      return res ?? false;
    } catch (e) {
      debugPrint('[CallPermissionHelper] openAutostartSettings error: $e');
      return false;
    }
  }

  /// Gets device manufacturer lowercase.
  static Future<String> getDeviceManufacturer() async {
    if (!_isAndroid) return '';
    try {
      final res = await _channel.invokeMethod<String>('getDeviceManufacturer');
      return res ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Explicitly requests native activity to wake the screen and dismiss keyguard.
  static Future<void> wakeAndUnlock() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('wakeAndUnlock');
    } catch (_) {}
  }

  /// Checks if call-alert permissions are needed and surfaces a single
  /// non-blocking banner on Home. Tapping "Enable" runs only the in-app OS
  /// permission popups (notifications + battery exemption) and silently checks
  /// full-screen intent status without forcing the user through extra Settings lists.
  static Future<void> checkAndPromptIfNeeded(BuildContext context) async {
    if (!_isAndroid) return;

    final notifGranted = (await Permission.notification.status).isGranted;
    final isBatteryIgnored = await isBatteryOptimizationIgnored();
    final canFullScreen = await canUseFullScreenIntent();
    // Everything needed for background & lock-screen calls is already granted.
    if (notifGranted && isBatteryIgnored && canFullScreen) return;

    final prefs = await SharedPreferences.getInstance();
    // Respect a prior dismissal / prior visit: don't re-nag.
    if (prefs.getBool(_prefPromptShown) ?? false) return;

    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearMaterialBanners();
    messenger.showMaterialBanner(
      MaterialBanner(
        backgroundColor: const Color(0xFF0F172A),
        leading: const Icon(Icons.phone_in_talk, color: Color(0xFF38BDF8)),
        content: const Text(
          'Enable call alerts so incoming calls ring over your lock screen and '
          'in other apps.',
          style: TextStyle(color: Colors.white, fontSize: 13.5, height: 1.35),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () async {
              messenger.hideCurrentMaterialBanner();
              final p = await SharedPreferences.getInstance();
              await p.setBool(_prefPromptShown, true);
            },
            child: const Text('Not now',
                style: TextStyle(color: Color(0xFF64748B))),
          ),
          TextButton(
            onPressed: () async {
              messenger.hideCurrentMaterialBanner();
              final p = await SharedPreferences.getInstance();
              await p.setBool(_prefPromptShown, true);
              await runCallPermissionFlow(messenger);
            },
            child: const Text('Enable',
                style: TextStyle(
                    color: Color(0xFF38BDF8), fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  /// Runs the simple in-app call-alert permission flow:
  /// 1. Notifications runtime popup (if not already granted).
  /// 2. Battery background-run popup (awaited cleanly, if not already exempt).
  /// 3. Silent check for Android 14+ Full-Screen Intent; opens Settings ONLY
  ///    in the rare case where it is explicitly disabled.
  /// Never opens the 50-app Overlay list or generic App info fallback.
  static Future<void> runCallPermissionFlow(
    ScaffoldMessengerState messenger, {
    @visibleForTesting Future<bool> Function()? isNotifGranted,
    @visibleForTesting Future<void> Function()? requestNotif,
  }) async {
    if (!_isAndroid) return;

    final hasNotif = await (isNotifGranted?.call() ??
        Permission.notification.status.then((s) => s.isGranted));
    if (!hasNotif) {
      await (requestNotif?.call() ?? Permission.notification.request());
    }

    if (!await isBatteryOptimizationIgnored()) {
      await requestIgnoreBatteryOptimizations();
    }

    if (!await canUseFullScreenIntent()) {
      _showToast(
        messenger,
        'Allow Full-screen notifications so incoming calls wake your lock screen',
      );
      await openFullScreenIntentSettings();
      return;
    }

    _showToast(messenger, 'Call alerts enabled');
  }

  static void _showToast(ScaffoldMessengerState messenger, String msg) {
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
