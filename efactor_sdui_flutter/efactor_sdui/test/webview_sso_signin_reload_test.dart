import 'package:flutter_test/flutter_test.dart';
import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';

void main() {
  // A page opened without its own token (e.g. the Home "Drive" tab):
  // NAS/home -> server sends to /signin -> app reloads /signin with the login
  // token -> server creates the session but stays on /signin.
  final drive = Uri.parse('https://efactor.tech/index.php/NAS/home');
  final tokenSignIn = Uri.parse(
    'https://efactor.tech/index.php/signin'
    '?grid_sso=test-token&redirect_url=%2Findex.php%2FNAS%2Fhome',
  );

  group('Reload the asked-for page after token sign-in', () {
    test('token sign-in finished before the page loaded -> reload', () {
      expect(
        GridInAppWebViewPage.shouldReloadTargetAfterSsoSignIn(
          tokenSignIn,
          targetUri: drive,
          targetLoadedOnce: false,
        ),
        isTrue,
      );
    });

    test('page already loaded once (real sign-out later) -> no reload', () {
      expect(
        GridInAppWebViewPage.shouldReloadTargetAfterSsoSignIn(
          tokenSignIn,
          targetUri: drive,
          targetLoadedOnce: true,
        ),
        isFalse,
      );
    });

    test('plain sign-in page without the token -> no reload', () {
      expect(
        GridInAppWebViewPage.shouldReloadTargetAfterSsoSignIn(
          Uri.parse('https://efactor.tech/index.php/signin'),
          targetUri: drive,
          targetLoadedOnce: false,
        ),
        isFalse,
      );
    });

    test('the asked-for page is itself the sign-in page -> no reload', () {
      expect(
        GridInAppWebViewPage.shouldReloadTargetAfterSsoSignIn(
          tokenSignIn,
          targetUri: Uri.parse('https://efactor.tech/index.php/signin'),
          targetLoadedOnce: false,
        ),
        isFalse,
      );
    });

    test('a normal (non sign-in) page finishing -> no reload', () {
      expect(
        GridInAppWebViewPage.shouldReloadTargetAfterSsoSignIn(
          Uri.parse('https://efactor.tech/index.php/NAS/home?grid_sso=x'),
          targetUri: drive,
          targetLoadedOnce: false,
        ),
        isFalse,
      );
    });
  });
}
