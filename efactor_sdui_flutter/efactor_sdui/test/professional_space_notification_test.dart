import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/push_notification_bootstrap.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Professional Space (GRID) Push Detection', () {
    test('isProfessionalSpacePush identifies PROFESSIONAL_SPACE_EVENT type', () {
      expect(
        isProfessionalSpacePush({'type': 'PROFESSIONAL_SPACE_EVENT'}),
        isTrue,
      );
      expect(
        isProfessionalSpacePush({'type': 'professional_space_event'}),
        isTrue,
      );
      expect(
        isProfessionalSpacePush({'event': 'PROFESSIONAL_SPACE_EVENT'}),
        isTrue,
      );
    });

    test('isProfessionalSpacePush identifies grid_activity channel', () {
      expect(
        isProfessionalSpacePush({'channel': 'grid_activity'}),
        isTrue,
      );
      expect(
        isProfessionalSpacePush({
          'type': 'POST_LIKE',
          'channel': 'grid_activity',
          'post_id': '582',
        }),
        isTrue,
      );
    });

    test('isProfessionalSpacePush identifies target_url containing /grid', () {
      expect(
        isProfessionalSpacePush({
          'target_url': 'https://efactor.tech/index.php/grid?post=582',
        }),
        isTrue,
      );
      expect(
        isProfessionalSpacePush({
          'target_url': 'https://efactor.tech/index.php/grid/messaging?user=7',
        }),
        isTrue,
      );
    });

    test('isProfessionalSpacePush excludes Circle Connect chat and activity', () {
      expect(
        isProfessionalSpacePush({
          'type': 'CHAT_MESSAGE',
          'conversation_id': '42',
          'channel': 'messages',
          'target_url': 'https://efactor.tech/index.php/grid-chat?conversation=42',
        }),
        isFalse,
      );
      expect(
        isProfessionalSpacePush({
          'type': 'ACTIVITY',
          'channel': 'mentions',
          'url': 'https://efactor.tech/index.php/grid-chat?open=activity',
        }),
        isFalse,
      );
    });
  });

  group('Professional Space Notification Channel', () {
    test('kGridActivityChannel is correctly defined with High importance', () {
      expect(kGridActivityChannel.id, equals('grid_activity'));
      expect(kGridActivityChannel.name, equals('Professional Space'));
      expect(
        kGridActivityChannel.description,
        equals(
          'Notifications for posts, comments, connections, and activity in Professional Space',
        ),
      );
      expect(kGridActivityChannel.importance, equals(Importance.high));
      expect(kGridActivityChannel.playSound, isTrue);
      expect(kGridActivityChannel.enableVibration, isTrue);
    });
  });

  group('URL Safety Validation', () {
    test('isSafeEfactorUrl validates efactor.tech hosts and blocks others', () {
      expect(isSafeEfactorUrl('https://efactor.tech/index.php/grid?post=582'), isTrue);
      expect(isSafeEfactorUrl('https://efactor.tech/index.php/grid/messaging?user=7'), isTrue);
      expect(isSafeEfactorUrl('https://chat.efactor.tech/index.php/grid'), isTrue);
      expect(isSafeEfactorUrl('https://google.com'), isFalse);
      expect(isSafeEfactorUrl('https://efactor.tech.attacker.com'), isFalse);
      expect(isSafeEfactorUrl('javascript:alert(1)'), isFalse);
      expect(isSafeEfactorUrl(''), isFalse);
    });
  });

  group('Cold Start Target URL Latching', () {
    setUp(() {
      GridInAppWebViewPage.clearPendingTargetUrl();
    });

    tearDown(() {
      GridInAppWebViewPage.clearPendingTargetUrl();
    });

    test('loadTargetUrl stores pending URL and notifies listeners on cold start', () async {
      const targetUrl = 'https://efactor.tech/index.php/grid?post=582';
      expect(GridInAppWebViewPage.pendingTargetUrl, isNull);

      var notifiedCount = 0;
      void listener() {
        notifiedCount++;
      }

      GridInAppWebViewPage.pendingTargetUrlListenable.addListener(listener);

      final accepted = await GridInAppWebViewPage.loadTargetUrl(targetUrl);
      expect(accepted, isTrue);
      expect(GridInAppWebViewPage.pendingTargetUrl, equals(targetUrl));
      expect(notifiedCount, greaterThan(0));

      GridInAppWebViewPage.clearPendingTargetUrl();
      expect(GridInAppWebViewPage.pendingTargetUrl, isNull);

      GridInAppWebViewPage.pendingTargetUrlListenable.removeListener(listener);
    });

    test('loadTargetUrl blocks malicious non-efactor URLs from latching', () async {
      const maliciousUrl = 'https://malicious-site.com/steal-token';
      final accepted = await GridInAppWebViewPage.loadTargetUrl(maliciousUrl);
      expect(accepted, isFalse);
      expect(GridInAppWebViewPage.pendingTargetUrl, isNull);
    });
  });

  group('Professional Space DM vs Team Notification Contract', () {
    test('classifies grid_dm / professional_dm and grid_team / team before chat fallback', () {
      final dmPayload = <String, dynamic>{
        'type': 'NEW_MESSAGE',
        'source': 'grid_dm',
        'destination': 'grid_dm',
        'destination_label': 'Direct Message',
        'sender_id': '123',
        'conversation_id': '456',
        'message_id': '789',
        'title': 'Sender Name',
        'body': 'DM preview',
        'target_url': '/index.php/grid/messages?conversation_id=456',
      };
      expect(
        classifyProfessionalSpaceNotification(dmPayload),
        ProfessionalSpaceNotificationKind.dm,
      );
      expect(isProfessionalSpacePush(dmPayload), isTrue);

      expect(
        classifyProfessionalSpaceNotification(<String, dynamic>{
          'type': 'NEW_MESSAGE',
          'destination': 'professional_dm',
          'conversation_id': '99',
          'message_id': '100',
        }),
        ProfessionalSpaceNotificationKind.dm,
      );

      final teamPayload = <String, dynamic>{
        'type': 'NEW_MESSAGE',
        'source': 'grid_team',
        'destination': 'grid_team',
        'destination_label': 'Team - Workspace Name - Channel Name',
        'sender_id': '123',
        'team_id': '10',
        'team_name': 'Workspace Name',
        'channel_id': '21',
        'channel_name': 'general',
        'message_id': '790',
        'title': 'Sender Name',
        'body': 'Team preview',
        'target_url': '/index.php/grid/team?workspace_id=10&channel_id=21',
      };
      expect(
        classifyProfessionalSpaceNotification(teamPayload),
        ProfessionalSpaceNotificationKind.team,
      );
      expect(isProfessionalSpacePush(teamPayload), isTrue);

      expect(
        classifyProfessionalSpaceNotification(<String, dynamic>{
          'type': 'NEW_MESSAGE',
          'destination': 'team',
          'team_id': '10',
          'channel_id': '21',
        }),
        ProfessionalSpaceNotificationKind.team,
      );
    });

    test('produces separate tags and destination_label subText for DM and Team', () {
      final dmSpec = buildProfessionalSpaceNotificationSpec(<String, dynamic>{
        'type': 'NEW_MESSAGE',
        'source': 'grid_dm',
        'destination_label': 'Direct Message',
        'sender_id': '123',
        'conversation_id': '456',
        'message_id': '789',
        'title': 'Sender Name',
        'body': 'DM text',
        'target_url': '/index.php/grid/messages?conversation_id=456',
      });

      final teamSpec = buildProfessionalSpaceNotificationSpec(<String, dynamic>{
        'type': 'NEW_MESSAGE',
        'source': 'grid_team',
        'destination_label': 'Team - Workspace Name - general',
        'sender_id': '123',
        'team_id': '10',
        'channel_id': '21',
        'message_id': '790',
        'title': 'Sender Name',
        'body': 'Team text',
        'target_url': '/index.php/grid/team?workspace_id=10&channel_id=21',
      });

      expect(dmSpec.subText, equals('Direct Message'));
      expect(teamSpec.subText, equals('Team - Workspace Name - general'));
      expect(dmSpec.tag, equals('grid_dm_456'));
      expect(teamSpec.tag, equals('grid_team_10_21_123'));
      expect(dmSpec.tag, isNot(equals(teamSpec.tag)));
      expect(dmSpec.notificationId, isNot(equals(teamSpec.notificationId)));
      expect(
        dmSpec.targetUrl,
        equals('https://efactor.tech/index.php/grid/messages?conversation_id=456'),
      );
      expect(
        teamSpec.targetUrl,
        equals('https://efactor.tech/index.php/grid/team?workspace_id=10&channel_id=21'),
      );
    });

    test('notification taps route DM and Team exact URLs and reject unsafe URLs', () async {
      final loaded = <String>[];
      Future<bool> captureUrl(String url) async {
        loaded.add(url);
        return true;
      }

      // Team notification tap
      final teamHandled = await routeProfessionalSpaceNotificationTap(
        <String, dynamic>{
          'type': 'NEW_MESSAGE',
          'source': 'grid_team',
          'team_id': '10',
          'channel_id': '21',
          'target_url': '/index.php/grid/team?workspace_id=10&channel_id=21',
        },
        loadTargetUrl: captureUrl,
      );
      expect(teamHandled, isTrue);
      expect(
        loaded,
        equals(const <String>[
          'https://efactor.tech/index.php/grid/team?workspace_id=10&channel_id=21',
        ]),
      );

      // DM notification tap
      loaded.clear();
      final dmHandled = await routeProfessionalSpaceNotificationTap(
        <String, dynamic>{
          'type': 'NEW_MESSAGE',
          'source': 'grid_dm',
          'conversation_id': '456',
          'target_url': '/index.php/grid/messages?conversation_id=456',
        },
        loadTargetUrl: captureUrl,
      );
      expect(dmHandled, isTrue);
      expect(
        loaded,
        equals(const <String>[
          'https://efactor.tech/index.php/grid/messages?conversation_id=456',
        ]),
      );

      // Unsafe external URL stays rejected
      loaded.clear();
      final unsafeHandled = await routeProfessionalSpaceNotificationTap(
        <String, dynamic>{
          'type': 'NEW_MESSAGE',
          'source': 'grid_team',
          'target_url': 'https://evil.example.com/phish',
        },
        loadTargetUrl: captureUrl,
      );
      expect(unsafeHandled, isTrue);
      expect(loaded, isEmpty);

      final unsafeSpec = buildProfessionalSpaceNotificationSpec(<String, dynamic>{
        'source': 'grid_dm',
        'conversation_id': '456',
        'target_url': 'https://evil.example.com/phish',
      });
      expect(unsafeSpec.targetUrl, isEmpty);
      expect(unsafeSpec.payloadMap['target_url'], isEmpty);
    });
  });
}

