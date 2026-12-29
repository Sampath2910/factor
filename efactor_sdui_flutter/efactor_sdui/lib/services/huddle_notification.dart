import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'call_lifecycle_tracker.dart';
import 'json_http.dart';
import 'professional_space_notification.dart';

/// GRID / Professional Space huddle pushes (data-only FCM), contract from the
/// GRID server team (29 Dec 2026):
///
/// - `HUDDLE_STARTED` with `ring == "1"`: ring (call-style notification on the
///   `grid_huddles` channel with Join / Decline).
/// - `HUDDLE_ENDED` / `HUDDLE_JOINED`: silent stop signals. Cancel the ring
///   whose tag is `grid_huddle_<channelId>`; never post anything.
/// - Everything else (`HUDDLE_INVITE`, `HUDDLE_STARTED` without `ring`) keeps
///   the normal Professional Space notification.
///
/// Every push carries `type = PROFESSIONAL_SPACE_EVENT`; the huddle kind is in
/// `event`.

/// Android channel for ringing huddles. Same sound setup as the Circle
/// Connect calls channel (ringtone audio usage).
const AndroidNotificationChannel kGridHuddlesChannel = AndroidNotificationChannel(
  'grid_huddles',
  'Huddles',
  description: 'Ringing alerts when a huddle starts in your Professional Space channels',
  importance: Importance.max,
  audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

/// A ring is auto-dismissed after this long if not answered, and a ring push
/// that arrives later than this (Doze delay) does not ring at all.
const Duration kHuddleRingTimeout = Duration(seconds: 60);

/// Posts a notification (test seam; production uses the plugin's `show`).
typedef HuddleShow = Future<void> Function(
  int id,
  String? title,
  String? body,
  NotificationDetails details, {
  String? payload,
});

/// Cancels a notification (test seam; production uses the plugin's `cancel`).
typedef HuddleCancel = Future<void> Function(int id, {String? tag});

class HuddlePush {
  HuddlePush._();

  static const String actionJoin = 'huddle_join';
  static const String actionDecline = 'huddle_decline';

  static const String eventStarted = 'HUDDLE_STARTED';
  static const String eventEnded = 'HUDDLE_ENDED';
  static const String eventJoined = 'HUDDLE_JOINED';

  static String _text(Map<String, dynamic> data, String key) {
    final value = data[key]?.toString().trim() ?? '';
    return value == 'null' ? '' : value;
  }

  /// The huddle event (`HUDDLE_STARTED`, ...) or '' when not a huddle push.
  static String eventOf(Map<String, dynamic> data) {
    if (_text(data, 'type').toUpperCase() != 'PROFESSIONAL_SPACE_EVENT') {
      return '';
    }
    final event = _text(data, 'event').toUpperCase();
    return event.startsWith('HUDDLE_') ? event : '';
  }

  static bool isHuddlePush(Map<String, dynamic> data) =>
      eventOf(data).isNotEmpty;

  /// `HUDDLE_STARTED` that should ring (`ring == "1"`, audience <= 20).
  static bool isRing(Map<String, dynamic> data) {
    if (eventOf(data) != eventStarted) return false;
    final ring = _text(data, 'ring').toLowerCase();
    return ring == '1' || ring == 'true';
  }

  /// Silent stop signal: the huddle ended, or this user joined elsewhere.
  static bool isStop(Map<String, dynamic> data) {
    final event = eventOf(data);
    return event == eventEnded || event == eventJoined;
  }

  /// Ring <-> stop key: the push `tag`, else `grid_huddle_<channel_id>`.
  static String tagOf(Map<String, dynamic> data) {
    final tag = _text(data, 'tag');
    if (tag.isNotEmpty) return tag;
    final channelId = _text(data, 'channel_id').isNotEmpty
        ? _text(data, 'channel_id')
        : _text(data, 'channelId');
    return channelId.isEmpty ? '' : 'grid_huddle_$channelId';
  }

  /// Same id the Professional Space notification uses for this tag, so a
  /// `HUDDLE_INVITE` (same tag) replaces the ring instead of stacking.
  static int notificationIdOf(String tag) => tag.hashCode.abs();

  /// `target_url` when it is an efactor.tech URL, else ''.
  static String targetUrlOf(Map<String, dynamic> data) {
    for (final key in const <String>['target_url', 'targetUrl', 'url']) {
      final url = _text(data, key);
      if (url.isNotEmpty) return isSafeEfactorUrl(url) ? url : '';
    }
    return '';
  }

  static String titleOf(Map<String, dynamic> data) {
    for (final key in const <String>['title', 'actor_name', 'channel_name']) {
      final value = _text(data, key);
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  static String bodyOf(Map<String, dynamic> data) {
    for (final key in const <String>['body', 'text', 'channel_name']) {
      final value = _text(data, key);
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  /// Android ringing notification: call category, looping ringtone
  /// (FLAG_INSISTENT), auto-dismissed after [kHuddleRingTimeout], Decline
  /// (no UI) and Join (opens the app on `target_url`).
  static NotificationDetails ringDetails(Map<String, dynamic> data) {
    final tag = tagOf(data);
    final title = titleOf(data);
    final body = bodyOf(data);
    final workspace = _text(data, 'workspace_name').isNotEmpty
        ? _text(data, 'workspace_name')
        : _text(data, 'team_name');
    return NotificationDetails(
      android: AndroidNotificationDetails(
        kGridHuddlesChannel.id,
        kGridHuddlesChannel.name,
        channelDescription: kGridHuddlesChannel.description,
        icon: 'ic_notification',
        importance: Importance.max,
        priority: Priority.max,
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.call,
        tag: tag.isEmpty ? null : tag,
        ongoing: true,
        autoCancel: true,
        timeoutAfter: kHuddleRingTimeout.inMilliseconds,
        color: const Color(0xFF0284C7),
        ticker: title,
        // Notification.FLAG_INSISTENT: loop the ringtone until handled.
        additionalFlags: Int32List.fromList(<int>[4]),
        styleInformation: BigTextStyleInformation(
          body,
          contentTitle: title,
          summaryText: workspace.isEmpty ? null : workspace,
        ),
        actions: const <AndroidNotificationAction>[
          AndroidNotificationAction(
            actionDecline,
            'Decline',
            icon: DrawableResourceAndroidBitmap('ic_notification'),
            showsUserInterface: false,
            cancelNotification: true,
          ),
          AndroidNotificationAction(
            actionJoin,
            'Join',
            icon: DrawableResourceAndroidBitmap('ic_notification'),
            showsUserInterface: true,
            cancelNotification: true,
          ),
        ],
      ),
    );
  }

  /// Cancels the ring (and any Professional Space stack) for this huddle.
  static Future<void> cancelRing(
    Map<String, dynamic> data, {
    required HuddleCancel cancel,
  }) async {
    final tag = tagOf(data);
    if (tag.isEmpty) return;
    final id = notificationIdOf(tag);
    try {
      await cancel(id, tag: tag);
      await cancel(id);
    } catch (e) {
      logDebug('[Huddle] cancel failed tag=$tag: $e');
    }
    await ProfessionalSpaceNotifications.instance.clearTag(tag);
  }

  /// Handles a huddle push. Returns true when it was handled here (the caller
  /// must then stop); false lets the normal Professional Space notification
  /// show it (invites, big channels, iOS rings, late or busy rings).
  static Future<bool> handlePush(
    Map<String, dynamic> data, {
    required HuddleShow show,
    required HuddleCancel cancel,
    bool hasNotificationBlock = false,
    DateTime? sentTime,
    DateTime? now,
    TargetPlatform? platform,
    Future<bool> Function()? isOngoingCall,
    Future<bool> Function(String tag)? isRenderedNatively,
  }) async {
    if (!isHuddlePush(data)) return false;

    if (isStop(data)) {
      logDebug('[Huddle] ${eventOf(data)} -> stop ring tag=${tagOf(data)}');
      await cancelRing(data, cancel: cancel);
      return true;
    }

    if (!isRing(data)) return false;
    // The system tray already shows a push with a notification block.
    if (hasNotificationBlock) return true;
    // Android only: iPhone rings come through VoIP / CallKit (server side).
    if ((platform ?? defaultTargetPlatform) != TargetPlatform.android) {
      return false;
    }
    final tag = tagOf(data);
    if (tag.isEmpty) return false;

    final current = now ?? DateTime.now();
    if (sentTime != null && current.difference(sentTime) > kHuddleRingTimeout) {
      logDebug('[Huddle] ring arrived late; showing it without ringing');
      return false;
    }
    final busy = isOngoingCall ?? CallLifecycleTracker.isOngoingCallActive;
    try {
      if (await busy()) {
        logDebug('[Huddle] ongoing call; showing the huddle without ringing');
        return false;
      }
    } catch (_) {}

    // Android: already rung natively the moment the push arrived
    // (NativeHuddleRing.kt), before this isolate started. Don't ring twice.
    if (await (isRenderedNatively ?? wasRenderedNatively)(tag)) {
      logDebug('[Huddle] already rung natively tag=$tag');
      return true;
    }

    final payload = <String, dynamic>{...data, 'tag': tag};
    await show(
      notificationIdOf(tag),
      titleOf(data),
      bodyOf(data),
      ringDetails(data),
      payload: jsonEncode(payload),
    );
    logDebug('[Huddle] ringing tag=$tag');
    return true;
  }

  /// Written by NativeHuddleRing.kt before it posts the ring.
  static String nativeMarkerKey(String tag) => 'efactor_native_huddle_$tag';

  /// True when the native side rang this huddle in the last ring window.
  static Future<bool> wasRenderedNatively(String tag) async {
    if (tag.isEmpty) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final ts = prefs.getInt(nativeMarkerKey(tag));
      if (ts == null) return false;
      final age = DateTime.now().millisecondsSinceEpoch - ts;
      return age >= 0 && age < kHuddleRingTimeout.inMilliseconds;
    } catch (_) {
      return false;
    }
  }

  /// Production [handlePush] on a flutter_local_notifications plugin.
  static Future<bool> handleOnPlugin(
    FlutterLocalNotificationsPlugin plugin,
    Map<String, dynamic> data, {
    bool hasNotificationBlock = false,
    DateTime? sentTime,
  }) {
    return handlePush(
      data,
      show: (id, title, body, details, {payload}) =>
          plugin.show(id, title, body, details, payload: payload),
      cancel: (id, {tag}) => plugin.cancel(id, tag: tag),
      hasNotificationBlock: hasNotificationBlock,
      sentTime: sentTime,
    );
  }
}
