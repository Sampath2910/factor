import 'package:efactor_sdui/services/circle_connect_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Simulates a native -> Dart call on the shared channel.
Future<void> _sendFromNative(String method, [Object? args]) async {
  const codec = StandardMethodCodec();
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
    CircleConnectChannel.channel.name,
    codec.encodeMethodCall(MethodCall(method, args)),
    (_) {},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('handlers registered by different services all receive their calls',
      () async {
    final received = <String>[];
    // Push bootstrap registers first, call service second (the order that
    // used to drop notification taps).
    CircleConnectChannel.register('openNotificationPayload', (call) async {
      received.add('tap:${(call.arguments as Map)['conversation_id']}');
      return null;
    });
    CircleConnectChannel.register('onAudioRoutesChanged', (call) async {
      received.add('routes');
      return null;
    });

    await _sendFromNative('openNotificationPayload', {'conversation_id': '42'});
    await _sendFromNative('onAudioRoutesChanged', {'routes': []});

    expect(received, ['tap:42', 'routes']);
  });

  test('re-registering one method replaces only that method', () async {
    final received = <String>[];
    CircleConnectChannel.register('openSettingsUrl', (_) async {
      received.add('old');
      return null;
    });
    CircleConnectChannel.register('openSettingsUrl', (_) async {
      received.add('new');
      return null;
    });
    CircleConnectChannel.register('onAudioRoutesChanged', (_) async {
      received.add('routes');
      return null;
    });

    await _sendFromNative('openSettingsUrl', {'url': 'x'});
    await _sendFromNative('onAudioRoutesChanged');

    expect(received, ['new', 'routes']);
  });

  test('unknown methods are ignored without throwing', () async {
    await _sendFromNative('notRegistered');
  });
}
