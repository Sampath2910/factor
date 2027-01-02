import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:efactor_sdui/services/incoming_call_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('IncomingCallData & IncomingCallService Tests', () {
    test('IncomingCallData correctly parses audio and video call JSON payloads', () {
      final audioJson = <String, dynamic>{
        'call_id': 'call_101',
        'caller_id': '707',
        'caller_name': 'Pavan',
        'call_type': 'audio',
        'room_url': 'https://efactor.tech/index.php/grid-chat?room=101',
        'timestamp': 1728456000,
      };

      final audioCall = IncomingCallData.fromJson(audioJson);
      expect(audioCall.callId, 'call_101');
      expect(audioCall.callerId, '707');
      expect(audioCall.callerName, 'Pavan');
      expect(audioCall.isVideo, isFalse);
      expect(audioCall.roomUrl, 'https://efactor.tech/index.php/grid-chat?room=101');

      final videoJson = <String, dynamic>{
        'call_id': 'call_102',
        'caller_id': '808',
        'caller_name': 'Dr. Sharma',
        'call_type': 'video',
        'room_url': 'https://efactor.tech/index.php/grid-chat?room=102',
      };

      final videoCall = IncomingCallData.fromJson(videoJson);
      expect(videoCall.callId, 'call_102');
      expect(videoCall.isVideo, isTrue);
    });

    test('IncomingCallData defaults roomUrl to standard grid-chat endpoint when omitted', () {
      final minimalJson = <String, dynamic>{
        'call_id': 'call_200',
        'caller_id': '505',
        'caller_name': 'Circle Member',
      };

      final call = IncomingCallData.fromJson(minimalJson);
      expect(call.callId, 'call_200');
      expect(call.callerId, '505');
      expect(call.roomUrl, IncomingCallData.defaultCallUrl);
      expect(call.roomUrl, 'https://efactor.tech/index.php/grid-chat');
    });

    test('cold-start answer URL targets GRID Chat and keeps the same call id', () async {
      final service = IncomingCallService.instance;
      final call = IncomingCallData.fromJson(<String, dynamic>{
        'call_id': 'call_cold_1',
        'caller_grid_id': 'grid_9',
        'call_type': 'audio',
        'caller_name': 'Asha',
        'type': 'INCOMING_CALL',
      });

      await service.recordNotificationAnswer(call);
      final pending = service.pendingAnswer;
      expect(pending, isNotNull);
      expect(pending!.callId, 'call_cold_1');

      final uri = IncomingCallService.answerGridChatUri(pending);
      expect(
        uri.toString(),
        'https://efactor.tech/index.php/grid-chat?call_action=answer&call_id=call_cold_1&call_type=audio&grid_id=grid_9',
      );

      service.logGridChatNavigation(pending.callId);
      service.logGridChatNavigation(pending.callId);
      expect(service.pendingAnswer?.callId, 'call_cold_1');

      await service.clearPendingAnswer(
        reason: 'cancelled',
        callId: 'other_call',
      );
      expect(service.pendingAnswer?.callId, 'call_cold_1');

      await service.clearPendingAnswer(
        reason: 'delivered',
        callId: 'call_cold_1',
      );
      expect(service.pendingAnswer, isNull);
    });

    test('answer URL uses audio unless the call is video', () {
      final pending = PendingCallAnswer.fromCall(
        IncomingCallData.fromJson(<String, dynamic>{
          'call_id': 'call_cold_2',
          'type': 'INCOMING_CALL',
          'caller_grid_id': 'g2',
        }),
      );
      expect(pending.normalizedCallType, 'audio');
      expect(
        IncomingCallService.answerGridChatUri(pending).queryParameters['call_type'],
        'audio',
      );

      final video = PendingCallAnswer(
        callId: 'call_cold_video',
        gridId: '',
        callType: 'video',
        callerName: 'Asha',
        callerUserId: '7',
        storedAtMs: DateTime.now().millisecondsSinceEpoch -
            const Duration(minutes: 5).inMilliseconds,
      );
      expect(video.isExpired, isTrue);
      expect(
        IncomingCallService.answerGridChatUri(video).queryParameters['grid_id'],
        isNull,
      );
    });

    test('native incoming notification is posted only when GRID Chat is not ready', () {
      expect(
        IncomingCallService.shouldPostNativeIncomingNotification(
          circleConnectReady: true,
        ),
        isFalse,
      );
      expect(
        IncomingCallService.shouldPostNativeIncomingNotification(
          circleConnectReady: false,
        ),
        isTrue,
      );
    });

    test('IncomingCallService handles incoming call payload and cancellation', () {
      final service = IncomingCallService.instance;

      service.handleIncomingPayload(<String, dynamic>{
        'type': 'INCOMING_CALL',
        'call_id': 'call_999',
        'caller_id': '707',
        'caller_name': 'Pavan',
        'call_type': 'video',
      });

      expect(service.currentCall.value, isNotNull);
      expect(service.currentCall.value?.callId, 'call_999');
      expect(service.currentCall.value?.roomUrl, 'https://efactor.tech/index.php/grid-chat');

      // Cancellation
      service.handleIncomingPayload(<String, dynamic>{
        'type': 'CALL_CANCELLED',
        'call_id': 'call_999',
      });

      expect(service.currentCall.value, isNull);
    });

    test('registerDeviceTokenWithBackend posts correct JSON payload and auth headers', () async {
      final service = IncomingCallService.instance;
      http.Request? capturedRequest;

      final mockClient = MockClient((request) async {
        capturedRequest = request;
        return http.Response(jsonEncode(<String, dynamic>{'status': 'success'}), 200);
      });

      final success = await service.registerDeviceTokenWithBackend(
        backendUrl: 'https://efactor.tech/index.php/api/register_device_token',
        userId: '1234',
        deviceToken: 'mock_fcm_token_abc',
        platform: 'android',
        tokenType: 'fcm',
        accessToken: 'bearer_token_xyz',
        client: mockClient,
      );

      expect(success, isTrue);
      expect(capturedRequest, isNotNull);
      expect(capturedRequest!.url.toString(), 'https://efactor.tech/index.php/api/register_device_token');
      expect(capturedRequest!.headers['Authorization'], 'Bearer bearer_token_xyz');
      expect(capturedRequest!.headers['Content-Type'], 'application/json');

      final body = jsonDecode(capturedRequest!.body) as Map<String, dynamic>;
      expect(body['user_id'], '1234');
      expect(body['device_token'], 'mock_fcm_token_abc');
      expect(body['platform'], 'android');
      expect(body['token_type'], 'fcm');
    });

    test('syncDeviceTokenOnLogin caches credentials and triggers backend token sync', () async {
      final service = IncomingCallService.instance;
      http.Request? capturedRequest;

      final mockClient = MockClient((request) async {
        capturedRequest = request;
        return http.Response(jsonEncode(<String, dynamic>{'status': 'ok'}), 200);
      });

      service.setDeviceToken('token_from_fcm');
      final result = await service.syncDeviceTokenOnLogin(
        userId: '888',
        accessToken: 'access_jwt_123',
        client: mockClient,
      );

      expect(result, isTrue);
      expect(service.activeUserId, 888);
      expect(service.activeAccessToken, 'access_jwt_123');
      expect(capturedRequest, isNotNull);

      final body = jsonDecode(capturedRequest!.body) as Map<String, dynamic>;
      expect(body['user_id'], '888');
      expect(body['device_token'], 'token_from_fcm');
    });

    test('unregisterDeviceTokenOnLogout sends unregister action and clears session', () async {
      final service = IncomingCallService.instance;
      http.Request? capturedRequest;

      final mockClient = MockClient((request) async {
        capturedRequest = request;
        return http.Response(jsonEncode(<String, dynamic>{'status': 'ok'}), 200);
      });

      service.activeUserId = 999;
      service.activeAccessToken = 'logout_jwt';

      final ok = await service.unregisterDeviceTokenOnLogout(
        client: mockClient,
      );

      expect(ok, isTrue);
      expect(service.activeUserId, isNull);
      expect(service.activeAccessToken, isNull);
      expect(capturedRequest, isNotNull);

      final body = jsonDecode(capturedRequest!.body) as Map<String, dynamic>;
      expect(body['action'], 'unregister_device_token');
      expect(body['user_id'], '999');
    });

    group('logout deletes the push token (GC-12)', () {
      late int deleteCalls;

      setUp(() {
        deleteCalls = 0;
        IncomingCallService.instance.deletePushTokenOverride = () async {
          deleteCalls++;
        };
      });

      tearDown(() {
        IncomingCallService.instance.deletePushTokenOverride = null;
      });

      test('unregisters with the old token, then deletes it', () async {
        final service = IncomingCallService.instance;
        String? sentToken;
        final mockClient = MockClient((request) async {
          sentToken = (jsonDecode(request.body) as Map)['device_token'] as String?;
          // The token must still be present while the unregister is sent.
          expect(deleteCalls, 0);
          return http.Response('{"status":"ok"}', 200);
        });
        service.setDeviceToken('old_token');
        service.activeUserId = 716;

        await service.unregisterDeviceTokenOnLogout(client: mockClient);

        expect(sentToken, 'old_token');
        expect(deleteCalls, 1);
        expect(service.deviceTokenForTesting, isNull);
      });

      test('still deletes the token when the unregister request fails',
          () async {
        final service = IncomingCallService.instance;
        final mockClient = MockClient((_) async => throw Exception('offline'));
        service.setDeviceToken('old_token');
        service.activeUserId = 716;

        final ok =
            await service.unregisterDeviceTokenOnLogout(client: mockClient);

        expect(ok, isFalse);
        expect(deleteCalls, 1);
        expect(service.deviceTokenForTesting, isNull);
      });

      test('still deletes the token when no user is known', () async {
        final service = IncomingCallService.instance;
        service.setDeviceToken('old_token');
        service.activeUserId = null;

        final ok = await service.unregisterDeviceTokenOnLogout();

        expect(ok, isFalse);
        expect(deleteCalls, 1);
        expect(service.deviceTokenForTesting, isNull);
      });

      test('a failing delete does not break logout', () async {
        final service = IncomingCallService.instance;
        service.deletePushTokenOverride = () async => throw Exception('fcm');
        final mockClient =
            MockClient((_) async => http.Response('{"status":"ok"}', 200));
        service.setDeviceToken('old_token');
        service.activeUserId = 716;

        final ok =
            await service.unregisterDeviceTokenOnLogout(client: mockClient);

        expect(ok, isTrue);
        expect(service.deviceTokenForTesting, isNull);
      });

      test('next login registers the new token, not the deleted one',
          () async {
        final service = IncomingCallService.instance;
        await service.unregisterDeviceTokenOnLogout(
          userId: '716',
          client: MockClient((_) async => http.Response('{}', 200)),
        );
        final sent = <String?>[];
        final mockClient = MockClient((request) async {
          sent.add((jsonDecode(request.body) as Map)['device_token'] as String?);
          return http.Response('{"status":"ok"}', 200);
        });

        await service.syncDeviceTokenOnLogin(
          userId: '716',
          accessToken: 'jwt',
          tokenOverride: 'fresh_token',
          client: mockClient,
        );

        expect(sent, isNotEmpty);
        expect(sent, everyElement('fresh_token'));
      });
    });

    test('declineCall posts native_action decline payload to backend when action_token is present', () async {
      final service = IncomingCallService.instance;
      http.Request? capturedRequest;

      final mockClient = MockClient((request) async {
        capturedRequest = request;
        return http.Response(jsonEncode(<String, dynamic>{'status': 'ok'}), 200);
      });

      final call = IncomingCallData.fromJson(<String, dynamic>{
        'call_id': 'call_777',
        'caller_grid_id': 'GRID-444',
        'caller_name': 'Alice',
        'action_token': 'tok_777',
      });

      await service.declineCall(
        call,
        rejectApiUrl: 'https://efactor.tech/api/call_action',
        client: mockClient,
      );

      expect(capturedRequest, isNotNull);
      final body = jsonDecode(capturedRequest!.body) as Map<String, dynamic>;
      expect(body['action'], 'decline');
      expect(body['action_token'], 'tok_777');
    });

    test('registerDeviceTokenWithBackend synchronizes FCM token with grid-chat native-token endpoint using Bearer auth', () async {
      final service = IncomingCallService.instance;
      final requests = <http.Request>[];

      final mockClient = MockClient((request) async {
        requests.add(request);
        return http.Response(jsonEncode(<String, dynamic>{'status': 'ok'}), 200);
      });

      final success = await service.registerDeviceTokenWithBackend(
        userId: '54321',
        deviceToken: 'device_token_fcm_999',
        platform: 'android',
        tokenType: 'fcm',
        accessToken: 'user_active_access_token_abc',
        client: mockClient,
      );

      expect(success, isTrue);
      final nativeTokenReq = requests.firstWhere(
        (r) => r.url.path.contains('/grid-chat/api/push/native-token'),
      );
      expect(nativeTokenReq.headers['Authorization'], 'Bearer user_active_access_token_abc');
      final body = jsonDecode(nativeTokenReq.body) as Map<String, dynamic>;
      expect(body['user_id'], '54321');
      expect(body['device_token'], 'device_token_fcm_999');
      expect(body['platform'], 'android');
      expect(body['token_type'], 'fcm');
    });
  });

  group('full-screen ring (pendingRing)', () {
    final call = IncomingCallData.fromJson(<String, dynamic>{
      'call_id': 'ring_1',
      'caller_name': 'Pavan',
      'call_type': 'video',
    });

    tearDown(() => IncomingCallService.instance.clearPendingRing());

    test('recordNotificationRing exposes the ring and notifies', () {
      final service = IncomingCallService.instance;
      var notified = 0;
      void listener() => notified++;
      service.pendingRingListenable.addListener(listener);
      addTearDown(() => service.pendingRingListenable.removeListener(listener));

      service.recordNotificationRing(call);
      expect(service.pendingRing?.callId, 'ring_1');
      expect(notified, 1);
    });

    test('an empty call_id is ignored', () {
      final service = IncomingCallService.instance;
      service.recordNotificationRing(
        IncomingCallData.fromJson(<String, dynamic>{'caller_name': 'X'}),
      );
      expect(service.pendingRing, isNull);
    });

    test('dismissCall clears the ring (caller cancelled / answered / declined)',
        () {
      final service = IncomingCallService.instance;
      service.recordNotificationRing(call);
      expect(service.pendingRing, isNotNull);
      service.dismissCall();
      expect(service.pendingRing, isNull);
    });
  });

  group('one phone, one installation_id (Circle Connect VoIP)', () {
    final uuid = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      FlutterSecureStorage.setMockInitialValues(<String, String>{});
    });

    test('FCM and VoIP registrations send the same stable id', () async {
      final service = IncomingCallService.instance;
      final bodies = <http.Request>[];
      final client = MockClient((request) async {
        bodies.add(request);
        return http.Response('{"status":"success","voip_token_saved":true}', 200);
      });

      await service.registerDeviceTokenWithBackend(
        backendUrl: 'https://efactor.tech/index.php/api/register_device_token',
        userId: '1234',
        deviceToken: 'fcm_abc',
        platform: 'ios',
        tokenType: 'fcm',
        accessToken: 'tok',
        client: client,
      );
      await service.registerVoipToken(
        token: 'ab' * 32,
        environment: 'sandbox',
        bundleId: 'com.efactor.sdui',
        appVersion: '1.0.0+5',
        client: client,
      );

      final fcmBody = jsonDecode(bodies.first.body) as Map<String, dynamic>;
      final fcmId = fcmBody['installation_id'] as String;
      expect(uuid.hasMatch(fcmId), isTrue);

      final voip = jsonDecode(bodies.last.body) as Map<String, dynamic>;
      expect(voip['installation_id'], fcmId);
      expect(voip['token_kind'], 'voip');
      expect(voip['platform'], 'ios');
      expect(voip['environment'], 'sandbox');
      expect(voip['app_version'], '1.0.0+5');
    });
  });
}

