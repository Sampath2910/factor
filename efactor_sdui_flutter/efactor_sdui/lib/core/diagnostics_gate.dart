import 'package:flutter/foundation.dart';

/// Developer diagnostics (the push / call and cloud WebSocket sheets) are
/// available in debug and profile builds only. Release builds never open
/// them: they prefill the signed-in token and ask for server keys, and the
/// push sheet's test send uses Google's retired legacy FCM API.
class DiagnosticsGate {
  DiagnosticsGate._();

  /// Test seam: forces the gate on or off.
  @visibleForTesting
  static bool? enabledOverride;

  static bool get enabled => enabledOverride ?? !kReleaseMode;
}
