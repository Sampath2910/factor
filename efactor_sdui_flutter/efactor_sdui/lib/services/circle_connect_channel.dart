import 'package:flutter/services.dart';

import 'json_http.dart' show logDebug;

/// Single owner of native -> Dart calls on `tech.efactor/circle_connect`.
///
/// A MethodChannel keeps only ONE handler: a second `setMethodCallHandler`
/// on the same channel silently replaces the first. Two services used to each
/// install their own (push taps in PushNotificationBootstrap, audio routes in
/// OngoingCallService), so whichever ran last dropped the other's calls; on
/// iOS that discarded every warm notification tap (`openNotificationPayload`).
///
/// Services register per-method handlers here instead; the channel handler is
/// installed once and dispatches by method name, independent of init order.
/// Dart -> native calls (`invokeMethod`) are unaffected and may keep using
/// their own `MethodChannel` instances.
class CircleConnectChannel {
  CircleConnectChannel._();

  static const MethodChannel channel =
      MethodChannel('tech.efactor/circle_connect');

  static final Map<String, Future<dynamic> Function(MethodCall call)>
      _handlers = <String, Future<dynamic> Function(MethodCall call)>{};
  static bool _installed = false;

  /// Registers [handler] for native calls named [method]. Re-registering the
  /// same method replaces only that method's handler.
  static void register(
    String method,
    Future<dynamic> Function(MethodCall call) handler,
  ) {
    _handlers[method] = handler;
    _ensureInstalled();
  }

  static void _ensureInstalled() {
    if (_installed) return;
    _installed = true;
    channel.setMethodCallHandler((call) async {
      final handler = _handlers[call.method];
      if (handler == null) {
        logDebug('[CircleConnectChannel] no handler for ${call.method}');
        return null;
      }
      return handler(call);
    });
  }
}
