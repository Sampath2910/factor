import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The app's version as the phone reports it, e.g. "1.0.0+5" (version name +
/// build number). Asked once from native and cached; '' if unknown.
class AppVersion {
  AppVersion._();

  static const MethodChannel _channel =
      MethodChannel('tech.efactor/circle_connect');

  static String? _cached;

  @visibleForTesting
  static set cachedForTesting(String? value) => _cached = value;

  static Future<String> get() async {
    final cached = _cached;
    if (cached != null) return cached;
    try {
      final value = await _channel.invokeMethod<String>('getAppVersion');
      _cached = value?.trim() ?? '';
    } catch (_) {
      _cached = '';
    }
    return _cached!;
  }
}
