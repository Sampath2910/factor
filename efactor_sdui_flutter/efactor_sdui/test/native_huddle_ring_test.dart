import 'dart:convert';

import 'package:efactor_sdui/grid_sdui/grid_in_app_webview_page.dart';
import 'package:efactor_sdui/services/huddle_notification.dart';
import 'package:efactor_sdui/services/native_call_ring.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const ringPush = <String, dynamic>{
  'type': 'PROFESSIONAL_SPACE_EVENT',
  'event': 'HUDDLE_STARTED',
  'ring': '1',
  'channel_id': '42',
  'title': 'Design huddle',
  'target_url': 'https://efactor.tech/index.php/grid/huddle/42',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<int> shown;

  Future<bool> handle({required bool rungNatively}) => HuddlePush.handlePush(
        Map<String, dynamic>.from(ringPush),
        show: (id, title, body, NotificationDetails details,
                {String? payload}) async =>
            shown.add(id),
        cancel: (id, {tag}) async {},
        platform: TargetPlatform.android,
        isOngoingCall: () async => false,
        isRenderedNatively: (_) async => rungNatively,
      );

  setUp(() {
    shown = <int>[];
    SharedPreferences.setMockInitialValues(<String, Object>{});
    GridInAppWebViewPage.clearPendingTargetUrl();
  });

  group('no double ring with the native huddle ring', () {
    test('native already rang: Flutter posts nothing', () async {
      expect(await handle(rungNatively: true), isTrue);
      expect(shown, isEmpty);
    });

    test('not rung natively: Flutter rings as before', () async {
      expect(await handle(rungNatively: false), isTrue);
      expect(shown, hasLength(1));
    });

    test('native marker: fresh counts, old is ignored', () async {
      final key = HuddlePush.nativeMarkerKey('grid_huddle_42');
      SharedPreferences.setMockInitialValues(<String, Object>{
        key: DateTime.now().millisecondsSinceEpoch,
      });
      expect(await HuddlePush.wasRenderedNatively('grid_huddle_42'), isTrue);
      SharedPreferences.setMockInitialValues(<String, Object>{
        key: DateTime.now()
            .subtract(const Duration(minutes: 2))
            .millisecondsSinceEpoch,
      });
      expect(await HuddlePush.wasRenderedNatively('grid_huddle_42'), isFalse);
    });
  });

  group('Join on the native huddle ring', () {
    Map<String, String> join(Map<String, dynamic> data) => <String, String>{
          'action': 'huddle_join',
          'payload': jsonEncode(data),
        };

    test('cold start: the huddle opens as the first screen', () async {
      await NativeCallRing.handleLaunch(join(ringPush), warm: false);
      expect(GridInAppWebViewPage.pendingTargetUrl,
          'https://efactor.tech/index.php/grid/huddle/42');
    });

    test('a non-eFactor URL opens nothing', () async {
      await NativeCallRing.handleLaunch(
        join(<String, dynamic>{
          ...ringPush,
          'target_url': 'https://evil.example/huddle',
        }),
        warm: false,
      );
      expect(GridInAppWebViewPage.pendingTargetUrl, isNull);
    });

    test('reads the push data from the launch', () {
      expect(NativeCallRing.dataFrom(join(ringPush))['channel_id'], '42');
      expect(NativeCallRing.dataFrom(<String, String>{'payload': 'x'}), isEmpty);
    });
  });
}
