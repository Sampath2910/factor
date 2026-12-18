import 'dart:math';

import 'package:efactor_sdui/services/json_http.dart';
import 'package:flutter_test/flutter_test.dart';

// The previous BigInt implementation, kept here as the reference: the fast
// hash must return exactly the same value so saved hashes stay valid.
String _reference(String raw) {
  var hash = BigInt.parse('cbf29ce484222325', radix: 16);
  final prime = BigInt.parse('100000001b3', radix: 16);
  final mask = BigInt.parse('ffffffffffffffff', radix: 16);
  for (final unit in raw.codeUnits) {
    hash ^= BigInt.from(unit);
    hash = (hash * prime) & mask;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

void main() {
  test('known FNV-1a 64 values', () {
    expect(contentHashString(''), 'cbf29ce484222325');
    expect(contentHashString('a'), 'af63dc4c8601ec8c');
    expect(contentHashString('foobar'), '85944171f73967e8');
  });

  test('fast hash equals the BigInt reference', () {
    final random = Random(7);
    final samples = <String>[
      '{"schemaType":"device-ui","controls":[]}',
      'Model 1 · fan · 1C00',
      'தமிழ் हिन्दी 中文 😀',
      String.fromCharCodes(List<int>.generate(300, (i) => i * 211 % 65536)),
    ];
    for (var i = 0; i < 200; i++) {
      samples.add(String.fromCharCodes(List<int>.generate(
          random.nextInt(400), (_) => random.nextInt(0xD7FF))));
    }
    for (final s in samples) {
      expect(contentHashString(s), _reference(s), reason: s);
    }
  });

  test('async hash (background isolate for large input) is identical',
      () async {
    final big = List<String>.generate(20000, (i) => '{"id":$i,"v":"x$i"}')
        .join(',');
    expect(big.length, greaterThan(64 * 1024));
    expect(await contentHashStringAsync(big), _reference(big));
    expect(await contentHashStringAsync('small'), _reference('small'));
  });
}
