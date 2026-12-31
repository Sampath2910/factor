import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/push_notification_bootstrap.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('call notification buttons (Circle Connect No. 2)', () {
    test('a tapped call button is recognised', () {
      for (final a in <String>['answer', 'decline', 'callback', 'message']) {
        expect(
            callNotificationAction(<String, dynamic>{'call_id': 'c1', 'actionId': a}),
            a);
      }
    });

    test('body tap, unknown button or no call: not a call button', () {
      expect(callNotificationAction(<String, dynamic>{'call_id': 'c1'}), isNull);
      expect(
          callNotificationAction(<String, dynamic>{'call_id': 'c1', 'actionId': 'reply'}),
          isNull);
      expect(callNotificationAction(<String, dynamic>{'actionId': 'answer'}), isNull);
    });

    test("the server's category names have the same buttons as the app's", () {
      final byId = {
        for (final c in kDarwinNotificationCategories) c.identifier: c,
      };
      List<String> ids(String category) =>
          byId[category]!.actions.map((a) => a.identifier).toList();
      expect(ids('INCOMING_CALL'), ids('calls_category'));
      expect(ids('MISSED_CALL'), ids('missed_calls_category'));
      expect(ids('INCOMING_CALL'), <String>['decline', 'answer']);
      expect(ids('MISSED_CALL'), <String>['callback', 'message']);
      // Locked chats stay without buttons.
      expect(byId['messages_locked_category']!.actions, isEmpty);
    });
  });

  group('Back from a shared Reel (Circle Connect No. 7.1)', () {
    test('only the real Reels page counts as Reels', () {
      expect(GridInAppWebViewPage.isReelsPageUrl('https://efactor.tech/grid-chat/reels'), isTrue);
      expect(GridInAppWebViewPage.isReelsPageUrl('https://efactor.tech/index.php/grid-chat/reels/'), isTrue);
      expect(GridInAppWebViewPage.isReelsPageUrl('https://efactor.tech/grid_chat/reels'), isTrue);
      expect(GridInAppWebViewPage.isReelsPageUrl('https://efactor.tech/grid-chat/chat/12'), isFalse);
      expect(GridInAppWebViewPage.isReelsPageUrl('https://efactor.tech/grid-chat/reels/55'), isFalse);
      expect(GridInAppWebViewPage.isReelsPageUrl('https://efactor.tech/grid-chat?reel=1'), isFalse);
      expect(GridInAppWebViewPage.isReelsPageUrl(null), isFalse);
    });
  });
}
