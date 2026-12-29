import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// On-device subject cut-out (background removal) for the Grid Chat
/// (Circle Connect) "Create sticker" editor.
///
/// The web page calls `window.gridChatRemoveBackground(dataUrl)`; the Grid
/// WebView forwards it here. The photo is cut out on the phone itself:
/// - Android: Google ML Kit Subject Segmentation.
/// - iOS 17+: Apple Vision foreground instance mask.
///
/// Every failure (unsupported phone/OS, no subject found, model not ready,
/// bad input, timeout) returns `null`, so the web editor falls back to its
/// manual Eraser/Scissors tools exactly as before.
class SubjectCutoutService {
  SubjectCutoutService._();

  static final SubjectCutoutService instance = SubjectCutoutService._();

  /// Dart <-> native channel. Separate from the existing Circle Connect
  /// channel so no existing handler is touched.
  static const MethodChannel _channel =
      MethodChannel('tech.efactor/subject_cutout');

  /// Longest side the photo is shrunk to before cut-out. Protects memory on
  /// low-end phones; sticker output is far smaller than this anyway.
  static const int maxImageDimension = 1600;

  /// Matches the web editor's own wait (20 s) before it falls back to
  /// manual editing.
  static const Duration timeout = Duration(seconds: 20);

  /// Test seam: replaces the native call.
  @visibleForTesting
  Future<Uint8List?> Function(Uint8List bytes, int maxDimension)?
      nativeOverride;

  /// Test seam: forces platform support on/off.
  @visibleForTesting
  bool? supportedOverride;

  bool get _isSupportedPlatform {
    final forced = supportedOverride;
    if (forced != null) return forced;
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  /// Returns a transparent PNG data URL with only the subject, or `null`.
  Future<String?> removeBackground(String dataUrl) async {
    if (!_isSupportedPlatform) return null;
    final bytes = decodeImageDataUrl(dataUrl);
    if (bytes == null) return null;
    try {
      final call = nativeOverride != null
          ? nativeOverride!(bytes, maxImageDimension)
          : _channel.invokeMethod<Uint8List>('removeBackground', {
              'bytes': bytes,
              'maxDimension': maxImageDimension,
              'timeoutMs': timeout.inMilliseconds,
            });
      final png = await call.timeout(timeout);
      if (png == null || png.isEmpty) return null;
      return encodePngDataUrl(png);
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('[SubjectCutout] removeBackground failed: $e');
      return null;
    }
  }

  /// Decodes a `data:image/<type>;base64,<data>` URL. Returns `null` for
  /// anything that is not a base64 image data URL.
  static Uint8List? decodeImageDataUrl(String dataUrl) {
    final value = dataUrl.trim();
    if (!value.toLowerCase().startsWith('data:image/')) return null;
    final comma = value.indexOf(',');
    if (comma < 0) return null;
    final header = value.substring(0, comma).toLowerCase();
    if (!header.endsWith(';base64')) return null;
    try {
      final bytes = base64Decode(value.substring(comma + 1).trim());
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  static String encodePngDataUrl(Uint8List png) =>
      'data:image/png;base64,${base64Encode(png)}';
}
