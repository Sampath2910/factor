import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/app_version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('CircleConnectPush at document start: id (lowercase), version, getToken',
      () {
    final js = GridInAppWebViewPage.buildCircleConnectPushBootstrapJs(
      installationId: '3F2B8C1E-5A4D-4E6F-9B1A-2C3D4E5F6A7B',
      appVersion: '1.0.0+5',
      token: 'tok',
    );
    expect(js, contains('api.installationId="3f2b8c1e-5a4d-4e6f-9b1a-2c3d4e5f6a7b"'));
    expect(js, contains('api.appVersion="1.0.0+5"'));
    expect(js, contains('api.getToken=function()'));
    expect(js, contains('window.__efactor_fcm_token="tok"'));
    // Only on our site.
    expect(js, contains("location.hostname!=='efactor.tech'"));
  });

  test('app version is cached', () async {
    AppVersion.cachedForTesting = '2.0.0+9';
    expect(await AppVersion.get(), '2.0.0+9');
    AppVersion.cachedForTesting = null;
  });
}
