import 'dart:convert';

import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/subject_cutout_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final service = SubjectCutoutService.instance;
  // Tiny fake bytes: the native side is replaced in these tests.
  final inputBytes = Uint8List.fromList([1, 2, 3, 4]);
  final inputDataUrl = 'data:image/jpeg;base64,${base64Encode(inputBytes)}';

  tearDown(() {
    service.nativeOverride = null;
    service.supportedOverride = null;
  });

  group('SubjectCutoutService', () {
    test('returns a PNG data URL from the native result', () async {
      final png = Uint8List.fromList([9, 8, 7]);
      Uint8List? sent;
      int? sentMax;
      service.supportedOverride = true;
      service.nativeOverride = (bytes, maxDimension) async {
        sent = bytes;
        sentMax = maxDimension;
        return png;
      };
      final result = await service.removeBackground(inputDataUrl);
      expect(result, 'data:image/png;base64,${base64Encode(png)}');
      expect(sent, inputBytes);
      expect(sentMax, SubjectCutoutService.maxImageDimension);
    });

    test('null when native finds no subject', () async {
      service.supportedOverride = true;
      service.nativeOverride = (_, __) async => null;
      expect(await service.removeBackground(inputDataUrl), isNull);
    });

    test('null when native fails', () async {
      service.supportedOverride = true;
      service.nativeOverride = (_, __) async =>
          throw PlatformException(code: 'boom');
      expect(await service.removeBackground(inputDataUrl), isNull);
    });

    test('null when the native side is missing', () async {
      service.supportedOverride = true;
      service.nativeOverride = (_, __) async => throw MissingPluginException();
      expect(await service.removeBackground(inputDataUrl), isNull);
    });

    test('null on unsupported platforms without calling native', () async {
      var called = false;
      service.supportedOverride = false;
      service.nativeOverride = (_, __) async {
        called = true;
        return Uint8List.fromList([1]);
      };
      expect(await service.removeBackground(inputDataUrl), isNull);
      expect(called, isFalse);
    });

    test('rejects input that is not a base64 image data URL', () {
      expect(SubjectCutoutService.decodeImageDataUrl(''), isNull);
      expect(
          SubjectCutoutService.decodeImageDataUrl('https://x/y.png'), isNull);
      expect(
          SubjectCutoutService.decodeImageDataUrl('data:text/plain;base64,QQ=='),
          isNull);
      expect(SubjectCutoutService.decodeImageDataUrl('data:image/png,abc'),
          isNull);
      expect(
          SubjectCutoutService.decodeImageDataUrl('data:image/png;base64,***'),
          isNull);
      expect(SubjectCutoutService.decodeImageDataUrl(inputDataUrl), inputBytes);
    });
  });

  group('WebView bridge JS', () {
    test('defines the page function only when the page has none', () {
      final js = GridInAppWebViewPage.buildSubjectCutoutBridgeJs();
      expect(js, contains("typeof window.gridChatRemoveBackground !== 'function'"));
      expect(js, contains('window.gridChatRemoveBackground = function'));
      expect(js, contains('window.__gridChatResolveCutout = function'));
      expect(js, contains("action: 'removeBackground'"));
      expect(js, contains('CircleConnectPushBridge.postMessage'));
    });

    test('resolve JS escapes the id and result safely', () {
      final js = GridInAppWebViewPage.buildSubjectCutoutResolveJs(
          'cut_1"x', 'data:image/png;base64,AAA=');
      expect(js, contains(jsonEncode('cut_1"x')));
      expect(js, contains('"data:image/png;base64,AAA="'));
      expect(js, startsWith(
          'if (typeof window.__gridChatResolveCutout === "function")'));
    });

    test('resolve JS passes null when there is no cut-out', () {
      final js = GridInAppWebViewPage.buildSubjectCutoutResolveJs('cut_2', null);
      expect(js, contains('("cut_2", null)'));
    });
  });
}
