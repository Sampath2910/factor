import 'package:efactor_sdui/services/alexa_link_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AlexaLinkService.isLinkedCallback', () {
    test('accepts the exact success deep link', () {
      expect(AlexaLinkService.isLinkedCallback('efactorapp://alexa/linked'), isTrue);
      expect(
        AlexaLinkService.isLinkedCallback('efactorapp://alexa/linked?x=1'),
        isTrue,
      );
    });

    test('rejects the error deep link', () {
      expect(AlexaLinkService.isLinkedCallback('efactorapp://alexa/error'), isFalse);
    });

    test('rejects wrong scheme / host / path (spoof guard)', () {
      expect(AlexaLinkService.isLinkedCallback('https://alexa/linked'), isFalse);
      expect(AlexaLinkService.isLinkedCallback('efactorapp://evil/linked'), isFalse);
      expect(AlexaLinkService.isLinkedCallback('efactorapp://alexa/unlinked'), isFalse);
      expect(AlexaLinkService.isLinkedCallback('not a uri'), isFalse);
    });
  });

  group('AlexaLinkService.parseStatus', () {
    test('string status LINKED/UNLINKED', () {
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
      expect(AlexaLinkService.parseStatus('garbage'), AlexaLinkStatus.unknown);
    });
  });
}
