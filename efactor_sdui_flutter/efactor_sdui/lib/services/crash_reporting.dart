import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

/// Crash reporting (Firebase Crashlytics).
///
/// - Collection is on in release builds only, so debug / profile runs on the
///   team's phones don't fill the dashboard.
/// - Uncaught Flutter framework errors and uncaught async / platform errors
///   are recorded as fatal; native Android / iOS crashes are recorded by the
///   Crashlytics SDK itself.
/// - No user identifier is attached, so reports are not linked to a person
///   (matches the privacy manifest: crash data, not linked, no tracking).
///
/// Called from main() before runApp, so start-up crashes are caught too.
/// Any failure here (e.g. Firebase not configured) leaves the app running
/// without crash reporting.
class CrashReporting {
  CrashReporting._();

  /// Release builds only.
  static bool get collectionEnabled => kReleaseMode;

  static bool _installed = false;

  /// True once the error handlers are installed (Firebase started).
  static bool get isInstalled => _installed;

  static Future<void> init() async {
    if (kIsWeb || _installed) return;
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp().timeout(const Duration(seconds: 5));
      }
      final crashlytics = FirebaseCrashlytics.instance;
      await crashlytics.setCrashlyticsCollectionEnabled(collectionEnabled);

      final previousFlutterHandler = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        crashlytics.recordFlutterFatalError(details);
        previousFlutterHandler?.call(details);
      };
      PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
        crashlytics.recordError(error, stack, fatal: true);
        return true;
      };
      _installed = true;
    } catch (e) {
      // ignore: avoid_print
      if (kDebugMode) print('[CrashReporting] not started: $e');
    }
  }
}
