import 'package:flutter_test/flutter_test.dart';
import 'package:efactor_sdui/services/device_frame_builder.dart';

/// Pins the real fan-device frames (node 91F66B9BA38DE4544024) so the boolean
/// toggle fix stays byte-identical for the controls that already worked, and
/// corrects the ones that didn't. Schema shapes copied from the live cache.
void main() {
  Map<String, dynamic> toggle({
    required String fc,
    required List<String> labels,
  }) =>
      {
        'id': 'ctrl',
        'options': [
          {'label': labels[0], 'value': '00'},
          {'label': labels[1], 'value': '01'},
        ],
        'deviceFrame': {
          'commands': [
            {'default_name': 'CommandId', 'value': 'A1', 'byte_start_position': 1, 'no_of_bytes': 1},
            {'default_name': 'Function Code', 'value': fc, 'byte_start_position': 2, 'no_of_bytes': 1},
            {
              'default_name': 'Data', 'Field_description': 'Data',
              'value': '00', 'ui_type': 'Toggle Switch',
              'asperui': labels, 'asperui_values': const ['00', '01'],
              'byte_start_position': 3, 'no_of_bytes': 1,
            },
            {'default_name': 'Terminator', 'value': '0A', 'byte_start_position': 4, 'no_of_bytes': 1},
          ],
        },
      };

  String frame(Map<String, dynamic> control, dynamic value) {
    final r = DeviceFrameBuilder.build(control: control, runtimeValue: value);
    expect(r.ok, isTrue, reason: r.error);
    return r.frameHex!;
  }

  group('boolean toggles map ON/OFF by the two-state map (any labels)', () {
    test('Power off/on', () {
      final c = toggle(fc: 'C2', labels: ['off', 'on']);
      expect(frame(c, false), 'A1C2000A');
      expect(frame(c, true), 'A1C2010A');
    });
    test('Buzzer disable/enable', () {
      final c = toggle(fc: 'BB', labels: ['disable', 'enable']);
      expect(frame(c, false), 'A1BB000A');
      expect(frame(c, true), 'A1BB010A');
    });
    test('Child Lock disable/enable', () {
      final c = toggle(fc: 'EA', labels: ['disable', 'enable']);
      expect(frame(c, false), 'A1EA000A');
      expect(frame(c, true), 'A1EA010A');
    });
    test('reversed label order still maps correctly (on first)', () {
      final c = toggle(fc: 'C2', labels: ['on', 'off'])
        ..['deviceFrame']['commands'][2]['asperui_values'] = ['01', '00'];
      expect(frame(c, true), 'A1C2010A');
      expect(frame(c, false), 'A1C2000A');
    });
  });

  group('controls that already worked stay byte-identical', () {
    test('Display Log true/false unchanged (01 / 00)', () {
      final c = {
        'id': 'dl',
        'options': [
          {'label': 'false', 'value': '00'},
          {'label': 'true', 'value': '01'},
        ],
        'deviceFrame': {
          'commands': [
            {
              'default_name': 'Data', 'Field_description': 'Data',
              'value': '00', 'ui_type': 'Button',
              'asperui': const ['false', 'true'], 'asperui_values': const ['00', '01'],
              'byte_start_position': 1, 'no_of_bytes': 1,
            },
          ],
        },
      };
      expect(frame(c, true), '01');
      expect(frame(c, false), '00');
    });

    test('Speed slider (5-entry, numeric) ignores the bool branch', () {
      final c = {
        'id': 'spd',
        'deviceFrame': {
          'commands': [
            {'default_name': 'CommandId', 'value': 'A1', 'byte_start_position': 1, 'no_of_bytes': 1},
            {'default_name': 'Function Code', 'value': 'C0', 'byte_start_position': 2, 'no_of_bytes': 1},
            {
              'default_name': 'Data', 'Field_description': 'Data',
              'value': '01', 'ui_type': 'Slider',
              'asperui': const ['1', '2', '3', '4', '5'],
              'asperui_values': const ['01', '02', '03', '04', '05'],
              'byte_start_position': 3, 'no_of_bytes': 1,
            },
            {'default_name': 'Terminator', 'value': '0A', 'byte_start_position': 4, 'no_of_bytes': 1},
          ],
        },
      };
      expect(frame(c, 2), 'A1C0020A');
      expect(frame(c, 4), 'A1C0040A');
    });
  });
}
