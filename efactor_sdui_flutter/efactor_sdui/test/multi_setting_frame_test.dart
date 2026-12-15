import 'dart:convert';
import 'dart:io';

import 'package:efactor_sdui/services/device_command_transport.dart';
import 'package:efactor_sdui/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';

/// Frames that carry several settings (LED settings, motor tuning): a change
/// goes to its own field only, and the others keep their current readings.
class _RecordingTransport implements DeviceCommandTransport {
  final List<DeviceCommandRequest> requests = [];

  @override
  Future<DeviceCommandResult> send(DeviceCommandRequest request) async {
    requests.add(request);
    return const DeviceCommandResult(status: DeviceCommandStatus.accepted);
  }
}

Map<String, dynamic> _load(String name) =>
    jsonDecode(File('test/fixtures/$name').readAsStringSync())
        as Map<String, dynamic>;

void main() {
  late _RecordingTransport transport;
  late AppState state;

  String led(String key) => 'device.parameters.3_led_settings_command_$key';
  String tuning(int n) => 'device.parameters.2_tuning_command_${n}_text';

  void open(String fixture) {
    transport = _RecordingTransport();
    state = AppState(_load(fixture), transport: transport);
  }

  Future<void> choose(WidgetTester tester, String binding, dynamic v) async {
    state.setBinding(binding, v);
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> done(WidgetTester tester, int n, String text) async {
    state.updateTextFieldDraft(tuning(n), text, dispatch: false);
    await state.sendBinding(tuning(n));
    await tester.pump(const Duration(seconds: 1));
  }

  group('LED settings', () {
    setUp(() => open('multi_setting_led_schema.json'));

    const header = '55AA0006000E0502000A01';

    testWidgets('each choice and slider fills only its own field',
        (tester) async {
      state.setBinding(led('3_drop_down'), '00FF00', dispatch: false);

      await choose(tester, led('2_drop_down'), '0000FF');
      expect(state.lastCommandError, isNull);
      expect(transport.requests.last.finalFrame,
          '${header}0000FF00FF00000000000A');
      expect(transport.requests.last.protocolValue, '0000FF');

      await choose(tester, led('4_slider'), 50);
      expect(transport.requests.last.finalFrame,
          '${header}0000FF00FF00320000000A');

      await choose(tester, led('5_slider'), 200);
      expect(transport.requests.last.finalFrame,
          '${header}0000FF00FF0032C800000A');

      await choose(tester, led('6_slider'), 10);
      expect(transport.requests.last.finalFrame,
          '${header}0000FF00FF0032C80A000A');

      await choose(tester, led('3_drop_down'), 'FFFFFF');
      expect(transport.requests.last.finalFrame,
          '${header}0000FFFFFFFF32C80A000A');
      expect(transport.requests, hasLength(5));
    });

    testWidgets('the button sends every current setting', (tester) async {
      state.setBinding(led('2_drop_down'), 'FF0000', dispatch: false);
      state.setBinding(led('3_drop_down'), '00FF00', dispatch: false);
      state.setBinding(led('4_slider'), 100, dispatch: false);
      await choose(tester, led('7_button'), true);
      expect(transport.requests.single.finalFrame,
          '${header}FF000000FF00640000000A');
    });

    testWidgets('an unknown colour holds the frame and keeps the choice',
        (tester) async {
      await choose(tester, led('2_drop_down'), '0000FF');
      expect(transport.requests, isEmpty);
      expect(state.lastCommandError, contains('Led OFF color'));
      expect(state.resolveBinding(led('2_drop_down')), '0000FF');

      await choose(tester, led('3_drop_down'), 'FF0000');
      expect(transport.requests.single.finalFrame,
          '${header}0000FFFF0000000000000A');
    });
  });

  group('Tuning', () {
    const live = <int, String>{
      2: '0.1', 3: '0.002', 4: '0.002', 5: '5000', 6: '2', 7: '0.009', //
      8: '0.1', 9: '300', 10: '300', 11: '100', 12: '10.1', 13: '10.4', //
      14: '300', 15: '300', 16: '300', 17: '300',
    };

    setUp(() => open('multi_setting_tuning_schema.json'));

    void receiveLiveReadings() => live.forEach(
          (n, v) => state.setBinding(tuning(n), v, dispatch: false),
        );

    String field(int start, int bytes) => transport.requests.last.finalFrame!
        .substring((start - 1) * 2, (start - 1 + bytes) * 2);

    testWidgets('only the edited setting changes', (tester) async {
      receiveLiveReadings();
      await done(tester, 10, '500');
      final first = transport.requests.single.finalFrame!;
      expect(first.length, 61 * 2);
      expect(first.substring(0, 4), 'A1F7');
      expect(field(3, 4), '3DCCCCCD'); // Resistance 0.1
      expect(field(15, 4), '00001388'); // Frequence 5000
      expect(field(28, 4), '0000012C'); // MinRpm 300
      expect(field(32, 4), '000001F4'); // MaxRpm 500
      expect(field(48, 2), '012C'); // Speed1 300
      expect(first.substring(60 * 2), '0A');

      await done(tester, 2, '0.5');
      final second = transport.requests.last.finalFrame!;
      expect(field(3, 4), '3F000000'); // 0.5 is not rounded to 1
      expect(second.substring(12), first.substring(12));
    });

    testWidgets('text still being typed in another field is not sent',
        (tester) async {
      receiveLiveReadings();
      state.updateTextFieldDraft(tuning(9), '9999', dispatch: false);
      await done(tester, 10, '500');
      expect(field(28, 4), '0000012C');
    });

    testWidgets('invalid values are refused, not rounded or cut',
        (tester) async {
      receiveLiveReadings();
      for (final bad in ['500.5', '-1', 'abc', '4294967296']) {
        await done(tester, 10, bad);
        expect(state.lastCommandError, contains('MaxRpm'), reason: bad);
      }
      await done(tester, 14, '65536');
      expect(transport.requests, isEmpty);
    });

    testWidgets('waits for readings when the schema disagrees with itself',
        (tester) async {
      // Frame bytes say Imin 0.002, the control says 0.00822.
      await done(tester, 10, '500');
      expect(transport.requests, isEmpty);
      expect(state.lastCommandError, contains('Imin'));
      expect(state.lastCommandError, isNot(contains('MinRpm')));

      receiveLiveReadings();
      await done(tester, 10, '500');
      expect(transport.requests, hasLength(1));
    });

    testWidgets('Done without a change keeps the frame bytes', (tester) async {
      receiveLiveReadings();
      await done(tester, 11, '00000064');
      expect(field(36, 4), '00000064');
    });
  });
}
