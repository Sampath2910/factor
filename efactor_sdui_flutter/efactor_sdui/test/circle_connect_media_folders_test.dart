import 'dart:io';

import 'package:efactor_sdui/grid_sdui/circle_connect_file_service.dart';
import 'package:efactor_sdui/grid_sdui/grid_media_cache_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// WhatsApp-style media folders for GRID (Professional Space) and Circle
// Connect (GRID Chat): Media/<Space> <Type>/.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('cc_media_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => temp.path,
    );
  });

  tearDown(() async {
    await GridMediaCacheService.instance.clearCache();
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('folder routing', () {
    String f(String url, {String? name, String? mime}) =>
        CircleConnectMediaFolders.folderFor(url, fileName: name, mimeType: mime);

    test('GRID by /grid/ or /files/grid/', () {
      expect(f('https://efactor.tech/uploads/grid/a.jpg'), 'GRID Images');
      expect(f('https://efactor.tech/files/grid/qr-card.png'), 'GRID Images');
      expect(f('https://efactor.tech/grid/v.mp4'), 'GRID Videos');
      expect(f('https://efactor.tech/grid/resume.pdf'), 'GRID Documents');
      expect(f('https://efactor.tech/grid/sheet.xlsx'), 'GRID Documents');
      expect(f('https://efactor.tech/grid/pack.zip'), 'GRID Documents');
      // GRID has no audio folder.
      expect(f('https://efactor.tech/grid/clip.mp3'), 'GRID Documents');
    });

    test('everything else is Circle Connect', () {
      expect(f('https://efactor.tech/index.php/grid-chat/a.jpg'),
          'Circle Connect Images');
      expect(f('https://cdn.test/x.mp4'), 'Circle Connect Videos');
      expect(f('https://cdn.test/x.m4a'), 'Circle Connect Audio');
      expect(f('https://cdn.test/x.docx'), 'Circle Connect Documents');
      expect(f('https://cdn.test/download?id=9'), 'Circle Connect Documents');
    });

    test('MIME type and file name win over the URL', () {
      expect(f('https://cdn.test/download?id=9', mime: 'image/png'),
          'Circle Connect Images');
      expect(f('https://efactor.tech/grid/file?id=1', name: 'intro.mp4'),
          'GRID Videos');
      expect(f('https://cdn.test/a.jpg', name: 'notes.pdf'),
          'Circle Connect Documents');
      // Query strings do not affect the GRID check or the extension.
      expect(f('https://cdn.test/a.png?ref=/grid/'), 'Circle Connect Images');
    });

    test('voice notes folder name', () {
      expect(CircleConnectMediaFolders.circleVoiceNotes,
          'Circle Connect Voice Notes');
      expect(CircleConnectMediaFolders.all, hasLength(8));
    });
  });

  group('media cache (getMedia)', () {
    final cache = GridMediaCacheService.instance;

    Future<T> withServer<T>(Future<T> Function() body,
        {String type = 'image/png'}) {
      return http.runWithClient(
        body,
        () => MockClient((_) async => http.Response.bytes(
              <int>[1, 2, 3, 4],
              200,
              headers: <String, String>{'content-type': type},
            )),
      );
    }

    test('downloads into Media/<Space> <Type>/ and serves it again',
        () async {
      const url = 'https://efactor.tech/files/grid/card.png';
      final path = await withServer(() => cache.getOrDownloadMedia(url));
      expect(path, isNot(url));
      expect(path.replaceAll('\\', '/'), contains('/Media/GRID Images/cache_'));
      expect(File(path).readAsBytesSync(), <int>[1, 2, 3, 4]);

      // Offline: found on disk, no network.
      final again = await http.runWithClient(
        () => cache.getOrDownloadMedia(url),
        () => MockClient((_) async => throw const SocketException('offline')),
      );
      expect(again, path);
    });

    test('type from Content-Type when the URL has no extension', () async {
      const url = 'https://cdn.test/media?id=42';
      final path = await withServer(() => cache.getOrDownloadMedia(url),
          type: 'video/mp4');
      expect(path.replaceAll('\\', '/'),
          contains('/Media/Circle Connect Videos/cache_'));
    });

    test('media cached by the previous version (efactor_media) is reused',
        () async {
      const url = 'https://cdn.test/old.jpg';
      // Same name the previous version wrote.
      final sanitized = url.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      final prefix = sanitized.substring(sanitized.length - 24);
      final name = '${prefix}_${url.hashCode.abs().toRadixString(16)}.jpg';
      final legacy = Directory('${temp.path}/efactor_media')
        ..createSync(recursive: true);
      File('${legacy.path}/$name').writeAsBytesSync(<int>[9]);

      final path = await http.runWithClient(
        () => cache.getOrDownloadMedia(url),
        () => MockClient((_) async => throw const SocketException('offline')),
      );
      expect(path, '${legacy.path}/$name');
    });

    test('voice notes go to Circle Connect Voice Notes', () async {
      final path = await cache.saveLocalMediaBytes(
        bytes: <int>[7, 7],
        extension: 'm4a',
        mediaId: 'abc',
      );
      expect(path.replaceAll('\\', '/'),
          endsWith('/Media/Circle Connect Voice Notes/local_abc.m4a'));
    });

    test('clearCache keeps user downloads in the same folders', () async {
      const url = 'https://cdn.test/pic.png';
      final cached = await withServer(() => cache.getOrDownloadMedia(url));
      final dir = File(cached).parent;
      final userDownload = File('${dir.path}/Holiday.png')
        ..writeAsBytesSync(<int>[5]);
      final voice = await cache.saveLocalMediaBytes(
          bytes: <int>[1], extension: 'm4a', mediaId: 'v1');

      expect(await cache.calculateCacheSizeBytes(), 4 + 1);
      await cache.clearCache();

      expect(File(cached).existsSync(), isFalse);
      expect(File(voice).existsSync(), isFalse);
      expect(userDownload.existsSync(), isTrue);
    });
  });

  group('CircleConnectFiles (non-Android host)', () {
    test('documents directory unchanged off Android', () async {
      final dir =
          await CircleConnectFileService.instance.getDocumentsDirectory();
      expect(dir.path, temp.path);
    });

    test('previously saved files are still found', () async {
      final docs =
          await CircleConnectFileService.instance.getDocumentsDirectory();
      File('${docs.path}/Report.pdf').writeAsBytesSync(<int>[1]);
      final result = await CircleConnectFileService.instance.getCachedFile(
        remoteUrl: 'https://cdn.test/Report.pdf',
        fileName: 'Report.pdf',
      );
      expect(result['isCached'], isTrue);
    });
  });
}
