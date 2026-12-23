import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'circle_connect_file_service.dart';

/// Production-ready local media caching engine for Circle Connect & Professional Space.
///
/// Stores images, audio voice notes (.m4a), and video reel chunks directly on
/// the phone's physical flash storage so they play/display instantly with 0ms
/// latency even when the device is completely offline.
///
/// Storage (WhatsApp-style, see [CircleConnectMediaFolders]):
/// `Media/<Space> <Type>/cache_<name>` under
/// [CircleConnectFileService.getMediaRootDirectory]. Auto-cached folders get a
/// `.nomedia` marker so feed media stays out of the Android Gallery. Files
/// cached by earlier versions in `<AppDocuments>/efactor_media/` are still
/// found, counted and cleared.
class GridMediaCacheService {
  GridMediaCacheService._();
  static final GridMediaCacheService instance = GridMediaCacheService._();

  Directory? _mediaDir;
  final Map<String, String> _memoryUrlToPathIndex = <String, String>{};
  static const int maxCacheBytes = 500 * 1024 * 1024; // 500 MB disk budget (LRU)

  /// Prefix of files written by this cache, so cache maintenance never
  /// touches the user's own downloads that share the same `Media/` folders.
  static const String _cachePrefix = 'cache_';

  /// Prefix of locally recorded media (voice notes), as before.
  static const String _localPrefix = 'local_';

  CircleConnectFileService get _files => CircleConnectFileService.instance;

  /// Previous cache directory (`<AppDocuments>/efactor_media`). Kept so media
  /// cached by earlier versions is still served offline.
  Future<Directory> get mediaDirectory async {
    if (_mediaDir != null) return _mediaDir!;
    final appDir = await getApplicationDocumentsDirectory();
    final dir = Directory('${appDir.path}/efactor_media');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    _mediaDir = dir;
    return dir;
  }

