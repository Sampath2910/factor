import 'package:efactor_sdui/services/google_link_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  tearDown(() => GoogleLinkService.testHttpClient = null);

  group('parseConnectionStatus', () {
    test('reads connection_status as the authority', () {
      expect(
        GoogleLinkService.parseConnectionStatus(
            '{"status":"success","connection_status":"NOT_LINKED"}'),
        GoogleLinkStatus.notLinked,
      );
      expect(
        GoogleLinkService.parseConnectionStatus(
            '{"connection_status":"CONNECTED"}'),
        GoogleLinkStatus.connected,
      );
      expect(
        GoogleLinkService.parseConnectionStatus(
            '{"connection_status":"RELINK_REQUIRED"}'),
        GoogleLinkStatus.relinkRequired,
      );
    });

    test('falls back to google_linked only when connection_status absent', () {
      expect(
        GoogleLinkService.parseConnectionStatus('{"google_linked":true}'),
        GoogleLinkStatus.connected,
      );
      expect(
        GoogleLinkService.parseConnectionStatus('{"google_linked":false}'),
        GoogleLinkStatus.notLinked,
      );
    });

    test('malformed JSON returns null (caller treats as transient)', () {
      expect(GoogleLinkService.parseConnectionStatus('not json'), isNull);
    });
  });

  group('fetchStatus', () {
    test('sends the token RAW (no Bearer prefix)', () async {
      String? sentAuth;
      GoogleLinkService.testHttpClient = MockClient((req) async {
        sentAuth = req.headers['Authorization'];
        return http.Response('{"connection_status":"CONNECTED"}', 200);
      });
      final r = await GoogleLinkService.instance.fetchStatus(token: 'TOK123');
      expect(sentAuth, 'TOK123');
      expect(r.status, GoogleLinkStatus.connected);
      expect(r.transientError, isFalse);
      expect(r.authExpired, isFalse);
    });

    test('401 → authExpired (keep last-known, never not-linked)', () async {
      GoogleLinkService.testHttpClient =
          MockClient((req) async => http.Response('', 401));
      final r = await GoogleLinkService.instance.fetchStatus(token: 't');
      expect(r.authExpired, isTrue);
      expect(r.transientError, isFalse);
    });

    test('405, 500, malformed and network error are all transient', () async {
      GoogleLinkService.testHttpClient =
          MockClient((req) async => http.Response('', 405));
      expect((await GoogleLinkService.instance.fetchStatus(token: 't'))
          .transientError, isTrue);

      GoogleLinkService.testHttpClient =
          MockClient((req) async => http.Response('oops', 500));
      expect((await GoogleLinkService.instance.fetchStatus(token: 't'))
          .transientError, isTrue);

      GoogleLinkService.testHttpClient =
          MockClient((req) async => http.Response('<<<not json', 200));
      expect((await GoogleLinkService.instance.fetchStatus(token: 't'))
          .transientError, isTrue);

      GoogleLinkService.testHttpClient =
          MockClient((req) async => throw Exception('network down'));
      expect((await GoogleLinkService.instance.fetchStatus(token: 't'))
          .transientError, isTrue);
    });
  });
}
