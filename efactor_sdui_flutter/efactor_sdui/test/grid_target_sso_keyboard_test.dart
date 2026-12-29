import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/shared_link_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final target = Uri.parse(
    'https://efactor.tech/index.php/grid/messaging?user=7&conversation_id=42',
  );

  tearDown(() {
    GridInAppWebViewPage.gridSsoResolverOverride = null;
    GridInAppWebViewPage.detachSession();
  });

  group('withGridSso (push tap / target URL sign-in)', () {
    test('adds grid_sso to the exact target and keeps its link details',
        () async {
      String? usedToken;
      int? usedUser;
      GridInAppWebViewPage.gridSsoResolverOverride =
          (uri, {required String accessToken, int? userId}) async {
        usedToken = accessToken;
        usedUser = userId;
        return uri.replace(queryParameters: <String, String>{
          ...uri.queryParameters,
          'grid_sso': 'SSO',
        });
      };

      final result = await GridInAppWebViewPage.withGridSso(
        target,
        accessToken: 'TOKEN',
        userId: 5,
      );

      expect(result.path, target.path);
      expect(result.queryParameters['user'], '7');
      expect(result.queryParameters['conversation_id'], '42');
      expect(result.queryParameters['grid_sso'], 'SSO');
      expect(usedToken, 'TOKEN');
      expect(usedUser, 5);
    });

    test('uses the signed-in session when the caller has no token', () async {
      String? usedToken;
      GridInAppWebViewPage.attachSession(accessToken: 'SESSION', userId: 9);
      GridInAppWebViewPage.gridSsoResolverOverride =
          (uri, {required String accessToken, int? userId}) async {
        usedToken = accessToken;
        return uri.replace(queryParameters: <String, String>{
          ...uri.queryParameters,
          'grid_sso': 'SSO',
        });
      };

      final result = await GridInAppWebViewPage.withGridSso(target);

      expect(usedToken, 'SESSION');
      expect(result.queryParameters['grid_sso'], 'SSO');
    });

    test('leaves a URL that already has grid_sso unchanged', () async {
      var called = false;
      GridInAppWebViewPage.gridSsoResolverOverride =
          (uri, {required String accessToken, int? userId}) async {
        called = true;
        return uri;
      };
      final withSso = target.replace(queryParameters: <String, String>{
        ...target.queryParameters,
        'grid_sso': 'EXISTING',
      });

      final result =
          await GridInAppWebViewPage.withGridSso(withSso, accessToken: 'T');

      expect(result, withSso);
      expect(called, isFalse);
    });

    test('without any signed-in token the URL is unchanged', () async {
      var called = false;
      GridInAppWebViewPage.gridSsoResolverOverride =
          (uri, {required String accessToken, int? userId}) async {
        called = true;
        return uri;
      };

      final result = await GridInAppWebViewPage.withGridSso(target);

      expect(result, target);
      expect(called, isFalse);
    });

    test('never uses an access_token query fallback', () async {
      GridInAppWebViewPage.gridSsoResolverOverride =
          (uri, {required String accessToken, int? userId}) async =>
              uri.replace(queryParameters: <String, String>{
                ...uri.queryParameters,
                'access_token': accessToken,
              });

      final result =
          await GridInAppWebViewPage.withGridSso(target, accessToken: 'T');

      expect(result, target);
      expect(result.queryParameters.containsKey('access_token'), isFalse);
    });

    test('a resolve error opens the target as is', () async {
      GridInAppWebViewPage.gridSsoResolverOverride =
          (uri, {required String accessToken, int? userId}) async =>
              throw StateError('offline');

      final result =
          await GridInAppWebViewPage.withGridSso(target, accessToken: 'T');

      expect(result, target);
    });
  });

  group('session for push taps', () {
    test('sign-in / sign-out through SharedLinkService sets and clears it',
        () {
      SharedLinkService.instance
          .attachSession(accessToken: ' TOKEN ', userId: 3);
      expect(GridInAppWebViewPage.sessionAccessTokenForTest, 'TOKEN');
      expect(GridInAppWebViewPage.sessionUserIdForTest, 3);

      SharedLinkService.instance.detachSession();
      expect(GridInAppWebViewPage.sessionAccessTokenForTest, isNull);
      expect(GridInAppWebViewPage.sessionUserIdForTest, isNull);
    });

    test('pages keep their existing behaviour unless asked', () {
      final page = GridInAppWebViewPage(uri: target);
      expect(page.authenticateTarget, isFalse);
    });
  });

  group('Professional Space keyboard', () {
    test('Android Professional Space resizes once; others keep default', () {
      expect(
        GridInAppWebViewPage.usesSettledKeyboardInset(
          isProfessionalSpace: true,
          isIOS: false,
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.usesSettledKeyboardInset(
          isProfessionalSpace: true,
          isIOS: true,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.usesSettledKeyboardInset(
          isProfessionalSpace: false,
          isIOS: false,
        ),
        isFalse,
      );
    });

    test('iOS keeps full height: only the system bottom padding', () {
      expect(
        GridInAppWebViewPage.professionalSpaceBottomInset(
          isIOS: true,
          settledKeyboardInset: 300,
          viewPaddingBottom: 34,
        ),
        34,
      );
    });

    test('Android uses the settled keyboard height, else the bottom padding',
        () {
      expect(
        GridInAppWebViewPage.professionalSpaceBottomInset(
          isIOS: false,
          settledKeyboardInset: 280,
          viewPaddingBottom: 24,
        ),
        280,
      );
      expect(
        GridInAppWebViewPage.professionalSpaceBottomInset(
          isIOS: false,
          settledKeyboardInset: 0,
          viewPaddingBottom: 24,
        ),
        24,
      );
    });
  });
}
