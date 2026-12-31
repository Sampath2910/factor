import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:efactor_sdui/services/json_http.dart';
import 'package:efactor_sdui/utils/deep_copy_json.dart';

void main() {
  group('extractJsonPayload', () {
    test('returns a clean object unchanged', () {
      const body = '{"ok":true,"n":1}';
      expect(extractJsonPayload(body), body);
      expect(jsonDecode(extractJsonPayload(body)), {'ok': true, 'n': 1});
    });

    test('returns a clean array unchanged', () {
      const body = '[{"a":1},{"b":2}]';
      expect(extractJsonPayload(body), body);
    });

    test('trims surrounding whitespace', () {
      expect(extractJsonPayload('  {"a":1}\n'), '{"a":1}');
    });

    test('strips a leading PHP warning before the object', () {
      const body =
          'PHP Warning: mail(): SMTP server failed in /x.php on line 5\n'
          '{"status":"sent"}';
      expect(jsonDecode(extractJsonPayload(body)), {'status': 'sent'});
    });

    test('strips a trailing notice after the object', () {
      const body = '{"status":"ok"}\n<br/>Notice: undefined index';
      expect(jsonDecode(extractJsonPayload(body)), {'status': 'ok'});
    });

    test('known limit: a bracket inside leading noise mis-slices but fails safe',
        () {
      // Noise contains "array[]" before the real object; the slice starts at
      // that stray '[', so the result is not valid JSON. decodeJsonBody turns
      // that into its error path — it never yields wrong data.
      const body = 'Warning: array[] dump {"status":"ok"}';
      final sliced = extractJsonPayload(body);
      expect(() => jsonDecode(sliced), throwsFormatException);
    });
  });

  group('deepCopyJson', () {
    test('produces an equal but independent deep copy', () {
      final src = {
        'a': 1,
        'b': [
          {'c': 2},
          3,
        ],
        'd': {'e': null},
      };
      final copy = deepCopyJson(src) as Map<String, dynamic>;
      expect(copy, src);
      expect(identical(copy, src), isFalse);
      expect(identical(copy['b'], src['b']), isFalse);
      // Mutating the copy must not touch the source.
      (copy['b'] as List)[1] = 99;
      expect((src['b'] as List)[1], 3);
    });

    test('coerces map keys to String like the old jsonEncode round-trip', () {
      final copy = deepCopyJson({1: 'x'}) as Map<String, dynamic>;
      expect(copy, {'1': 'x'});
    });
  });

  group('redactSecrets', () {
    const jwt = 'eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9'
        '.eyJzdWIiOiI3MTYiLCJwaG9uZV92ZXJpZmllZCI6dHJ1ZX0'
        '.c2lnbmF0dXJlLXBhcnQ';

    test('hides a token field in a WebSocket message (GC-11)', () {
      final out = redactSecrets(
          '[EfactorCloud][WS_RECV] Message Sent Successfully: '
          '{"token":"$jwt","action":"getAllNodesStatus"}');
      expect(out, isNot(contains('eyJ')));
      expect(out, contains('"token":"<redacted>"'));
      expect(out, contains('"action":"getAllNodesStatus"'));
    });

    test('hides a bare JWT anywhere in the text', () {
      final out = redactSecrets('Authorization: Bearer $jwt (retry 1)');
      expect(out, isNot(contains(jwt)));
      expect(out, contains('(retry 1)'));
    });

    test('hides credential query parameters', () {
      final out = redactSecrets(
          'GET https://efactor.tech/x?user_id=716&access_token=abc123&ts=1');
      expect(out, isNot(contains('abc123')));
      expect(out, contains('user_id=716'));
      expect(out, contains('ts=1'));
    });

    test('hides passwords', () {
      expect(redactSecrets('{"password":"Secret#1"}'),
          '{"password":"<redacted>"}');
    });

    test('leaves fields that only contain the word token alone', () {
      const text = '{"token_kind":"voip","voip_token_saved":true,"n":1}';
      expect(redactSecrets(text), text);
    });

    test('leaves ordinary log lines unchanged', () {
      const text = '[GRID_SDUI][FETCH_SCHEMA] HTTP 200 bytes=42658';
      expect(redactSecrets(text), text);
    });

    test('hides the grid_sso sign-in code in a page URL, keeps the rest', () {
      const text = '[LOADTIME] CircleConnect start url='
          'https://efactor.tech/index.php/grid-chat?conversation_id=990136'
          '&grid_sso=MTc3LjE3OTg1Mzg0OTUuNmJm&target=chat';
      final out = redactSecrets(text);
      expect(out, isNot(contains('MTc3LjE3OTg1Mzg0OTUuNmJm')));
      expect(out, contains('conversation_id=990136'));
      expect(out, contains('target=chat'));
    });

    test('hides a grid_sso code URL-encoded inside redirect_url', () {
      const text = '[LOADTIME] Applications start url='
          'https://efactor.tech/index.php/login?redirect_url='
          'https%3A%2F%2Fefactor.tech%2Findex.php%2Fgrid-chat%3Fconversation_id%3D990136'
          '%26grid_sso%3DMTc3LjE3OTg1Mzg0OTUuNmJm%26target%3Dchat&lang=en';
      final out = redactSecrets(text);
      expect(out, isNot(contains('MTc3LjE3OTg1Mzg0OTUuNmJm')));
      expect(out, contains('grid_sso%3D<redacted>%26target%3Dchat'));
      expect(out, contains('conversation_id%3D990136'));
      expect(out, contains('&lang=en'));
    });

    test('hides a double-encoded grid_sso code (%253D)', () {
      const text = 'next=a%253Fgrid_sso%253DSECRETCODE123%2526x%253D1';
      final out = redactSecrets(text);
      expect(out, isNot(contains('SECRETCODE123')));
      expect(out, contains('%2526x%253D1'));
    });

    test('hides an encoded token at the end of the text', () {
      final out = redactSecrets('u=x%3Faccess_token%3DABCDEF123');
      expect(out, isNot(contains('ABCDEF123')));
    });

    test('leaves encoded URLs without credentials unchanged', () {
      const text = 'redirect_url=https%3A%2F%2Fefactor.tech%2Fgrid-chat%3Ftarget%3Dchat';
      expect(redactSecrets(text), text);
    });

    test('leaves encoded token_kind alone (not a credential)', () {
      const text = 'q=a%3Ftoken_kind%3Dvoip%26n%3D1';
      expect(redactSecrets(text), text);
    });

    test('hides the Circle Connect device key in a server reply', () {
      const text =
          'body={"status":"success","device_key":"dk_9f8e7d6c","voip_token_saved":true}';
      final out = redactSecrets(text);
      expect(out, isNot(contains('dk_9f8e7d6c')));
      expect(out, contains('"voip_token_saved":true'));
    });

    test('hides an FCM token printed without a field name', () {
      const fcm = 'cXk3B9aQTr2uZ:APA91bHqL0xV7mN2pR5sT8wY1zA4cD6eF9gJ2kL5nP8qS1uW4xZ7';
      final out = redactSecrets('Startup FCM token captured (142 chars): $fcm');
      expect(out, isNot(contains('APA91b')));
      expect(out, contains('<redacted-fcm-token>'));
      expect(out, startsWith('Startup FCM token captured (142 chars): '));
    });

    test('leaves ordinary text with colons alone', () {
      const text = 'Call ended at 18:17:00, channel=grid:42';
      expect(redactSecrets(text), text);
    });
  });
}
