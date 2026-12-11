import 'dart:convert';

import 'package:efactor_sdui/iot_sdui/iot_sdui_state.dart';
import 'package:efactor_sdui/services/alexa_link_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  tearDown(() {
    AlexaLinkService.testHttpClient = null;
    AlexaLinkService.testAuthenticate = null;
  });

  group('AlexaLinkService.isLinkedCallback', () {
    test('accepts the exact success deep link', () {
      expect(AlexaLinkService.isLinkedCallback('efactorapp://alexa/linked'), isTrue);
      expect(
        AlexaLinkService.isLinkedCallback('efactorapp://alexa/linked?x=1'),
        isTrue,
      );
    });

    test('rejects the error deep link and extracts error message', () {
      expect(AlexaLinkService.isLinkedCallback('efactorapp://alexa/error'), isFalse);
      expect(
        AlexaLinkService.parseErrorCallbackMessage(
          'efactorapp://alexa/error?message=Link%20denied',
        ),
        'Link denied',
      );
    });

    test('rejects wrong scheme / host / path (spoof guard)', () {
      expect(AlexaLinkService.isLinkedCallback('https://alexa/linked'), isFalse);
      expect(AlexaLinkService.isLinkedCallback('efactorapp://evil/linked'), isFalse);
      expect(AlexaLinkService.isLinkedCallback('efactorapp://alexa/unlinked'), isFalse);
      expect(AlexaLinkService.isLinkedCallback('not a uri'), isFalse);
    });
  });

  group('AlexaLinkService.parseStatus', () {
    test('string status LINKED/UNLINKED and backend state shape', () {
      expect(
        AlexaLinkService.parseStatus('{"success":true,"state":"LINKED"}'),
        AlexaLinkStatus.linked,
      );
      expect(
        AlexaLinkService.parseStatus('{"success":true,"state":"UNLINKED"}'),
        AlexaLinkStatus.unlinked,
      );
      expect(AlexaLinkService.parseStatus('{"status":"LINKED"}'),
          AlexaLinkStatus.linked);
      expect(AlexaLinkService.parseStatus('{"status":"UNLINKED"}'),
          AlexaLinkStatus.unlinked);
    });

    test('nested data + boolean linked flag', () {
      expect(AlexaLinkService.parseStatus('{"data":{"linked":true}}'),
          AlexaLinkStatus.linked);
      expect(AlexaLinkService.parseStatus('{"data":{"linked":false}}'),
          AlexaLinkStatus.unlinked);
    });

    test('unknown / malformed → unknown', () {
      expect(AlexaLinkService.parseStatus('{}'), AlexaLinkStatus.unknown);
      expect(
        AlexaLinkService.parseStatus('{"success":false,"state":"LINKED"}'),
        AlexaLinkStatus.unknown,
      );
      expect(AlexaLinkService.parseStatus('garbage'), AlexaLinkStatus.unknown);
    });
  });

  group('AlexaLinkService network and Custom Tab contract', () {
    test('fetchStatus sends GET with Bearer token and parses state', () async {
      http.Request? captured;
      AlexaLinkService.testHttpClient = MockClient((request) async {
        captured = request;
        return http.Response('{"success":true,"state":"LINKED"}', 200);
      });

      final status = await AlexaLinkService.instance.fetchStatus(
        token: 'iot_tok_123',
      );

      expect(status, AlexaLinkStatus.linked);
      expect(captured?.method, 'GET');
      expect(
        captured?.url.toString(),
        'https://efactor.tech/alexa/api.php?action=alexaLinkStatus',
      );
      expect(captured?.headers['Authorization'], 'Bearer iot_tok_123');
    });

    test('linkWithOutcome opens URL with token and handles linked/error callbacks', () async {
      String? launchedUrl;
      String? scheme;
      AlexaLinkService.testAuthenticate = (url, callbackScheme) async {
        launchedUrl = url;
        scheme = callbackScheme;
        return 'efactorapp://alexa/linked';
      };

      final ok = await AlexaLinkService.instance.linkWithOutcome(
        token: 'iot_tok_123',
      );
      expect(ok.linked, isTrue);
      expect(launchedUrl, 'https://efactor.tech/alexa/link/?token=iot_tok_123');
      expect(scheme, 'efactorapp');

      AlexaLinkService.testAuthenticate = (_, __) async =>
          'efactorapp://alexa/error?message=Token%20expired';
      final err = await AlexaLinkService.instance.linkWithOutcome(
        token: 'iot_tok_123',
      );
      expect(err.linked, isFalse);
      expect(err.errorMessage, 'Token expired');
    });

    test('unlink sends POST with Bearer token, JSON content-type, and empty JSON body', () async {
      http.Request? captured;
      AlexaLinkService.testHttpClient = MockClient((request) async {
        captured = request;
        return http.Response('{"success":true,"state":"UNLINKED"}', 200);
      });

      final ok = await AlexaLinkService.instance.unlink(token: 'iot_tok_123');

      expect(ok, isTrue);
      expect(captured?.method, 'POST');
      expect(
        captured?.url.toString(),
        'https://efactor.tech/alexa/api.php?action=alexaUnlink',
      );
      expect(captured?.headers['Authorization'], 'Bearer iot_tok_123');
      expect(captured?.headers['Content-Type'], startsWith('application/json'));
      expect(jsonDecode(captured!.body), isEmpty);
    });
  });

  group('Alexa linking: status API fallback when the tab is closed', () {
    Future<AlexaLinkOutcome> run({
      required Future<String> Function(String, String) authenticate,
      required bool serverLinked,
    }) {
      AlexaLinkService.testAuthenticate = authenticate;
      AlexaLinkService.testHttpClient = MockClient(
        (_) async => http.Response(jsonEncode({'linked': serverLinked}), 200),
      );
      return IotSduiState(schema: const {}, accessToken: 'tok')
          .startAlexaLinking();
    }

    test('tab closed without tapping, server LINKED → linked', () async {
      final outcome = await run(
        authenticate: (_, __) async => throw Exception('CANCELED'),
        serverLinked: true,
      );
      expect(outcome.linked, isTrue);
      expect(outcome.cancelled, isFalse);
    });

    test('tab closed without tapping, server not linked → cancelled',
        () async {
      final outcome = await run(
        authenticate: (_, __) async => throw Exception('CANCELED'),
        serverLinked: false,
      );
      expect(outcome.linked, isFalse);
      expect(outcome.cancelled, isTrue);
    });

    test('error button is never overridden, even if server says LINKED',
        () async {
      final outcome = await run(
        authenticate: (_, __) async =>
            'efactorapp://alexa/error?message=Denied',
        serverLinked: true,
      );
      expect(outcome.linked, isFalse);
      expect(outcome.errorMessage, 'Denied');
    });

    test('Return to app button → linked (unchanged)', () async {
      final outcome = await run(
        authenticate: (_, __) async => 'efactorapp://alexa/linked',
        serverLinked: true,
      );
      expect(outcome.linked, isTrue);
    });
  });
}
