import 'package:efactor_sdui/sdui/component_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('encodeTextToHex (Send Data Text mode)', () {
    test('ASCII text -> UTF-8 hex', () {
      expect(encodeTextToHex('Hi'), '4869');
    });

    test('empty -> empty', () {
      expect(encodeTextToHex(''), '');
    });

    test('multi-byte UTF-8 is byte-correct, uppercase, 2 chars per byte', () {
      // 'é' = U+00E9 -> UTF-8 bytes C3 A9
      expect(encodeTextToHex('é'), 'C3A9');
    });

    test('control/low bytes are zero-padded', () {
      expect(encodeTextToHex('\n'), '0A'); // newline = 0x0A
    });
  });
}
