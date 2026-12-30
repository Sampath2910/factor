import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/services/bitwise_packer.dart';
import 'package:efactor_sdui/services/device_command_transport.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';

/// Bitwise packing: several child controls share one parent Data byte
/// (backend contract + acceptance tables, EFMODAL Parity, 30 Dec 2026).
class _RecordingTransport implements DeviceCommandTransport {
  final List<DeviceCommandRequest> requests = [];
  DeviceCommandStatus status = DeviceCommandStatus.accepted;

  @override
  Future<DeviceCommandResult> send(DeviceCommandRequest request) async {
    requests.add(request);
    return DeviceCommandResult(status: status);
  }
}

Map<String, dynamic> _schema() => jsonDecode(
      File('test/fixtures/efmodal_parity_schema.json').readAsStringSync(),
    ) as Map<String, dynamic>;

const _parent = '48730';
const _node = '91F66B9BA38DE4544024';

/// Parity bindings by name (see the fixture).
String parity(String n, {bool text = false}) =>
    'device.parameters.1_parity_command_${n}_${text ? 'text' : 'toggle_switch'}';

final state7 = parity('4');
final flag6 = parity('5');
final enable5 = parity('6', text: true);
final toggle4 = parity('7');
final sign3 = parity('8');
final aux2 = parity('9');
final carry1 = parity('10');
final zero0 = parity('11');

void main() {
  late _RecordingTransport transport;
  late AppState state;

  setUp(() {
    transport = _RecordingTransport();
    state = AppState(_schema(), transport: transport);
  });

  Future<String?> send(WidgetTester tester, String binding, dynamic value) async {
    final before = transport.requests.length;
    state.setBinding(binding, value);
    await tester.pump(const Duration(seconds: 1));
    if (transport.requests.length == before) return null;
    return transport.requests.last.finalFrame;
  }

  group('backend acceptance tables', () {
    testWidgets('State bit ON from all OFF -> A1 C3 80 0A, protocolValue 80',
        (tester) async {
      expect(await send(tester, state7, true), 'A1C3800A');
      expect(transport.requests.last.protocolValue, '80');
    });

    testWidgets('seven toggles ON accumulate to DF, then OFF back to 00',
        (tester) async {
      final on = <String?>[];
      for (final b in [state7, flag6, toggle4, sign3, aux2, carry1, zero0]) {
        on.add(await send(tester, b, true));
      }
      expect(on, [
        'A1C3800A', 'A1C3C00A', 'A1C3D00A', 'A1C3D80A',
        'A1C3DC0A', 'A1C3DE0A', 'A1C3DF0A',
      ]);
      final off = <String?>[];
      for (final b in [state7, flag6, toggle4, sign3, aux2, carry1, zero0]) {
        off.add(await send(tester, b, false));
      }
      expect(off, [
        'A1C35F0A', 'A1C31F0A', 'A1C30F0A', 'A1C3070A',
        'A1C3030A', 'A1C3010A', 'A1C3000A',
      ]);
      expect(state.lastPackedBitwiseForTest(_node, _parent), 0x00);
    });

    testWidgets('enable bit 1 only -> A1 C3 20 0A', (tester) async {
      expect(await send(tester, enable5, '1'), 'A1C3200A');
    });

    testWidgets('all 8 bits ON -> A1 C3 FF 0A', (tester) async {
      String? last;
      for (final b in [state7, flag6, toggle4, sign3, aux2, carry1, zero0]) {
        last = await send(tester, b, true);
      }
      last = await send(tester, enable5, '1');
      expect(last, 'A1C3FF0A');
    });

    testWidgets('enable bit rejects values outside 0-1: nothing sent',
        (tester) async {
      expect(await send(tester, enable5, '2'), isNull);
      expect(await send(tester, enable5, 'x'), isNull);
      expect(transport.requests, isEmpty);
    });
  });

  group('packed value memory', () {
    testWidgets('a failed send is not remembered (next toggle starts clean)',
        (tester) async {
      transport.status = DeviceCommandStatus.offline;
      await send(tester, state7, true);
      expect(state.lastPackedBitwiseForTest(_node, _parent), isNull);
      transport.status = DeviceCommandStatus.accepted;
      expect(await send(tester, flag6, true), 'A1C3400A');
    });

    testWidgets('live state for the children is honoured', (tester) async {
      // Child values changed without a send (e.g. live state): the next
      // packed byte is rebuilt from them.
      state.setBinding(sign3, true, dispatch: false);
      state.setBinding(zero0, true, dispatch: false);
      expect(await send(tester, state7, true), 'A1C3890A');
    });
  });

  testWidgets('bytewise control (Power) is unchanged', (tester) async {
    const power = 'device.parameters.1_power_command_2_toggle';
    expect(await send(tester, power, true), 'A1C2010A');
    expect(await send(tester, power, false), 'A1C2000A');
  });

  group('BitwisePacker', () {
    const s7 = BitwiseChild(
        fieldId: '48731', parentFieldId: '48730', startBit: 7, endBit: 7);
    const z0 = BitwiseChild(
        fieldId: '48738', parentFieldId: '48730', startBit: 0, endBit: 0);
    const nibble = BitwiseChild(
        fieldId: 'n', parentFieldId: 'p', startBit: 2, endBit: 4);

    test('pack sets only its bits; decode reads them back', () {
      expect(BitwisePacker.pack(0x00, s7, 1), 0x80);
      expect(BitwisePacker.pack(0xFF, s7, 0), 0x7F);
      expect(BitwisePacker.pack(0x81, z0, 0), 0x80);
      expect(BitwisePacker.pack(0x00, nibble, 5), 0x14);
      expect(BitwisePacker.decode(0xDF, s7), 1);
      expect(BitwisePacker.decode(0x5F, s7), 0);
      expect(BitwisePacker.decode(0x14, nibble), 5);
    });

    test('identity: start_bit / end_bit, never bit_index', () {
      final child = BitwisePacker.childOf(
        <String, dynamic>{
          'field_id': 48731,
          'parent_field_id': 48730,
          'field_level': 'bitwise',
          'start_bit': 7,
          'end_bit': 7,
          'bit_index': 0,
        },
        null,
      )!;
      expect(child.startBit, 7);
      expect(child.endBit, 7);
    });

    test('identity from the action dataField alone (camelCase too)', () {
      final child = BitwisePacker.childOf(null, <String, dynamic>{
        'id': 48733,
        'parent_field_id': 48730,
        'startBit': 5,
        'endBit': 5,
        'encoding': 'bitwise_pack',
      })!;
      expect(child.fieldId, '48733');
      expect(child.startBit, 5);
    });

    test('not bitwise -> null (bytewise controls take the normal path)', () {
      expect(BitwisePacker.childOf(<String, dynamic>{'field_level': 'bytewise'}, null),
          isNull);
      expect(BitwisePacker.childOf(null, null), isNull);
    });

    test('multi-byte parent is refused (no byte order published)', () {
      final result = BitwisePacker.prepare(
        commands: [
          <String, dynamic>{'id': '48730', 'value': '0000', 'no_of_bytes': 2},
        ],
        child: s7,
        appValue: true,
        base: (v) => v,
      );
      expect(result.ok, isFalse);
      expect(result.error, contains('byte order'));
    });

    test('parent found through bits[] when ids differ in format', () {
      final index = BitwisePacker.parentIndex([
        <String, dynamic>{'id': 'A1'},
        <String, dynamic>{
          'id': 'data',
          'bits': [<String, dynamic>{'id': 48731}],
        },
      ], s7);
      expect(index, 1);
    });
  });
}