  /// Previous cache directory without creating it.
  Future<Directory?> _legacyDirectory() async {
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final dir = Directory('${appDir.path}/efactor_media');
      return dir.existsSync() ? dir : null;
    } catch (_) {
      return null;
    }
  }

  /// Generates a safe file name based on the remote URL.
  String _hashUrl(String url) {
    final sanitized = url
        .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
    final prefix = sanitized.length > 24 ? sanitized.substring(sanitized.length - 24) : sanitized;
    final hash = url.hashCode.abs().toRadixString(16);
    final ext = _extractExtension(url);
    return '${prefix}_$hash.$ext';
  }

  String _cacheFileName(String url) => '$_cachePrefix${_hashUrl(url)}';

  String _extractExtension(String url) {
    try {
      final uri = Uri.parse(url);
      final path = uri.path;
      final dotIndex = path.lastIndexOf('.');
      if (dotIndex != -1 && dotIndex < path.length - 1) {
        final ext = path.substring(dotIndex + 1).toLowerCase();
        if (ext.length <= 4 && RegExp(r'^[a-z0-9]+$').hasMatch(ext)) {
          return ext;
        }
      }
    } catch (_) {}
    return 'dat';
  }

  /// Checks if a media URL is already cached locally on disk.
  Future<String?> getLocalMediaPath(String remoteUrl) async {
    final cleanUrl = remoteUrl.trim();
    if (cleanUrl.isEmpty) return null;

    if (_memoryUrlToPathIndex.containsKey(cleanUrl)) {
      final path = _memoryUrlToPathIndex[cleanUrl]!;
      if (File(path).existsSync()) {
        return path;
      }
    }

    // New `Media/<Space> <Type>/` folders: the expected folder first, then
    // the rest (the type may have come from the response Content-Type).
    try {
      final root = await _files.getMediaRootDirectory();
      final cacheName = _cacheFileName(cleanUrl);
      final expected = CircleConnectMediaFolders.folderFor(cleanUrl);
      for (final folder in <String>[
        expected,
        ...CircleConnectMediaFolders.all.where((f) => f != expected),
      ]) {
        final file = File('${root.path}/$folder/$cacheName');
        if (file.existsSync()) {
          _memoryUrlToPathIndex[cleanUrl] = file.path;
          return file.path;
        }
      }
    } catch (e) {
      debugPrint('[GridMediaCache] media folder lookup failed: $e');
    }

    // Previous location (`efactor_media/`).
    final legacy = await _legacyDirectory();
    if (legacy != null) {
      final file = File('${legacy.path}/${_hashUrl(cleanUrl)}');
      if (file.existsSync()) {
        _memoryUrlToPathIndex[cleanUrl] = file.path;
        return file.path;
      }
    }
    return null;
  }

  /// Retrieves the media file path: returns immediately if cached locally,
  /// or downloads and saves to disk in the background.
  Future<String> getOrDownloadMedia(String remoteUrl) async {
    final cached = await getLocalMediaPath(remoteUrl);
    if (cached != null) {
      return cached;
    }

    try {
      final client = http.Client();
      final response = await client
          .get(Uri.parse(remoteUrl))
          .timeout(const Duration(seconds: 25));

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final folder = CircleConnectMediaFolders.folderFor(
          remoteUrl,
          mimeType: response.headers['content-type'],
        );
        final dir = await _files.getMediaSubdirectory(folder, noMedia: true);
        final targetFile = File('${dir.path}/${_cacheFileName(remoteUrl)}');
        await targetFile.writeAsBytes(response.bodyBytes);
        _memoryUrlToPathIndex[remoteUrl] = targetFile.path;
        debugPrint('[GridMediaCache] Cached: $remoteUrl -> ${targetFile.path}');
        unawaited(_enforceLruCacheBudget());
        return targetFile.path;
      }
    } catch (e) {
      debugPrint('[GridMediaCache] Download failed for $remoteUrl: $e');
    }
    return remoteUrl; // Fallback to remote if offline & not cached yet
  }

  static const Set<String> _imageExtensions = <String>{
    'jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'heic', 'heif'
  };

  bool _isImageFile(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1) return false;
    return _imageExtensions.contains(path.substring(dot + 1).toLowerCase());
  }

  String _imageMimeFor(String path) {
    final dot = path.lastIndexOf('.');
    final ext = dot == -1 ? '' : path.substring(dot + 1).toLowerCase();
    switch (ext) {
      case 'png':
        return 'image/png';
      case 'gif':
        return 'image/gif';
      case 'webp':
        return 'image/webp';
      case 'bmp':
        return 'image/bmp';
      case 'heic':
      case 'heif':
        return 'image/heic';
      case 'jpg':
      case 'jpeg':
      default:
        return 'image/jpeg';
    }
  }

  /// Returns a URL string that GRID Chat can assign DIRECTLY to an
  /// `<img>/<video>/<audio>` `src` from the https://efactor.tech origin, matching
  /// the CircleConnectMedia.getMedia(remoteUrl) -> Promise<string|null> contract.
  ///
  /// iOS: WKWebView blocks raw filesystem / file:// URLs cross-origin from an
  /// https page, so cached IMAGES are returned as self-contained `data:` URLs
  /// that render without network. Non-image media (video/audio) cannot be served
  /// this way reliably (size + no byte-range seeking); until the native
  /// custom-scheme handler lands we return null so GRID Chat falls back to the
  /// remote URL (its documented behaviour).
  ///
  /// Android: unchanged — returns the on-disk path exactly as before.
  Future<String?> getRenderableMediaUrl(String remoteUrl) async {
    final clean = remoteUrl.trim();
    if (clean.isEmpty) return null;

    final path = await getOrDownloadMedia(clean);
    // getOrDownloadMedia returns the remote URL unchanged when caching failed.
    final bool cached = path != clean;

    if (!Platform.isIOS) {
      return path; // Android: preserve existing behaviour.
    }

    if (!cached) {
      // Nothing cached yet -> null lets GRID Chat use the remote URL online.
      return null;
    }

    if (_isImageFile(path)) {
      try {
        final bytes = await File(path).readAsBytes();
        return 'data:${_imageMimeFor(path)};base64,${base64Encode(bytes)}';
      } catch (e) {
        debugPrint('[GridMediaCache] iOS data-url encode failed: $e');
        return null;
      }
    }
    // Video/audio: pending native custom-scheme serving -> fall back to remote.
    return null;
  }

  /// Saves a freshly recorded voice note or captured camera image directly to
  /// local storage: `Media/<folder>/local_<id>.<ext>` (default folder: Circle
  /// Connect Voice Notes, the CircleConnectMedia.saveVoiceNote target).
  Future<String> saveLocalMediaBytes({
    required List<int> bytes,
    required String extension,
    String? mediaId,
    String folder = CircleConnectMediaFolders.circleVoiceNotes,
  }) async {
    final dir = await _files.getMediaSubdirectory(folder, noMedia: true);
    final id = mediaId ?? DateTime.now().millisecondsSinceEpoch.toString();
    final file = File('${dir.path}/$_localPrefix$id.$extension');
    await file.writeAsBytes(bytes);
    debugPrint('[GridMediaCache] Saved local media: ${file.path}');
    return file.path;
  }

  /// Files owned by this cache: `cache_*` in the media folders, `local_*`
  /// voice notes when [includeLocal], and everything in the previous
  /// `efactor_media/` folder. User downloads in the same folders are never
  /// included.
  Future<List<File>> _ownedFiles({required bool includeLocal}) async {
    final files = <File>[];
    try {
      final root = await _files.getMediaRootDirectory();
      for (final folder in CircleConnectMediaFolders.all) {
        final dir = Directory('${root.path}/$folder');
        if (!dir.existsSync()) continue;
        for (final f in dir.listSync().whereType<File>()) {
          final name = f.uri.pathSegments.last;
          if (name.startsWith(_cachePrefix) ||
              (includeLocal && name.startsWith(_localPrefix))) {
            files.add(f);
          }
        }
      }
    } catch (e) {
      debugPrint('[GridMediaCache] media folder scan failed: $e');
    }
    final legacy = await _legacyDirectory();
    if (legacy != null) {
      try {
        files.addAll(legacy.listSync().whereType<File>());
      } catch (_) {}
    }
    return files;
  }

  /// Automatically purges oldest files if the cache exceeds 500 MB (LRU Strategy).
  Future<void> _enforceLruCacheBudget() async {
    try {
      final entities = await _ownedFiles(includeLocal: false);

      int totalBytes = 0;
      for (final f in entities) {
        totalBytes += f.lengthSync();
      }

      if (totalBytes > maxCacheBytes) {
        // Sort files by last modified time ascending (oldest first)
        entities.sort(
          (a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()),
        );

        for (final f in entities) {
          if (totalBytes <= maxCacheBytes * 0.8) break; // Clear down to 80%
          final size = f.lengthSync();
          f.deleteSync();
          totalBytes -= size;
        }
      }
    } catch (e) {
      debugPrint('[GridMediaCache] LRU maintenance error: $e');
    }
  }

  /// Total disk usage of cached media in bytes.
  Future<int> calculateCacheSizeBytes() async {
    try {
      final files = await _ownedFiles(includeLocal: true);
      int total = 0;
      for (final f in files) {
        total += f.lengthSync();
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  /// Clears all cached media files from disk (cache files and local voice
  /// notes, as before). Downloaded documents are not touched.
  Future<void> clearCache() async {
    try {
      for (final f in await _ownedFiles(includeLocal: true)) {
        try {
          f.deleteSync();
        } catch (_) {}
      }
      final legacy = await _legacyDirectory();
      if (legacy != null && legacy.existsSync()) {
        legacy.deleteSync(recursive: true);
      }
      _mediaDir = null;
      _memoryUrlToPathIndex.clear();
    } catch (e) {
      debugPrint('[GridMediaCache] Clear cache error: $e');
    }
  }
}
