import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:flutter_test/flutter_test.dart';

AndroidFilePickerKind kindFor(List<String> accept) =>
    GridInAppWebViewPage.androidPickerKindForAccept(accept);

void main() {
  group('Circle Connect Files page buttons', () {
    test('Browse documents (*/*) opens the file browser, not photos', () {
      expect(kindFor(['*/*']), AndroidFilePickerKind.any);
    });

    test('Choose from gallery (image/*,video/*) opens the photo picker', () {
      expect(kindFor(['image/*', 'video/*']), AndroidFilePickerKind.media);
      expect(kindFor(['image/*,video/*']), AndroidFilePickerKind.media);
      expect(kindFor(['image/*, video/*']), AndroidFilePickerKind.media);
    });

    test('Browse audio (audio/*) opens the audio picker', () {
      expect(kindFor(['audio/*']), AndroidFilePickerKind.audio);
      expect(kindFor(['audio/mpeg', 'AUDIO/WAV']), AndroidFilePickerKind.audio);
    });
  });

  group('other accept types', () {
    test('no accept type opens the file browser', () {
      expect(kindFor([]), AndroidFilePickerKind.any);
      expect(kindFor(['']), AndroidFilePickerKind.any);
      expect(kindFor([' ', ',']), AndroidFilePickerKind.any);
    });

    test('images only or videos only stay on the photo picker', () {
      expect(kindFor(['image/*']), AndroidFilePickerKind.media);
      expect(kindFor(['image/png', 'image/jpeg']), AndroidFilePickerKind.media);
      expect(kindFor(['video/*']), AndroidFilePickerKind.media);
    });

    test('documents and extensions open the file browser', () {
      expect(kindFor(['application/pdf']), AndroidFilePickerKind.any);
      expect(kindFor(['.pdf,.docx,.zip']), AndroidFilePickerKind.any);
    });

    test('media mixed with other types opens the file browser', () {
      expect(
          kindFor(['image/*', 'application/pdf']), AndroidFilePickerKind.any);
      expect(kindFor(['image/*', '*/*']), AndroidFilePickerKind.any);
      expect(kindFor(['audio/*', 'video/*']), AndroidFilePickerKind.any);
    });
  });
}
