import 'dart:async';

import 'package:efactor_sdui/services/shared_link_service.dart';
import 'package:flutter_test/flutter_test.dart';

// The link values below are test data only; the service holds no domain or
// path list (the platform intent filter / associated domains decide that).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<Uri> links;
  late List<String> opened;
  late List<String> resolvedWithToken;
  final service = SharedLinkService.instance;

  setUp(() async {
    await service.resetForTest();
    links = StreamController<Uri>();
    opened = <String>[];
    resolvedWithToken = <String>[];
    service.linkStreamOverride = () => links.stream;
    service.resolverOverride = (uri, {required accessToken, userId}) async {
      resolvedWithToken.add(accessToken);
      // Same contract as GridSchemaRepository.resolveAuthenticatedUri:
      // keep path + query, add grid_sso.
      return uri.replace(queryParameters: <String, String>{
        ...uri.queryParameters,
        'grid_sso': 'sso-$userId',
      });
    };
    service.openerOverride = (url) async {
      opened.add(url);
      return true;
    };
    // Firebase already initialized (warm start) unless a test says otherwise.
    service.readyOverride = () async {};
    service.start();
  });

  tearDown(() async {
    await links.close();
    await service.resetForTest();
  });

  Future<void> settle() async {
    for (var i = 0; i < 3; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('link before sign-in waits, then opens with grid_sso', () async {
    links.add(Uri.parse('https://example.test/grid-chat/channels/12'));
    await settle();
    expect(opened, isEmpty);

    service.attachSession(accessToken: 'tok', userId: 7);
    await settle();
    await settle();
    expect(opened, hasLength(1));
    final uri = Uri.parse(opened.single);
    expect(uri.path, '/grid-chat/channels/12');
    expect(uri.queryParameters['grid_sso'], 'sso-7');
    expect(resolvedWithToken, ['tok']);
  });

  test('full path and query are kept', () async {
    service.attachSession(accessToken: 'tok', userId: 3);
    links.add(Uri.parse(
      'https://example.test/index.php/grid-chat/reels?reel=55&x=1',
    ));
    await settle();
    await settle();
    final uri = Uri.parse(opened.single);
    expect(uri.path, '/index.php/grid-chat/reels');
    expect(uri.queryParameters['reel'], '55');
    expect(uri.queryParameters['x'], '1');
    expect(uri.queryParameters['grid_sso'], 'sso-3');
  });

  test('custom schemes (e.g. OAuth callbacks) are ignored', () async {
    service.attachSession(accessToken: 'tok', userId: 1);
    links.add(Uri.parse('efactorapp://alexa?code=abc'));
    await settle();
    await settle();
    expect(opened, isEmpty);
  });

  test('the same link delivered twice in a row opens once', () async {
    service.attachSession(accessToken: 'tok', userId: 1);
    final link = Uri.parse('https://example.test/grid/company/acme');
    links
      ..add(link)
      ..add(link);
    await settle();
    await settle();
    await settle();
    expect(opened, hasLength(1));
  });

  test('after sign-out a link waits for the next sign-in', () async {
    service.attachSession(accessToken: 'tok', userId: 1);
    service.detachSession();
    links.add(Uri.parse('https://example.test/grid/jobs'));
    await settle();
    expect(opened, isEmpty);

    service.attachSession(accessToken: 'tok2', userId: 2);
    await settle();
    await settle();
    expect(opened, hasLength(1));
    expect(resolvedWithToken, ['tok2']);
  });

  test('if grid_sso cannot be resolved the link still opens', () async {
    service.resolverOverride = (uri, {required accessToken, userId}) async {
      throw StateError('offline');
    };
    service.attachSession(accessToken: 'tok', userId: 1);
    links.add(Uri.parse('https://example.test/grid-chat?invite=h1'));
    await settle();
    await settle();
    expect(opened, ['https://example.test/grid-chat?invite=h1']);
  });

  test('cold start: link waits for Firebase init before opening', () async {
    final firebaseReady = Completer<void>();
    service.readyOverride = () => firebaseReady.future;
    service.attachSession(accessToken: 'tok', userId: 765);
    links.add(Uri.parse('https://example.test/index.php/grid-chat/channels/28'));
    await settle();
    expect(opened, isEmpty, reason: 'must not open before Firebase is ready');

    firebaseReady.complete();
    await settle();
    expect(opened, hasLength(1));
    final uri = Uri.parse(opened.single);
    expect(uri.path, '/index.php/grid-chat/channels/28');
    expect(uri.queryParameters['grid_sso'], 'sso-765');
  });
}
