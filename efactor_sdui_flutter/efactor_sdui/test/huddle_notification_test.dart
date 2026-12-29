import 'dart:convert';

import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/huddle_notification.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Huddle pushes (GRID server contract, 29 Dec 2026): ring with Join /
/// Decline, stop on HUDDLE_ENDED / HUDDLE_JOINED, everything else unchanged.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const targetUrl = 'https://efactor.tech/index.php/grid/team?huddle=c1';

  Map<String, dynamic> push(String event, {bool ring = false}) =>
      <String, dynamic>{
        'type': 'PROFESSIONAL_SPACE_EVENT',
        'event': event,
        if (ring) 'ring': '1',
        if (ring) 'channel': 'grid_huddles',
        'tag': 'grid_huddle_c1',
        'target_url': targetUrl,
        'channel_id': 'c1',
        'huddle_id': 'h1',
        'workspace_name': 'Test workspace',
        'channel_name': '#test',
        'actor_name': 'Test host',
        'title': 'Huddle in #test',
        'body': 'Test host started a huddle',
      };

  late List<Map<String, dynamic>> shown;
  late List<Map<String, dynamic>> cancelled;

  Future<void> show(int id, String? title, String? body,
      NotificationDetails details,
      {String? payload}) async {
    shown.add(<String, dynamic>{
      'id': id,
      'title': title,
      'body': body,
      'details': details,
      'payload': payload,
    });
  }

  Future<void> cancel(int id, {String? tag}) async {
    cancelled.add(<String, dynamic>{'id': id, 'tag': tag});
  }

  Future<bool> handle(
    Map<String, dynamic> data, {
    bool hasNotificationBlock = false,
    DateTime? sentTime,
    DateTime? now,
    TargetPlatform platform = TargetPlatform.android,
    bool busy = false,
  }) =>
      HuddlePush.handlePush(
        data,
        show: show,
        cancel: cancel,
        hasNotificationBlock: hasNotificationBlock,
        sentTime: sentTime,
        now: now,
        platform: platform,
        isOngoingCall: () async => busy,
      );

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    shown = <Map<String, dynamic>>[];
    cancelled = <Map<String, dynamic>>[];
  });

  group('classification', () {
    test('ring only for HUDDLE_STARTED with ring "1"', () {
      expect(HuddlePush.isRing(push('HUDDLE_STARTED', ring: true)), isTrue);
      expect(HuddlePush.isRing(push('HUDDLE_STARTED')), isFalse);
      expect(HuddlePush.isRing(push('HUDDLE_INVITE')), isFalse);
    });

    test('HUDDLE_ENDED and HUDDLE_JOINED are stop signals', () {
      expect(HuddlePush.isStop(push('HUDDLE_ENDED')), isTrue);
      expect(HuddlePush.isStop(push('HUDDLE_JOINED')), isTrue);
      expect(HuddlePush.isStop(push('HUDDLE_STARTED', ring: true)), isFalse);
    });

    test('needs type PROFESSIONAL_SPACE_EVENT and a HUDDLE_ event', () {
      expect(
        HuddlePush.isHuddlePush(<String, dynamic>{'event': 'HUDDLE_ENDED'}),
        isFalse,
      );
      expect(
        HuddlePush.isHuddlePush(<String, dynamic>{
          'type': 'PROFESSIONAL_SPACE_EVENT',
          'event': 'POST_LIKED',
        }),
        isFalse,
      );
    });

    test('tag falls back to grid_huddle_<channel_id>', () {
      final data = push('HUDDLE_ENDED')..remove('tag');
      expect(HuddlePush.tagOf(data), 'grid_huddle_c1');
    });

    test('target URL must be efactor.tech', () {
      expect(HuddlePush.targetUrlOf(push('HUDDLE_STARTED')), targetUrl);
      final bad = push('HUDDLE_STARTED')
        ..['target_url'] = 'https://example.com/grid/team?huddle=c1';
      expect(HuddlePush.targetUrlOf(bad), '');
    });
  });

  group('ring', () {
    test('Android: rings on grid_huddles with Decline and Join', () async {
      expect(await handle(push('HUDDLE_STARTED', ring: true)), isTrue);
      expect(shown, hasLength(1));
      final post = shown.single;
      expect(post['id'], HuddlePush.notificationIdOf('grid_huddle_c1'));
      expect(post['title'], 'Huddle in #test');
      expect(post['body'], 'Test host started a huddle');

      final android = (post['details'] as NotificationDetails).android!;
      expect(android.channelId, 'grid_huddles');
      expect(android.tag, 'grid_huddle_c1');
      expect(android.category, AndroidNotificationCategory.call);
      expect(android.timeoutAfter, kHuddleRingTimeout.inMilliseconds);
      expect(android.additionalFlags, contains(4));
      expect(
        android.actions!.map((a) => a.id),
        <String>[HuddlePush.actionDecline, HuddlePush.actionJoin],
      );
      expect(android.actions!.first.showsUserInterface, isFalse);
      expect(android.actions!.last.showsUserInterface, isTrue);

      final payload = jsonDecode(post['payload'] as String) as Map;
      expect(payload['target_url'], targetUrl);
      expect(payload['type'], 'PROFESSIONAL_SPACE_EVENT');
    });

    test('no ring: big channel, invite, iOS, notification block', () async {
      expect(await handle(push('HUDDLE_STARTED')), isFalse);
      expect(await handle(push('HUDDLE_INVITE')), isFalse);
      expect(
        await handle(push('HUDDLE_STARTED', ring: true),
            platform: TargetPlatform.iOS),
        isFalse,
      );
      expect(
        await handle(push('HUDDLE_STARTED', ring: true),
            hasNotificationBlock: true),
        isTrue,
      );
      expect(shown, isEmpty);
    });

    test('a ring delivered late does not ring', () async {
      final now = DateTime(2026, 12, 29, 12);
      expect(
        await handle(
          push('HUDDLE_STARTED', ring: true),
          sentTime: now.subtract(const Duration(minutes: 5)),
          now: now,
        ),
        isFalse,
      );
      expect(
        await handle(
          push('HUDDLE_STARTED', ring: true),
          sentTime: now.subtract(const Duration(seconds: 5)),
          now: now,
        ),
        isTrue,
      );
      expect(shown, hasLength(1));
    });

    test('no ring during an ongoing call', () async {
      expect(await handle(push('HUDDLE_STARTED', ring: true), busy: true),
          isFalse);
      expect(shown, isEmpty);
    });
  });

  group('stop', () {
    for (final event in <String>['HUDDLE_ENDED', 'HUDDLE_JOINED']) {
      test('$event cancels the ring and posts nothing', () async {
        expect(await handle(push(event)), isTrue);
        expect(shown, isEmpty);
        final id = HuddlePush.notificationIdOf('grid_huddle_c1');
        expect(
          cancelled.any((c) => c['id'] == id && c['tag'] == 'grid_huddle_c1'),
          isTrue,
        );
      });
    }

    test('stop is handled on iOS too (no stray notification)', () async {
      expect(await handle(push('HUDDLE_ENDED'), platform: TargetPlatform.iOS),
          isTrue);
      expect(shown, isEmpty);
      expect(cancelled, isNotEmpty);
    });
  });

  group('cold start', () {
    tearDown(GridInAppWebViewPage.clearPendingTargetUrl);

    test('sets the huddle page as the first screen', () {
      expect(GridInAppWebViewPage.setPendingTargetUrl(targetUrl), isTrue);
      expect(GridInAppWebViewPage.pendingTargetUrl, targetUrl);
    });

    test('rejects a non-efactor URL', () {
      expect(
        GridInAppWebViewPage.setPendingTargetUrl('https://example.com/x'),
        isFalse,
      );
      expect(GridInAppWebViewPage.pendingTargetUrl, isNull);
    });
  });
}
