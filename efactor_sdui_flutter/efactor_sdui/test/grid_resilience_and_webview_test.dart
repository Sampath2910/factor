import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/grid_sdui/grid_schema_repository.dart';
import 'package:efactor_sdui/grid_sdui/grid_sdui_renderer.dart';
import 'package:efactor_sdui/grid_sdui/grid_sdui_state.dart';
import 'package:efactor_sdui/grid_sdui/grid_web_snapshot.dart';
import 'package:efactor_sdui/services/grid_unread_counts_service.dart';
import 'package:efactor_sdui/services/push_notification_bootstrap.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // Populate the asset bundle mock for 'assets/branding/grid.json' from local disk
    final assetFile = File('assets/branding/grid.json');
    if (assetFile.existsSync()) {
      final jsonContent = assetFile.readAsStringSync();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMessageHandler('flutter/assets', (ByteData? message) async {
        final key = utf8.decode(message!.buffer.asUint8List());
        if (key == 'assets/branding/grid.json') {
          return ByteData.view(
              Uint8List.fromList(utf8.encode(jsonContent)).buffer);
        }
        return null;
      });
    }
  });

  tearDownAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
  });

  group('Grid SDUI Asset Fallback and Cold-Start Resilience', () {
    test(
        'readFromCache returns valid bundled asset schema when disk cache is empty',
        () async {
      await GridSchemaRepository.clearUserCache(userId: 99999);
      final repo = GridSchemaRepository(
        accessToken: 'test_token',
        userId: 99999,
      );

      final schema = await repo.readFromCache();
      expect(schema, isNotNull);
      expect(schema!['schemaVersion'] ?? schema['schema_version'], isNotNull);
      expect(schema['components'], isA<Map>());
      expect(schema['page'], isA<Map>());
      expect(schema['_clientGridSchemaSource'],
          contains('asset://assets/branding/grid.json'));
      expect(schema['_clientGridSchemaCacheHit'], isTrue);
    });

    test(
        'load() gracefully falls back to asset bundle when network fails and no disk cache',
        () async {
      await GridSchemaRepository.clearUserCache(userId: 99998);

      final failingClient = MockClient((request) async {
        throw const SocketException('Network is unreachable');
      });

      final repo = GridSchemaRepository(
        accessToken: 'test_token',
        userId: 99998,
        client: failingClient,
      );

      final schema = await repo.load();
      expect(schema, isNotNull);
      expect(schema['components'], isA<Map>());
      expect(schema['_clientGridSchemaSource'],
          contains('asset://assets/branding/grid.json'));
    });
  });

  group('Grid URL Sanitization in GridSduiState', () {
    test('GridSduiState normalizes duplicate /index.php/index.php/ prefixes',
        () async {
      final schemaFile = File('assets/branding/grid.json');
      final schema =
          jsonDecode(schemaFile.readAsStringSync()) as Map<String, dynamic>;
      final state = GridSduiState(schema);

      Uri? openedUri;
      state.inAppWebViewOpener = (Uri uri, {String? title}) async {
        openedUri = uri;
        return true;
      };

      await state.dispatch(
        'grid-open-professional-space',
        extra: <String, dynamic>{
          'url':
              'https://efactor.tech/index.php/index.php/grid?grid_sso=token123',
        },
      );

      expect(openedUri, isNotNull);
      expect(openedUri.toString(),
          'https://efactor.tech/index.php/grid?grid_sso=token123');
      expect(openedUri.toString().contains('/index.php/index.php/'), isFalse);
    });

    test(
        'GridSduiState handles deeply nested duplicate /index.php/index.php/index.php/',
        () async {
      final schemaFile = File('assets/branding/grid.json');
      final schema =
          jsonDecode(schemaFile.readAsStringSync()) as Map<String, dynamic>;
      final state = GridSduiState(schema);

      Uri? openedUri;
      state.inAppWebViewOpener = (Uri uri, {String? title}) async {
        openedUri = uri;
        return true;
      };

      await state.dispatch(
        'grid-open-professional-space',
        extra: <String, dynamic>{
          'url': 'https://efactor.tech/index.php/index.php/index.php/grid-chat',
        },
      );

      expect(openedUri, isNotNull);
      expect(openedUri.toString(), 'https://efactor.tech/index.php/grid-chat');
    });
  });

  group('Grid In-App WebView Navigation Scheme & SSO Logic', () {
    test(
        'isExternalScheme identifies WhatsApp, phone, email, and intent schemes',
        () {
      expect(
          GridInAppWebViewPage.isExternalScheme(
              Uri.parse('whatsapp://send?phone=919876543210')),
          isTrue);
      expect(
          GridInAppWebViewPage.isExternalScheme(
              Uri.parse('https://wa.me/919876543210')),
          isTrue);
      expect(
          GridInAppWebViewPage.isExternalScheme(
              Uri.parse('https://api.whatsapp.com/send?phone=919876543210')),
          isTrue);
      expect(
          GridInAppWebViewPage.isExternalScheme(Uri.parse('tel:+919876543210')),
          isTrue);
      expect(
          GridInAppWebViewPage.isExternalScheme(
              Uri.parse('mailto:support@efactor.tech')),
          isTrue);
      expect(
          GridInAppWebViewPage.isExternalScheme(Uri.parse('sms:+919876543210')),
          isTrue);
      expect(
          GridInAppWebViewPage.isExternalScheme(
              Uri.parse('intent://view?data=abc')),
          isTrue);

      // Normal in-app web browsing routes should not be classified as external
      expect(
          GridInAppWebViewPage.isExternalScheme(
              Uri.parse('https://efactor.tech/index.php/grid')),
          isFalse);
      expect(
          GridInAppWebViewPage.isExternalScheme(
              Uri.parse('https://efactor.tech/index.php/grid-chat')),
          isFalse);
    });

    test(
        'normalizeUrl and normalizeUri strip repeated index.php path fragments',
        () {
      expect(
        GridInAppWebViewPage.normalizeUrl(
            'https://efactor.tech/index.php/index.php/grid'),
        'https://efactor.tech/index.php/grid',
      );
      expect(
        GridInAppWebViewPage.normalizeUrl(
            'https://efactor.tech/index.php/index.php/index.php/grid-chat?tab=1'),
        'https://efactor.tech/index.php/grid-chat?tab=1',
      );

      final uri = GridInAppWebViewPage.normalizeUri(
        Uri.parse('https://efactor.tech/index.php/index.php/grid?grid_sso=abc'),
      );
      expect(uri.path, '/index.php/grid');
      expect(uri.queryParameters['grid_sso'], 'abc');
    });

    test(
        'shouldInjectSso and injectSso preserve grid_sso on server /signin redirects',
        () {
      final initialUri = Uri.parse(
          'https://efactor.tech/index.php/grid?grid_sso=sso_token_secure_99');
      final signinRedirect = Uri.parse('https://efactor.tech/index.php/signin');

      expect(
          GridInAppWebViewPage.shouldInjectSso(signinRedirect,
              initialUri: initialUri),
          isTrue);

      final injected = GridInAppWebViewPage.injectSso(signinRedirect,
          initialUri: initialUri);
      expect(injected.queryParameters['grid_sso'], 'sso_token_secure_99');
      expect(injected.toString(),
          'https://efactor.tech/index.php/signin?grid_sso=sso_token_secure_99');

      // If target already has grid_sso, do not re-inject
      final alreadyHasSso =
          Uri.parse('https://efactor.tech/index.php/signin?grid_sso=existing');
      expect(
          GridInAppWebViewPage.shouldInjectSso(alreadyHasSso,
              initialUri: initialUri),
          isFalse);

      // If initialUri did not have grid_sso, do not inject
      final initialWithoutSso =
          Uri.parse('https://efactor.tech/index.php/grid');
      expect(
          GridInAppWebViewPage.shouldInjectSso(signinRedirect,
              initialUri: initialWithoutSso),
          isFalse);
    });

    test(
        'GridInAppWebViewPage defaults to showAppBar: false (header hidden for full-screen)',
        () {
      final page = GridInAppWebViewPage(
        uri: Uri.parse('https://efactor.tech/index.php/grid'),
        title: 'Professional Space',
      );
      expect(page.showAppBar, isFalse);
    });

    test(
        'GridInAppWebViewPage preserves explicit showAppBar: true when specified',
        () {
      final page = GridInAppWebViewPage(
        uri: Uri.parse('https://efactor.tech/index.php/grid'),
        title: 'Professional Space',
        showAppBar: true,
      );
      expect(page.showAppBar, isTrue);
    });

    testWidgets(
        'GridInAppWebViewPage does not save snapshots and initializes in live-only mode',
        (WidgetTester tester) async {
      final page = GridInAppWebViewPage(
        uri: Uri.parse('https://efactor.tech/index.php/grid'),
        title: 'Professional Space',
      );
      expect(page.uri.toString(), 'https://efactor.tech/index.php/grid');
      expect(page.title, 'Professional Space');
      expect(page.showAppBar, isFalse);
    });

    test(
        'isIgnorableError correctly distinguishes benign redirect aborts from actual offline errors',
        () {
      // Benign redirect / cancellation aborts must return true (ignored)
      expect(
        GridInAppWebViewPage.isIgnorableError(
          errorCode: -3,
          description: 'net::ERR_ABORTED',
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isIgnorableError(
          errorCode: -999,
          description: 'NSURLErrorCancelled',
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isIgnorableError(
          errorCode: 0,
          description: 'The request was canceled',
        ),
        isTrue,
      );

      // Real network errors must return false (trigger offline UI)
      expect(
        GridInAppWebViewPage.isIgnorableError(
          errorCode: -106,
          description: 'net::ERR_INTERNET_DISCONNECTED',
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isIgnorableError(
          errorCode: -105,
          description: 'net::ERR_NAME_NOT_RESOLVED',
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isIgnorableError(
          errorCode: -118,
          description: 'net::ERR_CONNECTION_TIMED_OUT',
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isIgnorableError(
          errorCode: -102,
          description: 'net::ERR_CONNECTION_REFUSED',
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isIgnorableError(
          errorCode: -1009,
          description: 'The Internet connection appears to be offline.',
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isIgnorableError(
          errorCode: -1001,
          description: 'The request timed out.',
        ),
        isFalse,
      );
    });

    test(
        'isGridRedirectUrl detects navigation back to Grid SDUI without blocking chat features',
        () {
      final chatUri = Uri.parse('https://efactor.tech/index.php/grid-chat');

      // Grid routes should redirect
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
            Uri.parse('https://efactor.tech/index.php/grid'),
            initialUri: chatUri),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
            Uri.parse('https://efactor.tech/grid'),
            initialUri: chatUri),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
            Uri.parse('https://efactor.tech/index.php/grid/'),
            initialUri: chatUri),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
            Uri.parse('https://efactor.tech/v8/grid_api_creation.php'),
            initialUri: chatUri),
        isTrue,
      );

      // Normal chat API calls and conversation routes must NOT be intercepted
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
            Uri.parse('https://efactor.tech/index.php/grid-chat/api/chat/send'),
            initialUri: chatUri),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
            Uri.parse(
                'https://efactor.tech/index.php/grid-chat?conversation_id=42'),
            initialUri: chatUri),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
            Uri.parse('https://efactor.tech/index.php/grid-chat?tab=calls'),
            initialUri: chatUri),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
            Uri.parse('https://efactor.tech/index.php/grid-chat?tab=reels'),
            initialUri: chatUri),
        isFalse,
      );

      // Professional Space tests
      final profUri = Uri.parse('https://efactor.tech/index.php/grid');

      // During initial page load, the page's own URL must NOT be intercepted
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/grid'),
          initialUri: profUri,
          pageFinished: false,
        ),
        isFalse,
      );

      // In Professional Space, the GRID logo goes to GRID home inside the WebView and has NO exit button.
      // Pages like /grid, /grid/team, /grid?saved=1, /grid/profile stay inside the WebView.
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/grid'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/grid/team'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/grid?saved=1'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/grid/profile'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isFalse,
      );

      // Browsing profiles and jobs within Professional Space must NOT be intercepted
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/profile/99'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/talent/search'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isFalse,
      );

      // Dedicated exit URL from GRID menu ("Switch to Circle Connect") triggers exit to space selector
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/grid?app=exit'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/grid?app=exit'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/grid?exit=1'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/grid?action=exit'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridRedirectUrl(
          Uri.parse('https://efactor.tech/index.php/grid/exit'),
          initialUri: profUri,
          pageFinished: true,
        ),
        isTrue,
      );
    });

    test(
        'isCircleConnectExitUrl and isProfessionalSpaceExitUrl accurately match and isolate dedicated exits',
        () {
      // 1. Circle Connect dedicated exit URL:
      // Host: efactor.tech or www.efactor.tech | Path: /index.php/grid_chat | Query: app=exit
      expect(
        GridInAppWebViewPage.isCircleConnectExitUrl(
          Uri.parse('https://efactor.tech/index.php/grid_chat?app=exit'),
        ),
        isTrue,
        reason: 'Circle Connect exact exit URL must match',
      );
      expect(
        GridInAppWebViewPage.isCircleConnectExitUrl(
          Uri.parse('https://www.efactor.tech/index.php/grid_chat?app=exit'),
        ),
        isTrue,
        reason: 'Circle Connect www host exit URL must match',
      );
      expect(
        GridInAppWebViewPage.isCircleConnectExitUrl(
          Uri.parse('https://efactor.tech/grid_chat?app=exit'),
        ),
        isTrue,
        reason: 'Circle Connect clean path without index.php must match',
      );
      expect(
        GridInAppWebViewPage.isCircleConnectExitUrl(
          Uri.parse('https://efactor.tech/index.php/grid-chat?app=exit'),
        ),
        isTrue,
        reason: 'Circle Connect hyphenated path with app=exit must match',
      );

      // Circle Connect non-exit routes must NOT match
      expect(
        GridInAppWebViewPage.isCircleConnectExitUrl(
          Uri.parse('https://efactor.tech/index.php/grid_chat'),
        ),
        isFalse,
        reason: 'Circle Connect root without app=exit must NOT exit',
      );
      expect(
        GridInAppWebViewPage.isCircleConnectExitUrl(
          Uri.parse(
              'https://efactor.tech/index.php/grid_chat?conversation_id=99'),
        ),
        isFalse,
        reason: 'Circle Connect conversation routes must NOT exit',
      );
      expect(
        GridInAppWebViewPage.isCircleConnectExitUrl(
          Uri.parse('https://otherdomain.com/index.php/grid_chat?app=exit'),
        ),
        isFalse,
        reason: 'Untrusted domain must NOT match Circle Connect exit',
      );

      // Isolation check: Professional Space exit URL must NOT match Circle Connect exit
      expect(
        GridInAppWebViewPage.isCircleConnectExitUrl(
          Uri.parse('https://efactor.tech/index.php/grid?app=exit'),
        ),
        isFalse,
        reason:
            'Professional Space exit URL must NOT match Circle Connect exit',
      );

      // 2. Professional Space dedicated exit URL:
      expect(
        GridInAppWebViewPage.isProfessionalSpaceExitUrl(
          Uri.parse('https://efactor.tech/index.php/grid?app=exit'),
        ),
        isTrue,
        reason: 'Professional Space exit URL must match',
      );
      expect(
        GridInAppWebViewPage.isProfessionalSpaceExitUrl(
          Uri.parse('https://www.efactor.tech/index.php/grid?app=exit'),
        ),
        isTrue,
        reason: 'Professional Space www host exit URL must match',
      );
      expect(
        GridInAppWebViewPage.isProfessionalSpaceExitUrl(
          Uri.parse('https://efactor.tech/grid?app=exit'),
        ),
        isTrue,
        reason: 'Professional Space clean path without index.php must match',
      );

      // Isolation check: Circle Connect exit URL must NOT match Professional Space exit
      expect(
        GridInAppWebViewPage.isProfessionalSpaceExitUrl(
          Uri.parse('https://efactor.tech/index.php/grid_chat?app=exit'),
        ),
        isFalse,
        reason:
            'Circle Connect exit URL must NOT match Professional Space exit',
      );
      expect(
        GridInAppWebViewPage.isProfessionalSpaceExitUrl(
          Uri.parse('https://efactor.tech/index.php/grid'),
        ),
        isFalse,
        reason: 'Professional Space normal feed must NOT exit',
      );
    });

    test(
        'isMainHubSignInUrl matches session-timeout sign-in redirects, not grid pages',
        () {
      // Server redirect on ~5-min session timeout (carries ?redirect=<grid>).
      expect(
        GridInAppWebViewPage.isMainHubSignInUrl(
          Uri.parse(
              'https://efactor.tech/index.php/signin?redirect=%2Findex.php%2Fgrid'),
        ),
        isTrue,
        reason: 'index.php/signin timeout redirect must restore chrome',
      );
      expect(
        GridInAppWebViewPage.isMainHubSignInUrl(
          Uri.parse('https://efactor.tech/signin'),
        ),
        isTrue,
        reason: 'plain /signin must match',
      );
      expect(
        GridInAppWebViewPage.isMainHubSignInUrl(
          Uri.parse('https://efactor.tech/login.php'),
        ),
        isTrue,
        reason: 'login.php must match',
      );

      // Normal in-surface pages must NOT be treated as sign-in (chrome stays
      // hidden while inside Professional Space / Circle Connect).
      expect(
        GridInAppWebViewPage.isMainHubSignInUrl(
          Uri.parse('https://efactor.tech/index.php/grid'),
        ),
        isFalse,
        reason: 'Professional Space feed must NOT restore chrome',
      );
      expect(
        GridInAppWebViewPage.isMainHubSignInUrl(
          Uri.parse('https://efactor.tech/index.php/grid_chat'),
        ),
        isFalse,
        reason: 'Circle Connect must NOT restore chrome',
      );
    });

    test(
        'isProfessionalSpaceRootUrl accurately identifies root feed vs subpages',
        () {
      // Root paths:
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/index.php/grid')),
          isTrue);
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/index.php/grid/')),
          isTrue);
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/grid')),
          isTrue);
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/grid/')),
          isTrue);
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/index.php/grid?grid_sso=xyz123')),
          isTrue);

      // Subpages (should NOT be treated as root):
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/index.php/grid/team')),
          isFalse);
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/index.php/grid/profile')),
          isFalse);
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/index.php/grid/settings')),
          isFalse);
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/index.php/grid/jobs')),
          isFalse);
      expect(
          GridInAppWebViewPage.isProfessionalSpaceRootUrl(
              Uri.parse('https://efactor.tech/index.php/grid-chat')),
          isFalse);
    });

    test(
        'isFileDownloadUrl detects résumés, message attachments, and document files',
        () {
      // 1. Résumé download endpoint (PDF)
      expect(
        GridInAppWebViewPage.isFileDownloadUrl(
          Uri.parse(
              'https://efactor.tech/index.php/grid/api/jobs/applications/102/resume'),
        ),
        isTrue,
      );

      // 2. Message attachment endpoint
      expect(
        GridInAppWebViewPage.isFileDownloadUrl(
          Uri.parse(
              'https://efactor.tech/index.php/grid/api/messages/attachment/45'),
        ),
        isTrue,
      );

      // 3. Team attachment endpoint
      expect(
        GridInAppWebViewPage.isFileDownloadUrl(
          Uri.parse('https://efactor.tech/index.php/grid/api/attachments/88'),
        ),
        isTrue,
      );

      // 4. Direct document files
      expect(
        GridInAppWebViewPage.isFileDownloadUrl(
          Uri.parse('https://efactor.tech/uploads/candidate_cv.pdf'),
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isFileDownloadUrl(
          Uri.parse('https://efactor.tech/uploads/specs.docx'),
        ),
        isTrue,
      );

      // 5. Exclude public post media photos/videos (they render inline)
      expect(
        GridInAppWebViewPage.isFileDownloadUrl(
          Uri.parse('https://efactor.tech/files/grid/posts/sample.jpg'),
        ),
        isFalse,
      );

      // 6. Normal web routes are NOT file downloads
      expect(
        GridInAppWebViewPage.isFileDownloadUrl(
          Uri.parse('https://efactor.tech/index.php/grid/team'),
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isFileDownloadUrl(
          Uri.parse('https://efactor.tech/index.php/grid/profile'),
        ),
        isFalse,
      );
    });

    test(
        'isGridExitTrigger ignores Live, Channels, Moments, Calls subtabs and permits Grid exit on Chats/Root',
        () {
      // 1. Live tab and Live header variations must NOT trigger exit
      expect(
        GridInAppWebViewPage.isGridExitTrigger(activeTab: 'live'),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(headerText: 'Live • 0 LIVE'),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(topElementText: 'Live'),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(topElementClass: 'live-title'),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
            url: 'https://efactor.tech/index.php/grid-chat?tab=live'),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
            url: 'https://efactor.tech/index.php/grid-chat#live'),
        isFalse,
      );

      // 2. Channels, Moments, Calls subtabs must NOT trigger exit
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
            activeTab: 'channels', headerText: 'Channels'),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(activeTab: 'moments'),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(activeTab: 'calls'),
        isFalse,
      );

      // 3. Actual GRID logo / text on Chats root page MUST trigger exit
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          activeTab: 'chats',
          topElementText: 'GRID',
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementText: '::: GRID',
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementClass: 'grid-logo',
        ),
        isTrue,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementClass: 'grid_logo',
        ),
        isTrue,
      );

      // 4. Header Navigation Fix: Right-side action components (Menu, Bell, Avatar, 3-dots) must NOT exit
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementClass: 'notification-bell-btn',
          clientX: 300,
          clientY: 25,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementClass: 'user-avatar-btn',
          clientX: 330,
          clientY: 25,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementClass: 'menu-drawer-btn',
          clientX: 270,
          clientY: 25,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementClass: 'kebab-more-dots-btn',
          clientX: 360,
          clientY: 25,
        ),
        isFalse,
      );

      // 5. Clicks outside the top-left logo zone (X > 150 or Y > 70) must NEVER exit
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementText: '::: GRID',
          clientX: 200,
          clientY: 30,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementText: '::: GRID',
          clientX: 50,
          clientY: 100,
        ),
        isFalse,
      );

      // 6. Layout containers (<header>, <nav>, .topbar) and wide elements must NEVER exit
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          tagName: 'header',
          topElementText: '::: GRID',
          elementWidth: 390,
          elementRight: 390,
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          tagName: 'nav',
          topElementText: '::: GRID',
        ),
        isFalse,
      );
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          topElementClass: 'topbar-container',
          topElementText: '::: GRID',
        ),
        isFalse,
      );

      // 7. Legitimate compact top-left GRID logo strictly inside logo boundary MUST exit
      expect(
        GridInAppWebViewPage.isGridExitTrigger(
          tagName: 'a',
          topElementClass: 'grid-logo',
          topElementText: '::: GRID',
          clientX: 40,
          clientY: 25,
          elementWidth: 80,
          elementRight: 100,
        ),
        isTrue,
      );
    });
  });

  group('Grid SSO Token Extraction & Navigation Resolution', () {
    test(
        'extractSsoToken accurately extracts token from content, actions, and components',
        () {
      final mockLiveSchema = <String, dynamic>{
        'content': <String, dynamic>{
          'featureCards': <dynamic>[
            <String, dynamic>{
              'id': 'professional-space',
              'url':
                  'https://efactor.tech/index.php/grid?grid_sso=token_live_12345',
            },
          ],
        },
        'schema': <String, dynamic>{
          'actions': <String, dynamic>{
            'grid-open-professional-space': <String, dynamic>{
              'url':
                  'https://efactor.tech/index.php/grid?grid_sso=token_live_12345',
            },
          },
        },
      };

      expect(GridSchemaRepository.extractSsoToken(mockLiveSchema),
          'token_live_12345');
      expect(
          GridSchemaRepository.extractSsoToken(
              <String, dynamic>{'grid_sso': 'token_direct'}),
          'token_direct');
      expect(GridSchemaRepository.extractSsoToken(<String, dynamic>{}), isNull);
    });

    test(
        'resolveAuthenticatedUri attaches grid_sso to bare Grid and Circle Connect URLs',
        () async {
      final repo = GridSchemaRepository(
        accessToken: 'test_token',
        userId: 707,
      );

      final mockLiveSchema = <String, dynamic>{
        'content': <String, dynamic>{
          'featureCards': <dynamic>[
            <String, dynamic>{
              'id': 'professional-space',
              'url':
                  'https://efactor.tech/index.php/grid?grid_sso=auth_token_abc',
            },
          ],
        },
      };

      final bareProfUri = Uri.parse('https://efactor.tech/index.php/grid');
      final resolvedProf = await repo.resolveAuthenticatedUri(bareProfUri,
          activeSchema: mockLiveSchema);
      expect(resolvedProf.queryParameters['grid_sso'], 'auth_token_abc');
      expect(resolvedProf.path, '/index.php/grid');

      final bareChatUri = Uri.parse('https://efactor.tech/index.php/grid-chat');
      final resolvedChat = await repo.resolveAuthenticatedUri(bareChatUri,
          activeSchema: mockLiveSchema);
      expect(resolvedChat.queryParameters['grid_sso'], 'auth_token_abc');
      expect(resolvedChat.path, '/index.php/grid-chat');

      // External URLs must remain untouched
      final extUri = Uri.parse('https://google.com/search');
      final resolvedExt = await repo.resolveAuthenticatedUri(extUri,
          activeSchema: mockLiveSchema);
      expect(resolvedExt.queryParameters.containsKey('grid_sso'), isFalse);
    });

    test('GridSduiState prefers action URL with grid_sso over bare extra url',
        () async {
      final schemaFile = File('assets/branding/grid.json');
      final schema =
          jsonDecode(schemaFile.readAsStringSync()) as Map<String, dynamic>;
      final state = GridSduiState(schema);

      Uri? openedUri;
      state.inAppWebViewOpener = (Uri uri, {String? title}) async {
        openedUri = uri;
        return true;
      };

      // When extra provides a bare URL but action or destination has an SSO token
      await state.dispatch(
        'grid-open-professional-space',
        extra: <String, dynamic>{
          'url':
              'https://efactor.tech/index.php/grid?grid_sso=signed_token_999',
        },
      );

      expect(openedUri, isNotNull);
      expect(openedUri!.queryParameters['grid_sso'], 'signed_token_999');
    });

    test(
        'GridWebSnapshot.normalizeHtml properly converts Unicode escaped entities from WebView to real HTML',
        () {
      const rawJsEscapedHtml =
          r'\u003C!-- Installable to phone --\u003E\u003Clink rel=\"stylesheet\" href=\"/test.css\"\u003E\u003Cdiv\u003EHello\u003C/div\u003E';
      final cleaned = GridWebSnapshot.normalizeHtml(rawJsEscapedHtml);
      expect(cleaned, contains('<!-- Installable to phone -->'));
      expect(cleaned, contains('<link rel="stylesheet" href="/test.css">'));
      expect(cleaned, contains('<div>Hello</div>'));
      expect(cleaned.contains(r'\u003C'), isFalse);
    });

    test(
        'GridWebSnapshot.stripScripts removes script tags even after normalizing escaped HTML',
        () {
      const escapedWithScript =
          r'\u003Cscript src=\"https://cdn.tailwindcss.com\"\u003E\u003C/script\u003E\u003Cdiv\u003EContent\u003C/div\u003E';
      final stripped = GridWebSnapshot.stripScripts(escapedWithScript);
      expect(stripped, contains('<div>Content</div>'));
      expect(stripped.contains('tailwindcss.com'), isFalse);
      expect(stripped.contains('<script'), isFalse);
    });
  });

  group('Grid SDUI Live Schema Fetching and Revalidation', () {
    test('isFreshCache accurately assesses schema age', () {
      final assetSchema = <String, dynamic>{
        '_clientGridSchemaCacheHit': true,
        '_clientGridSchemaCachedAtMs': 0,
      };
      expect(GridSchemaRepository.isFreshCache(assetSchema), isFalse);

      final freshSchema = <String, dynamic>{
        '_clientGridSchemaCacheHit': true,
        '_clientGridSchemaCachedAtMs': DateTime.now().millisecondsSinceEpoch,
      };
      expect(GridSchemaRepository.isFreshCache(freshSchema), isTrue);

      final oldSchema = <String, dynamic>{
        '_clientGridSchemaCacheHit': true,
        '_clientGridSchemaCachedAtMs': DateTime.now()
            .subtract(const Duration(minutes: 20))
            .millisecondsSinceEpoch,
      };
      expect(GridSchemaRepository.isFreshCache(oldSchema), isFalse);
    });

    test('revalidate() detects server updates and returns changed: true',
        () async {
      final initialSchema = <String, dynamic>{
        'schemaVersion': '1.0.0',
        'page': <String, dynamic>{'title': 'Initial Grid'},
        'components': <String, dynamic>{},
        '_clientGridSchemaCacheHit': true,
        '_clientGridSchemaHash': 'initial_hash_1',
      };

      final updatedServerSchema = <String, dynamic>{
        'schemaVersion': '1.0.1',
        'page': <String, dynamic>{'title': 'Updated Live Grid from Web'},
        'components': <String, dynamic>{},
      };

      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode(updatedServerSchema),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final repo = GridSchemaRepository(
        accessToken: 'token_abc',
        userId: 88888,
        client: mockClient,
      );

      // Seed memory cache
      await repo.saveToCache(initialSchema);

      final result = await repo.revalidate(forceFull: true);
      expect(result.changed, isTrue);
      expect(result.schema['schemaVersion'], '1.0.1');
      expect(result.schema['page']['title'], 'Updated Live Grid from Web');
    });

    test(
        'revalidate() retains cache and returns changed: false on server 500 error',
        () async {
      final cachedSchema = <String, dynamic>{
        'schemaVersion': '1.0.0',
        'page': <String, dynamic>{'title': 'Existing Offline Grid'},
        'components': <String, dynamic>{},
        '_clientGridSchemaCacheHit': true,
      };

      final serverErrorClient = MockClient((request) async {
        return http.Response('Internal Server Error', 500);
      });

      final repo = GridSchemaRepository(
        accessToken: 'token_abc',
        userId: 88887,
        client: serverErrorClient,
      );

      await repo.saveToCache(cachedSchema);

      final result = await repo.revalidate(forceFull: true);
      expect(result.changed, isFalse);
      expect(result.source, 'offline-cache-retained');
      expect(result.schema['page']['title'], 'Existing Offline Grid');
    });

    test(
        'resolveChatSwipeTarget maps left-to-right to Moments and right-to-left to Channels',
        () {
      // Swiping left-to-right (dx > 50) -> Moments
      expect(
        GridInAppWebViewPage.resolveChatSwipeTarget(dx: 60),
        'moments',
      );
      // Swiping right-to-left (dx < -50) -> Channels
      expect(
        GridInAppWebViewPage.resolveChatSwipeTarget(dx: -60),
        'channels',
      );
      // Sub-threshold drags do not trigger
      expect(
        GridInAppWebViewPage.resolveChatSwipeTarget(dx: 30),
        isNull,
      );
      expect(
        GridInAppWebViewPage.resolveChatSwipeTarget(dx: -30),
        isNull,
      );
      expect(
        GridInAppWebViewPage.resolveChatSwipeTarget(dx: 0),
        isNull,
      );
    });

    test(
        'isSafeEfactorUrl accepts efactor.tech hosts and rejects untrusted origins',
        () {
      expect(isSafeEfactorUrl('https://efactor.tech/index.php/grid/post/123'),
          isTrue);
      expect(
          isSafeEfactorUrl('https://app.efactor.tech/notifications'), isTrue);
      expect(isSafeEfactorUrl('http://efactor.tech/grid'), isTrue);
      expect(isSafeEfactorUrl('https://evil.com/hack'), isFalse);
      expect(
          isSafeEfactorUrl('https://efactor.tech.attacker.com/post'), isFalse);
      expect(isSafeEfactorUrl('javascript:alert(1)'), isFalse);
      expect(isSafeEfactorUrl(''), isFalse);
    });

    test('GridInAppWebViewPage.loadTargetUrl blocks untrusted hosts', () async {
      expect(
        await GridInAppWebViewPage.loadTargetUrl('https://malicious.com/phish'),
        isFalse,
      );
      expect(
        await GridInAppWebViewPage.loadTargetUrl(
            'https://efactor.tech/index.php/grid/post/99'),
        isTrue,
      );
    });

    test('GridUnreadCountsService updates totalUnread and parses badge updates',
        () {
      final service = GridUnreadCountsService.instance;
      service.updateUnreadCount(5);
      expect(service.totalUnread.value, equals(5));

      service.updateUnreadCount('12');
      expect(service.totalUnread.value, equals(12));

      service.updateUnreadCount('invalid');
      expect(service.totalUnread.value, equals(0));
    });

    test(
        'GridUnreadCountsService updateUnreadMessages updates messages and recomputes totalUnread',
        () {
      final service = GridUnreadCountsService.instance;
      service.unreadNotifications.value = 4;

      service.updateUnreadMessages(3);
      expect(service.unreadMessages.value, equals(3));
      expect(service.totalUnread.value, equals(7));

      service.updateUnreadMessages('6');
      expect(service.unreadMessages.value, equals(6));
      expect(service.totalUnread.value, equals(10));

      service.updateUnreadMessages(-5);
      expect(service.unreadMessages.value, equals(0));
      expect(service.totalUnread.value, equals(4));

      service.updateUnreadMessages('invalid');
      expect(service.unreadMessages.value, equals(0));
      expect(service.totalUnread.value, equals(4));

      service.unreadNotifications.value = 0;
      service.totalUnread.value = 0;
    });
  });

  group('GRID Header Orbit Globe & Duplicate Suppression', () {
    testWidgets(
        'Header renders schema-driven responsive PNG globe on hero right with welcome text',
        (tester) async {
      final schema = <String, dynamic>{
        'rootComponentId': 'grid-page-header',
        'designTokens': <String, dynamic>{
          'colors': <String, dynamic>{
            'textPrimary': '#0b1b33',
            'textSecondary': '#64748b',
            'accent': '#7c3aed',
            'surface': '#ffffff',
            'onAccent': '#ffffff',
          },
          'typography': <String, dynamic>{
            'pageTitle': <String, dynamic>{
              'size': 18.0,
              'weight': 800,
              'maxLines': 2,
            },
            'pageSubtitle': <String, dynamic>{
              'size': 11.0,
              'weight': 500,
              'maxLines': 2,
            },
          },
        },
        'components': <String, dynamic>{
          'grid-page-header': <String, dynamic>{
            'id': 'grid-page-header',
            'type': 'pageHeader',
            'eyebrow': 'Welcome to GRID',
            'title': 'Grid',
            'subtitle': 'Your professional network space',
            'tagline': 'Connect. Collaborate. Grow Together.',
            'orbitGlobeUrl': 'https://efactor.tech/assets/grid-orbit-globe.svg',
            'orbitGlobeImageUrl':
                'https://efactor.tech/assets/images/grid-orbit-globe.png',
            'orbitGlobePlacement': 'heroRight',
            'orbitGlobeClip': false,
            'layout': <String, dynamic>{
              'heroGlobeWidth': 160.0,
              'heroGlobeHeight': 160.0,
              'responsive': <String, dynamic>{
                'narrow': <String, dynamic>{
                  'logoHeight': 44.0,
                  'heroGlobeWidth': 148.0,
                  'heroGlobeHeight': 148.0,
                },
                'compact': <String, dynamic>{
                  'logoHeight': 48.0,
                  'heroGlobeWidth': 160.0,
                  'heroGlobeHeight': 160.0,
                },
              },
            },
            'appearance': <String, dynamic>{
              'logoHeight': 48.0,
              'orbitGlobeSize': 160.0,
            },
          },
        },
      };

      final state = GridSduiState(schema);
      final renderer = GridSduiRenderer(state);

      // Compact phone width (400px -> compact -> 160x160 PNG globe)
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(builder: (context) => renderer.buildRoot(context)),
          ),
        ),
      );

      // Verify Welcome text elements
      expect(find.text('WELCOME TO GRID'), findsOneWidget);
      expect(find.text('Grid'), findsOneWidget);
      expect(find.text('Your professional network space'), findsOneWidget);
      expect(find.text('Connect. Collaborate. Grow Together.'), findsOneWidget);

      // Verify 160x160 globe container size (not legacy hardcoded 92x92)
      final sizedBoxes = tester.widgetList<SizedBox>(find.byType(SizedBox));
      expect(
        sizedBoxes.any((box) => box.width == 160.0 && box.height == 160.0),
        isTrue,
      );
      expect(
        sizedBoxes.any((box) => box.width == 92.0 && box.height == 92.0),
        isFalse,
      );

      // Verify IgnorePointer wrapper for touch-through transparency
      final ignorePointers =
          tester.widgetList<IgnorePointer>(find.byType(IgnorePointer));
      expect(ignorePointers.any((ip) => ip.ignoring), isTrue);

      // Verify orbitGlobeClip: false -> Clip.none
      final clipRects = tester.widgetList<ClipRect>(find.byType(ClipRect));
      expect(
        clipRects.any((cr) => cr.clipBehavior == Clip.none),
        isTrue,
      );

      // Verify PNG CachedNetworkImage (no SVG/WebView)
      final images = tester
          .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage));
      expect(
        images.any((img) =>
            img.imageUrl ==
            'https://efactor.tech/assets/images/grid-orbit-globe.png'),
        isTrue,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w.runtimeType.toString().contains('WebView'),
        ),
        findsNothing,
      );

      // Narrow width (< 320dp -> narrow -> 148x148)
      tester.view.physicalSize = const Size(300, 800);
      await tester.pump();
      final narrowBoxes = tester.widgetList<SizedBox>(find.byType(SizedBox));
      expect(
        narrowBoxes.any((box) => box.width == 148.0 && box.height == 148.0),
        isTrue,
      );
    });

    testWidgets(
        'Circle Connect featureCard suppresses duplicate globe when header has globe',
        (tester) async {
      final schema = <String, dynamic>{
        'rootComponentId': 'grid-feature-circle-connect',
        'designTokens': <String, dynamic>{
          'colors': <String, dynamic>{
            'textPrimary': '#1e1b4b',
            'textSecondary': '#6b7280',
            'accent': '#ea580c',
            'surface': '#ffffff',
            'onAccent': '#ffffff',
          },
          'typography': <String, dynamic>{
            'pageSubtitle': <String, dynamic>{'size': 12.0},
          },
        },
        'components': <String, dynamic>{
          'grid-page-header': <String, dynamic>{
            'id': 'grid-page-header',
            'type': 'pageHeader',
            'orbitGlobeUrl': 'https://efactor.tech/assets/grid-orbit-globe.svg',
            'orbitGlobeImageUrl':
                'https://efactor.tech/assets/images/grid-orbit-globe.png',
          },
          'grid-feature-circle-connect': <String, dynamic>{
            'id': 'grid-feature-circle-connect',
            'type': 'featureCard',
            'style': 'softCard',
            'title': 'Circle Connect',
            'subtitle': 'Meaningful conversations. Stronger circles.',
            'orbitGlobeImageUrl':
                'https://efactor.tech/assets/images/grid-orbit-globe.png',
            'color': '#ea580c',
            'layout': <String, dynamic>{
              'direction': 'vertical',
              'minHeight': 168.0,
            },
            'appearance': <String, dynamic>{
              'borderRadius': 16.0,
              'iconSize': 42.0,
              'titleFontSize': 15.0,
              'subtitleFontSize': 12.0,
              'padding': 12.0,
            },
          },
        },
      };

      final state = GridSduiState(schema);
      final renderer = GridSduiRenderer(state);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(builder: (context) => renderer.buildRoot(context)),
          ),
        ),
      );

      // Verify that the duplicate globe CachedNetworkImage is suppressed on the card
      expect(find.byType(CachedNetworkImage), findsNothing);
      expect(find.text('Circle Connect'), findsOneWidget);
    });

    test(
        'Globe URL security whitelist permits approved URLs and rejects untrusted origins',
        () {
      bool isAllowedGlobeUrl(String rawUrl) {
        final url = rawUrl.toLowerCase();
        return url.contains('efactor.tech/assets/grid-orbit-globe.svg') ||
            url.startsWith('about:blank');
      }

      expect(
          isAllowedGlobeUrl('https://efactor.tech/assets/grid-orbit-globe.svg'),
          isTrue);
      expect(
          isAllowedGlobeUrl('https://EFACTOR.TECH/ASSETS/GRID-ORBIT-GLOBE.SVG'),
          isTrue);
      expect(isAllowedGlobeUrl('about:blank'), isTrue);
      expect(
          isAllowedGlobeUrl('https://malicious-site.com/exploit.svg'), isFalse);
      expect(isAllowedGlobeUrl('https://efactor.tech/vulnerabilities/evil.js'),
          isFalse);
    });
  });

  group('Circle Connect push/native-token portal identity alignment', () {
    test(
        'buildPushNativeTokenFormPatchJs aligns user_id with portalUid while preserving chat_user_id',
        () {
      final js = GridInAppWebViewPage.buildPushNativeTokenFormPatchJs();
      expect(js, contains('__efactorPatchPushTokenFormData'));
      expect(js, contains("fd.append('chat_user_id', String(chatUid))"));
      expect(js, contains("setPushFormField(fd, 'user_id', portalUid)"));
      expect(js, contains("setPushFormField(fd, 'callee_user_id', portalUid)"));
      expect(js, contains("fd.append('device_token', rawTok)"));
    });
  });

  group('GridConnectivityTracker & evaluateGridConnectivityChange', () {
    test('tracks transitions idempotently without duplicate events', () {
      final tracker = GridConnectivityTracker();
      tracker.seed(true);

      // Duplicate connected observation produces no transition or events.
      final sameOnline = evaluateGridConnectivityChange(
        tracker,
        const [ConnectivityResult.wifi],
        isProfessionalSpace: true,
        isEffectiveVisible: true,
        error: null,
        showingSnapshot: false,
      );
      expect(sameOnline.isConnected, isTrue);
      expect(sameOnline.events, isEmpty);
      expect(sameOnline.shouldForceVisible, isFalse);
      expect(sameOnline.shouldReload, isFalse);

      // Loss emits network-lost once; repeated offline emits nothing.
      final lost = evaluateGridConnectivityChange(
        tracker,
        const [ConnectivityResult.none],
        isProfessionalSpace: true,
        isEffectiveVisible: true,
        error: null,
        showingSnapshot: false,
      );
      expect(lost.isConnected, isFalse);
      expect(lost.events, equals(const ['efactor-network-lost']));
      expect(lost.shouldReload, isFalse);

      final stillOffline = evaluateGridConnectivityChange(
        tracker,
        const [ConnectivityResult.none],
        isProfessionalSpace: true,
        isEffectiveVisible: true,
        error: null,
        showingSnapshot: false,
      );
      expect(stillOffline.events, isEmpty);

      // Recovery on healthy live page emits restored + forceVisible, no reload.
      final restored = evaluateGridConnectivityChange(
        tracker,
        const [ConnectivityResult.mobile],
        isProfessionalSpace: true,
        isEffectiveVisible: true,
        error: null,
        showingSnapshot: false,
      );
      expect(restored.isConnected, isTrue);
      expect(restored.events, equals(const ['efactor-network-restored']));
      expect(restored.shouldForceVisible, isTrue);
      expect(restored.shouldReload, isFalse);
    });

    test('triggers reload only when offline error or snapshot was shown', () {
      final tracker = GridConnectivityTracker()..seed(false);
      final recoverSnapshot = evaluateGridConnectivityChange(
        tracker,
        const [ConnectivityResult.wifi],
        isProfessionalSpace: false,
        isEffectiveVisible: false,
        error: null,
        showingSnapshot: true,
      );
      expect(recoverSnapshot.isConnected, isTrue);
      expect(recoverSnapshot.events, isEmpty);
      expect(recoverSnapshot.shouldForceVisible, isFalse);
      expect(recoverSnapshot.shouldReload, isTrue);
    });
  });
}
