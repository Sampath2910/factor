import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'call_lifecycle_tracker.dart';
import 'circle_connect_channel.dart';
import 'circle_connect_device_key_store.dart';
import 'circle_connect_contacts_service.dart';
import 'field_tracker_integration.dart';
import 'grid_chat_message_notification.dart';
import 'grid_notifications_service.dart';
import 'message_banner.dart';
import 'grid_unread_counts_service.dart';
import 'huddle_notification.dart';
import 'incoming_call_service.dart';
import 'native_call_ring.dart';
import 'grid_huddle_voip.dart';
import 'locked_call_mode.dart';
import 'json_http.dart';
import 'ongoing_call_service.dart';
import 'professional_space_notification.dart';
import '../auth_sdui/auth_secure_storage.dart';
import '../grid_sdui/grid_in_app_webview_page.dart';
import '../grid_sdui/grid_live_location_service.dart';

export 'professional_space_notification.dart'
    show
        ProfessionalSpaceMessageLine,
        ProfessionalSpaceNotifications,
        ProfessionalSpacePushSpec,
        isSafeEfactorUrl,
        kGridActivityChannel;

/// Call notification channel configured with system default ringtone and USAGE_NOTIFICATION_RINGTONE.
const AndroidNotificationChannel kCallsChannel = AndroidNotificationChannel(
  'grid_calls_v4',
  'Incoming calls',
  description: 'Alerts for incoming Circle Connect calls',
  importance: Importance.max,
  playSound: true,
  enableVibration: true,
  enableLights: true,
  audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
);

/// Message notification channel configured with system message sound.
const AndroidNotificationChannel kMessagesChannel = AndroidNotificationChannel(
  'grid_messages_v4',
  'Messages',
  description: 'Circle Connect chat message notifications',
  importance: Importance.max,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);


/// Circle Connect Notification Channel Groups
const AndroidNotificationChannelGroup kGroupGridChatMessages =
    AndroidNotificationChannelGroup(
  'grid_chat_messages',
  'GRID Chat messages',
  description: 'Messages, calls, and chat alerts from Circle Connect',
);

const AndroidNotificationChannelGroup kGroupGridChatActivity =
    AndroidNotificationChannelGroup(
  'grid_chat_activity',
  'GRID Chat activity',
  description:
      'Activity, mentions, reactions, and social updates from Circle Connect',
);

/// Group 1: GRID Chat messages
const AndroidNotificationChannel kChannelMessages = AndroidNotificationChannel(
  'messages',
  'Messages',
  groupId: 'grid_chat_messages',
  description: 'Circle Connect direct chat messages',
  importance: Importance.max,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelGroupMessages =
    AndroidNotificationChannel(
  'group_messages',
  'Group messages',
  groupId: 'grid_chat_messages',
  description: 'Circle Connect group chat messages',
  importance: Importance.max,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelCalls = AndroidNotificationChannel(
  'calls',
  'Calls',
  groupId: 'grid_chat_messages',
  description: 'Circle Connect incoming voice and video calls',
  importance: Importance.max,
  audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelMissedCalls =
    AndroidNotificationChannel(
  'missed_calls',
  'Missed calls',
  groupId: 'grid_chat_messages',
  description: 'Circle Connect missed call notifications',
  importance: Importance.high,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

/// Group 2: GRID Chat activity
const AndroidNotificationChannel kChannelMentions = AndroidNotificationChannel(
  'mentions',
  'Mentions',
  groupId: 'grid_chat_activity',
  description: 'Mentions in moments, comments, and posts',
  importance: Importance.high,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelComments = AndroidNotificationChannel(
  'comments',
  'Comments',
  groupId: 'grid_chat_activity',
  description: 'Comments and replies on your moments and posts',
  importance: Importance.defaultImportance,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelLikes = AndroidNotificationChannel(
  'likes',
  'Likes & reactions',
  groupId: 'grid_chat_activity',
  description: 'Likes and reactions on your moments and messages',
  importance: Importance.defaultImportance,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelLive = AndroidNotificationChannel(
  'live',
  'Live videos',
  groupId: 'grid_chat_activity',
  description: 'Live video broadcasts from people you follow',
  importance: Importance.defaultImportance,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelChannels = AndroidNotificationChannel(
  'channels',
  'Channel posts & followers',
  groupId: 'grid_chat_activity',
  description: 'Posts and follower updates from subscribed channels',
  importance: Importance.defaultImportance,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelGroups = AndroidNotificationChannel(
  'groups',
  'Groups (added / admin)',
  groupId: 'grid_chat_activity',
  description: 'Group additions, admin alerts, and group invites',
  importance: Importance.defaultImportance,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelLocation = AndroidNotificationChannel(
  'location',
  'Live location',
  groupId: 'grid_chat_activity',
  description: 'Live location sharing updates from contacts',
  importance: Importance.defaultImportance,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelPolls = AndroidNotificationChannel(
  'polls',
  'Polls',
  groupId: 'grid_chat_activity',
  description: 'Poll alerts and voting results',
  importance: Importance.defaultImportance,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

const AndroidNotificationChannel kChannelContacts = AndroidNotificationChannel(
  'contacts',
  'Contacts joined',
  groupId: 'grid_chat_activity',
  description: 'Alerts when your phone contacts join Circle Connect',
  importance: Importance.defaultImportance,
  playSound: true,
  enableVibration: true,
  enableLights: true,
);

/// Map of all Circle Connect channel IDs to their definitions.
const Map<String, AndroidNotificationChannel> kCircleConnectChannels = {
  'messages': kChannelMessages,
  'group_messages': kChannelGroupMessages,
  'calls': kChannelCalls,
  'missed_calls': kChannelMissedCalls,
  'mentions': kChannelMentions,
  'comments': kChannelComments,
  'likes': kChannelLikes,
  'live': kChannelLive,
  'channels': kChannelChannels,
  'groups': kChannelGroups,
  'location': kChannelLocation,
  'polls': kChannelPolls,
  'contacts': kChannelContacts,
};

/// Resolves the effective Android notification channel id from push data key `channel`.
String resolveCircleConnectChannelId(String? rawChannel,
    {String fallback = 'mentions'}) {
  final clean = rawChannel?.trim().toLowerCase();
  if (clean == null || clean.isEmpty) return fallback;
  if (kCircleConnectChannels.containsKey(clean)) return clean;
  return fallback;
}


/// Rewrites relative `/...` notification URLs to absolute efactor.tech URLs,
/// in place. A relative URL has an empty host, so [isSafeEfactorUrl] would
/// otherwise reject it and the tap would be dropped.
void normalizeRelativeNotificationUrls(Map<String, dynamic> data) {
  for (final key in const <String>['url', 'target_url', 'targetUrl']) {
    final value = data[key]?.toString().trim();
    if (value != null && value.startsWith('/')) {
      data[key] = 'https://efactor.tech$value';
    }
  }
}

/// Stable key used to suppress a notification tap delivered by both the iOS
/// native bridge and FirebaseMessaging. Empty when nothing identifying is
/// present (then the caller does not dedup).
String notificationTapDedupKey(Map<String, dynamic> data) {
  final fcm =
      (data['_fcm_message_id'] ?? data['gcm.message_id'] ?? '').toString().trim();
  final conv =
      (data['conversation_id'] ?? data['conversationId'] ?? '').toString().trim();
  final msg =
      (data['message_id'] ?? data['messageId'] ?? '').toString().trim();
  final action = (data['actionId'] ?? '').toString().trim();
  return [fcm, conv, msg, action].where((s) => s.isNotEmpty).join('|');
}

/// The call button tapped on a call notification (`answer`, `decline`,
/// `callback`, `message`), or null for a body tap / any other notification.
String? callNotificationAction(Map<String, dynamic> data) {
  final callId = (data['call_id'] ?? data['callId'] ?? '').toString().trim();
  if (callId.isEmpty) return null;
  final action = (data['actionId'] ?? '').toString().trim();
  const known = <String>{'answer', 'decline', 'callback', 'message'};
  return known.contains(action) ? action : null;
}

/// Notification category for Professional Space / GRID payloads.
enum ProfessionalSpaceNotificationKind { dm, team, activity }

/// Resolved presentation and deep-link contract for a Professional Space push.
class ProfessionalSpaceNotificationSpec {
  const ProfessionalSpaceNotificationSpec({
    required this.kind,
    required this.title,
    required this.body,
    required this.subText,
    required this.targetUrl,
    required this.tag,
    required this.notificationId,
    required this.payloadMap,
  });

  final ProfessionalSpaceNotificationKind kind;
  final String title;
  final String body;
  final String? subText;
  final String targetUrl;
  final String tag;
  final int notificationId;
  final Map<String, dynamic> payloadMap;
}

/// Classifies an FCM payload as Professional Space DM, GRID Team, or generic
/// Professional Space activity, prioritizing explicit `source`/`destination`
/// markers before generic fallbacks.
ProfessionalSpaceNotificationKind? classifyProfessionalSpaceNotification(
  Map<String, dynamic> data,
) {
  final source = (data['source'] ?? '').toString().trim().toLowerCase();
  final destination =
      (data['destination'] ?? '').toString().trim().toLowerCase();

  for (final marker in <String>[source, destination]) {
    if (marker == 'grid_dm' || marker == 'professional_dm') {
      return ProfessionalSpaceNotificationKind.dm;
    }
    if (marker == 'grid_team' || marker == 'team') {
      return ProfessionalSpaceNotificationKind.team;
    }
  }

  if (GridChatMessage.isGridChatMessage(data)) return null;

  final type = (data['type'] ?? data['event'] ?? '').toString().toUpperCase();
  if (type == 'PROFESSIONAL_SPACE_EVENT') {
    return ProfessionalSpaceNotificationKind.activity;
  }
  final channel = (data['channel'] ?? '').toString().toLowerCase();
  if (channel == 'grid_activity') {
    return ProfessionalSpaceNotificationKind.activity;
  }
  final targetUrl =
      (data['target_url'] ?? data['targetUrl'] ?? '').toString().trim();
  if (targetUrl.contains('/grid') && !targetUrl.contains('/grid-chat')) {
    return ProfessionalSpaceNotificationKind.activity;
  }
  return null;
}

/// Checks whether an FCM push payload represents a Professional Space (GRID) event.
bool isProfessionalSpacePush(Map<String, dynamic> data) =>
    classifyProfessionalSpaceNotification(data) != null;

/// Normalizes and validates a Professional Space notification `target_url`.
/// Returns an empty string when no valid `efactor.tech` URL is present.
String resolveProfessionalSpaceTargetUrl(Map<String, dynamic> data) {
  final normalized = Map<String, dynamic>.from(data);
  normalizeRelativeNotificationUrls(normalized);
  final raw = (normalized['target_url'] ??
          normalized['targetUrl'] ??
          normalized['url'] ??
          '')
      .toString()
      .trim();
  if (raw.isEmpty || !isSafeEfactorUrl(raw)) {
    return '';
  }
  return raw;
}

/// Builds the notification display metadata, safe deep link, and tag for a
/// Professional Space / Team / DM payload.
ProfessionalSpaceNotificationSpec buildProfessionalSpaceNotificationSpec(
  Map<String, dynamic> data, {
  RemoteNotification? notification,
}) {
  final normalized = Map<String, dynamic>.from(data);
  normalizeRelativeNotificationUrls(normalized);

  final kind = classifyProfessionalSpaceNotification(normalized) ??
      ProfessionalSpaceNotificationKind.activity;
  final rawTitle = (notification?.title ??
          normalized['title'] ??
          normalized['actor_name'] ??
          'Professional Space')
      .toString()
      .trim();
  final title = rawTitle.isNotEmpty ? rawTitle : 'Professional Space';
  final body = (notification?.body ??
          normalized['body'] ??
          normalized['text'] ??
          normalized['message'] ??
          '')
      .toString()
      .trim();

  final rawDestinationLabel =
      (normalized['destination_label'] ?? '').toString().trim();
  final subText = rawDestinationLabel.isNotEmpty ? rawDestinationLabel : null;

  final targetUrl = resolveProfessionalSpaceTargetUrl(normalized);

  final explicitTag = (normalized['tag'] ?? '').toString().trim();
  final String tag;
  if (explicitTag.isNotEmpty) {
    tag = explicitTag;
  } else if (kind == ProfessionalSpaceNotificationKind.dm) {
    final convId =
        (normalized['conversation_id'] ?? normalized['conversationId'] ?? '')
            .toString()
            .trim();
    tag = convId.isNotEmpty ? 'grid_dm_$convId' : 'grid_dm';
  } else if (kind == ProfessionalSpaceNotificationKind.team) {
    final teamId = (normalized['team_id'] ??
            normalized['workspace_id'] ??
            normalized['workspaceId'] ??
            '')
        .toString()
        .trim();
    final channelId =
        (normalized['channel_id'] ?? normalized['channelId'] ?? '')
            .toString()
            .trim();
    final senderId =
        (normalized['sender_id'] ?? normalized['senderId'] ?? '')
            .toString()
            .trim();
    final parts = <String>[
      if (teamId.isNotEmpty) teamId,
      if (channelId.isNotEmpty) channelId,
      if (senderId.isNotEmpty) senderId,
    ];
    tag = parts.isNotEmpty ? 'grid_team_${parts.join('_')}' : 'grid_team';
  } else {
    final postId =
        (normalized['post_id'] ?? normalized['postId'] ?? '').toString().trim();
    tag = postId.isNotEmpty ? 'grid_post_$postId' : 'grid_activity';
  }

  final payloadMap = <String, dynamic>{
    ...normalized,
    if ((normalized['type'] ?? '').toString().trim().isEmpty)
      'type': 'PROFESSIONAL_SPACE_EVENT',
    'target_url': targetUrl,
    'targetUrl': targetUrl,
    'url': targetUrl,
    'tag': tag,
  };

  return ProfessionalSpaceNotificationSpec(
    kind: kind,
    title: title,
    body: body,
    subText: subText,
    targetUrl: targetUrl,
    tag: tag,
    notificationId: tag.hashCode.abs(),
    payloadMap: payloadMap,
  );
}

/// Routes a tapped Professional Space / Team / DM notification payload through
/// `isSafeEfactorUrl()` validation. Returns `true` when the payload belonged to
/// Professional Space (even if rejected due to an unsafe URL) so it never falls
/// through into Circle Connect chat routing.
Future<bool> routeProfessionalSpaceNotificationTap(
  Map<String, dynamic> data, {
  Future<bool> Function(String url)? loadTargetUrl,
}) async {
  final normalized = Map<String, dynamic>.from(data);
  normalizeRelativeNotificationUrls(normalized);

  final type =
      (normalized['type'] ?? normalized['event'] ?? '').toString().toUpperCase();
  final isProfSpace =
      type == 'PROFESSIONAL_SPACE_EVENT' || isProfessionalSpacePush(normalized);
  if (!isProfSpace) {
    return false;
  }

  final effectiveUrl = resolveProfessionalSpaceTargetUrl(normalized);
  if (effectiveUrl.isNotEmpty) {
    final loader = loadTargetUrl ?? GridInAppWebViewPage.loadTargetUrl;
    unawaited(loader(effectiveUrl));
  }
  return true;
}

/// Darwin notification categories providing interactive action buttons on iOS
/// (Answer/Decline on calls, inline text Reply + Mark as read on messages, and Stop on live location).
/// Answer / Decline on a ringing call. Decline has no `foreground` option:
/// on iPhone it is sent from Swift while the app stays closed.
List<DarwinNotificationAction> _callActions() => <DarwinNotificationAction>[
      DarwinNotificationAction.plain(
        'decline',
        'Decline',
        options: <DarwinNotificationActionOption>{
          DarwinNotificationActionOption.destructive,
        },
      ),
      DarwinNotificationAction.plain(
        'answer',
        'Answer',
        options: <DarwinNotificationActionOption>{
          DarwinNotificationActionOption.foreground,
        },
      ),
    ];

/// Call back / Message on a missed call (both open the app).
List<DarwinNotificationAction> _missedCallActions() =>
    <DarwinNotificationAction>[
      DarwinNotificationAction.plain(
        'callback',
        'Call back',
        options: <DarwinNotificationActionOption>{
          DarwinNotificationActionOption.foreground,
        },
      ),
      DarwinNotificationAction.plain(
        'message',
        'Message',
        options: <DarwinNotificationActionOption>{
          DarwinNotificationActionOption.foreground,
        },
      ),
    ];

List<DarwinNotificationCategory> get kDarwinNotificationCategories =>
    <DarwinNotificationCategory>[
      DarwinNotificationCategory(
        'calls_category',
        actions: _callActions(),
        options: <DarwinNotificationCategoryOption>{
          DarwinNotificationCategoryOption.hiddenPreviewShowTitle,
        },
      ),
      // The Circle Connect server's own category names for call pushes
      // (Circle Connect No. 2). The two app categories stay for the app's
      // own notifications.
      DarwinNotificationCategory(
        'INCOMING_CALL',
        actions: _callActions(),
        options: <DarwinNotificationCategoryOption>{
          DarwinNotificationCategoryOption.hiddenPreviewShowTitle,
        },
      ),
      DarwinNotificationCategory(
        'MISSED_CALL',
        actions: _missedCallActions(),
      ),
      DarwinNotificationCategory(
        'messages_category',
        actions: <DarwinNotificationAction>[
          DarwinNotificationAction.text(
            'reply',
            'Reply',
            buttonTitle: 'Send',
            placeholder: 'Type a reply...',
          ),
          DarwinNotificationAction.plain(
            'mark_as_read',
            'Mark as read',
          ),
          DarwinNotificationAction.plain(
            'mute',
            'Mute',
          ),
        ],
        options: <DarwinNotificationCategoryOption>{
          DarwinNotificationCategoryOption.hiddenPreviewShowTitle,
        },
      ),
      const DarwinNotificationCategory(
        'messages_locked_category',
        actions: <DarwinNotificationAction>[],
        options: <DarwinNotificationCategoryOption>{
          DarwinNotificationCategoryOption.hiddenPreviewShowTitle,
        },
      ),
      DarwinNotificationCategory(
        'missed_calls_category',
        actions: _missedCallActions(),
      ),
      DarwinNotificationCategory(
        'live_location_category',
        actions: <DarwinNotificationAction>[
          DarwinNotificationAction.plain(
            'stop_live_location',
            'Stop Sharing',
            options: <DarwinNotificationActionOption>{
              DarwinNotificationActionOption.destructive,
            },
          ),
        ],
      ),
    ];

/// Background notification response handler (runs in background isolate).
@pragma('vm:entry-point')
void notificationTapBackground(NotificationResponse response) async {
  WidgetsFlutterBinding.ensureInitialized();
  final actionId = response.actionId ?? '';
  if (actionId == 'stop_live_location') {
    await GridLiveLocationService.instance.stopAll(postStop: true);
    return;
  }

  final payload = response.payload;
  if (payload == null || payload.isEmpty) return;

  try {
    final data = jsonDecode(payload) as Map<String, dynamic>;
    final actionId = response.actionId ?? '';

    // Huddle Decline: the button already removed the ring (cancelNotification);
    // a channel ring has no server state to update.
    if (actionId == HuddlePush.actionDecline) {
      return;
    }

    if (actionId == 'decline') {
      final call = IncomingCallData.fromJson(data);
      if (call.callId.isNotEmpty) {
        await CallLifecycleTracker.markCallFinished(call.callId);
      }
      await IncomingCallService.instance.declineCall(call);
    } else if (actionId == 'answer') {
      final call = IncomingCallData.fromJson(data);
      if (call.callId.isNotEmpty) {
        await CallLifecycleTracker.markCallFinished(call.callId);
      }
    } else if (actionId == 'mark_as_read') {
      await handleMarkAsReadFromNotification(data);
      final convId = (data['conversation_id'] ?? data['conversationId'] ?? '')
          .toString()
          .trim();
      if (convId.isNotEmpty) {
        final notifPlugin = FlutterLocalNotificationsPlugin();
        final notifId = GridChatMessage.notificationIdForConversation(convId);
        final tag = (data['tag'] ?? 'conv-$convId').toString().trim();
        await notifPlugin.cancel(notifId, tag: tag);
        await notifPlugin.cancel(notifId);
        await GridChatMessageNotifications.instance.clearConversation(
          convId,
          notifPlugin,
        );
      }
    } else if (actionId == 'reply') {
      final replyText = (response.input ?? '').trim();
      final convId = (data['conversation_id'] ?? data['conversationId'] ?? '')
          .toString()
          .trim();
      final msgId =
          (data['message_id'] ?? data['messageId'] ?? '').toString().trim();
      if (replyText.isNotEmpty && convId.isNotEmpty) {
        final notifPlugin = FlutterLocalNotificationsPlugin();
        final result = await CircleConnectDeviceKeyStore.instance.sendReply(
          conversationId: convId,
          messageId: msgId,
          text: replyText,
          targetUrl: data['url']?.toString(),
        );
        if (result.statusCode == 403) {
          await showReplyErrorNotification(
            notifPlugin,
            conversationId: convId,
            errorMessage:
                result.errorMessage ?? 'Action not allowed or contact blocked.',
          );
        } else {
          final notifId = GridChatMessage.notificationIdForConversation(convId);
          final tag = (data['tag'] ?? 'conv-$convId').toString().trim();
          await notifPlugin.cancel(notifId, tag: tag);
          await notifPlugin.cancel(notifId);
          await GridChatMessageNotifications.instance.clearConversation(
            convId,
            notifPlugin,
          );
        }
      } else if (convId.isNotEmpty) {
        await GridChatMessageNotifications.instance.storePendingOpen(
          conversationId: convId,
          compose: true,
          needsJs: false,
        );
      }
    } else if (actionId == 'mute') {
      final convId = (data['conversation_id'] ?? data['conversationId'] ?? '')
          .toString()
          .trim();
      if (convId.isNotEmpty) {
        final notifPlugin = FlutterLocalNotificationsPlugin();
        await CircleConnectDeviceKeyStore.instance.muteChat(
          conversationId: convId,
          targetUrl: data['url']?.toString(),
        );
        final notifId = GridChatMessage.notificationIdForConversation(convId);
        final tag = (data['tag'] ?? 'conv-$convId').toString().trim();
        await notifPlugin.cancel(notifId, tag: tag);
        await notifPlugin.cancel(notifId);
        await GridChatMessageNotifications.instance.clearConversation(
          convId,
          notifPlugin,
        );
      }
    }
  } catch (e) {
    debugPrint('[PushBootstrap] notificationTapBackground error: $e');
  }
}

/// Handles a silent `NOTIFICATION_CLEAR` data push (multi-device tray sync,
/// Circle Connect spec §4). When any of the user's other devices reads/replies/
/// opens a chat, the server fans out this silent push to the rest; on receipt we
/// cancel the conversation notification this device previously posted (keyed by
/// `tag = conv-<id>`). It carries no banner — never show any UI for it.
///
/// Returns true when the push was a NOTIFICATION_CLEAR (and was handled), so the
/// caller can stop processing. Pass an already-initialized [plugin] (foreground);
/// when omitted (background isolate), a minimal plugin is initialized here.
Future<bool> handleNotificationClear(
  Map<String, dynamic> data, {
  FlutterLocalNotificationsPlugin? plugin,
}) async {
  final type = (data['type'] ?? data['event'] ?? '').toString().toUpperCase();
  if (type != 'NOTIFICATION_CLEAR') return false;

  final convId = (data['conversation_id'] ??
          data['conversationId'] ??
          data['chat_id'] ??
          data['chatId'] ??
          '')
      .toString()
      .trim();
  if (convId.isEmpty) return true; // handled: nothing to cancel

  try {
    final p = plugin ?? FlutterLocalNotificationsPlugin();
    if (plugin == null) {
      // Background isolate: the plugin is not yet initialized here.
      const androidInit = AndroidInitializationSettings('ic_notification');
      try {
        await p.initialize(
          const InitializationSettings(
            android: androidInit,
            iOS: DarwinInitializationSettings(),
          ),
        );
      } catch (e) {
        debugPrint('[PushBootstrap] local notifications initialize failed: $e');
      }
    }
    final notifId = GridChatMessage.notificationIdForConversation(convId);
    final tag = (data['tag'] ?? 'conv-$convId').toString().trim();
    await p.cancel(notifId, tag: tag.isNotEmpty ? tag : null);
    await p.cancel(notifId);
    await GridChatMessageNotifications.instance.clearConversation(convId, p);
    debugPrint(
        '[PushBootstrap] NOTIFICATION_CLEAR handled for conv=$convId tag=$tag');
  } catch (e) {
    debugPrint('[PushBootstrap] handleNotificationClear error: $e');
  }
  return true;
}

/// Top-level FCM background handler (must stay top-level for the isolate).
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();

  final data = Map<String, dynamic>.from(message.data);
  final type = (data['type'] ?? data['event'] ?? '').toString().toUpperCase();

  // Silent GPS field-tracking start/stop command. Queued to disk here (the
  // background isolate cannot drive the main-isolate tracker); applied on next
  // resume. Never post a notification.
  if (type == 'FIELD_TRACKING') {
    await FieldTrackerIntegration.instance.handlePush(data, foreground: false);
    return;
  }

  // Multi-device tray sync (spec §4): a silent NOTIFICATION_CLEAR means another
  // of the user's devices handled this conversation. Cancel our notification and
  // stop — no delivery report, no banner.
  if (type == 'NOTIFICATION_CLEAR') {
    await handleNotificationClear(data);
    return;
  }

  // Silent GRID_SYNC re-sync nudge: never post a notification. When the app is
  // backgrounded/closed there is no live webview reachable from this isolate to
  // forward into (and the next open re-syncs anyway), so just ignore it.
  if (type == 'GRID_SYNC') {
    return;
  }

  // 1. CRITICAL: Extract conversation_id and message_id and fire delivery report
  // IMMEDIATELY on line 1 of the background isolate, in parallel with all other work.
  // This ensures the server registers message delivery and flips the sender's tick
  // to grey double-tick (✓✓) within 1-2 seconds even if channel setup or notification
  // building takes time.
  final convId = (data['conversation_id'] ??
          data['conversationId'] ??
          data['chat_id'] ??
          data['chatId'] ??
          '')
      .toString()
      .trim();
  final msgId = (data['message_id'] ??
          data['messageId'] ??
          data['msg_id'] ??
          data['msgId'] ??
          '')
      .toString()
      .trim();
  final targetUrl =
      (data['url'] ?? data['target_url'] ?? data['targetUrl'])?.toString();

  final isProfSpace = isProfessionalSpacePush(data);
  final isMessagePush = !isProfSpace &&
      convId.isNotEmpty &&
      msgId.isNotEmpty &&
      (GridChatMessage.isGridChatMessage(data) ||
          type == 'NEW_MESSAGE' ||
          type == 'MESSAGE' ||
          type == 'CHAT_MESSAGE' ||
          data.containsKey('conversation_id') ||
          data.containsKey('conversationId'));

  final Future<bool>? deliveryFuture = isMessagePush
      ? CircleConnectDeviceKeyStore.instance.sendDelivered(
          conversationId: convId,
          messageId: msgId,
          targetUrl: targetUrl,
        )
      : null;

  // Explicit, un-swallowable terminal diagnostic banner
  logDebug('''
========================================================================
[FCM_DEBUG] >>> BACKGROUND FCM MESSAGE ARRIVED ON ANDROID! <<<
Message ID: ${message.messageId}
Detected Event/Type: $type
ConvId: $convId | MsgId: $msgId | IsMessagePush: $isMessagePush
Data Payload: $data
System Notification Tray Payload: ${message.notification?.title} | ${message.notification?.body}
========================================================================
''');

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
  } catch (e) {
    debugPrint('[PushBootstrap] Background Firebase.initializeApp: $e');
  }

  await PushNotificationBootstrap.refreshActiveChannels();

  final plugin = FlutterLocalNotificationsPlugin();
  const androidInit = AndroidInitializationSettings('ic_notification');
  await plugin.initialize(
    InitializationSettings(
      android: androidInit,
      iOS: DarwinInitializationSettings(
        notificationCategories: kDarwinNotificationCategories,
      ),
    ),
    onDidReceiveNotificationResponse: (response) {
      notificationTapBackground(response);
    },
    onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
  );

  final android = plugin.resolvePlatformSpecificImplementation<
      AndroidFlutterLocalNotificationsPlugin>();
  await android?.createNotificationChannelGroup(kGroupGridChatMessages);
  await android?.createNotificationChannelGroup(kGroupGridChatActivity);
  for (final channel in kCircleConnectChannels.values) {
    await android?.createNotificationChannel(channel);
  }
  await android?.createNotificationChannel(kGridActivityChannel);
  await android?.createNotificationChannel(kGridHuddlesChannel);

  // Clean up legacy channels asynchronously in the background so it never blocks delivery or display
  unawaited(() async {
    for (final oldId in const [
      'grid_calls',
      'grid_calls_v2',
      'grid_calls_v3',
      'grid_calls_v4',
      'grid_calls_v5',
      'grid_calls_v6',
      'grid_calls_v7',
      'grid_calls_v8',
      'grid_calls_v9',
      'grid_calls_v10',
      'grid_messages',
      'grid_messages_v2',
      'grid_messages_v3',
      'grid_messages_v4',
      'grid_messages_v5',
      'grid_messages_v6',
      'grid_messages_v7',
      'grid_messages_v8',
      'grid_messages_v9',
      'grid_messages_v10',
    ]) {
      try {
        await android?.deleteNotificationChannel(oldId);
      } catch (_) {}
    }
  }());

  if (!isProfSpace && (isMessagePush || GridChatMessage.isGridChatMessage(data))) {
    // 2. Present notification locally without waiting for HTTP
    await GridChatMessageNotifications.instance.present(
      plugin,
      data,
      appResumed: false,
    );

    // 3. Keep background isolate alive until delivery HTTP call completes
    if (deliveryFuture != null) {
      try {
        final ok = await deliveryFuture;
        logDebug('[FCM_DEBUG] Background sendDelivered completed: success=$ok');
      } catch (e) {
        logDebug('[FCM_DEBUG] Background sendDelivered error: $e');
      }
    }
    return;
  }

  // Huddle ring (Join / Decline) and its silent stop pushes. Invites and big
  // channels fall through to the normal Professional Space notification.
  if (await HuddlePush.handleOnPlugin(
    plugin,
    data,
    hasNotificationBlock: message.notification != null,
    sentTime: message.sentTime,
  )) {
    return;
  }

  if (type == 'ACTIVITY') {
    logDebug(
      '[FCM_DEBUG] ACTIVITY push received in background; rendering notification: $data',
    );
    await showActivityNotificationOnPlugin(plugin, data);
    return;
  }

  if (isProfessionalSpacePush(data)) {
    if (message.notification != null) {
      // Professional Space (GRID) visible block: Android/iOS OS system notification tray
      // automatically displays the notification using the notification block.
      // Do NOT build a duplicate notification in onBackgroundMessage.
      logDebug(
        '[FCM_DEBUG] Professional Space push has system notification block; OS tray handles display.',
      );
      return;
    }
    // Option B: Server sent data-only message (message.notification == null).
    // The app builds the ONE visible GRID notification itself.
    logDebug(
      '[FCM_DEBUG] Professional Space data-only push received in background; rendering single GRID notification: $data',
    );
    await showProfessionalSpaceNotification(plugin, data: data);
    return;
  }

  final callId =
      (data['call_id'] ?? data['callId'] ?? data['id'] ?? '').toString().trim();

  // A1. Check the type before treating a push as a call.
  // If endTypes contains type: stop the ring, cancel notification for this call_id,
  // and show "Missed call" only for MISSED_CALL.
  if (CallLifecycleTracker.kEndCallTypes.contains(type)) {
    logDebug(
        '[FCM_DEBUG] End call event ($type) received in background for callId: $callId');
    if (callId.isNotEmpty) {
      await CallLifecycleTracker.markCallFinished(callId);
      await plugin.cancel(callId.hashCode.abs());
    }
    if (type == 'MISSED_CALL' || type == 'CALL_MISSED') {
      final call = IncomingCallData.fromJson(data);
      await showMissedCallNotificationOnPlugin(plugin, call, rawData: data);
    }
    return;
  }

  final isChatMessage =
      type == 'CHAT_MESSAGE' || type == 'MESSAGE' || type == 'NEW_MESSAGE';

  // A1. Only ringTypes. Never treat as call merely because of call_id in payload!
  final isCall =
      !isChatMessage && CallLifecycleTracker.kRingCallTypes.contains(type);

  if (isCall) {
    // A2. Never ring again for a call that's already over.
    if (callId.isNotEmpty &&
        await CallLifecycleTracker.isCallFinished(callId)) {
      logDebug(
          '[FCM_DEBUG] Suppressing background incoming call: callId $callId is already finished.');
      return;
    }

    // A2. While OngoingCallService has an active call, don't start the ring and don't post a ringing notification.
    if (await CallLifecycleTracker.isOngoingCallActive()) {
      logDebug(
          '[FCM_DEBUG] Suppressing background incoming call: an ongoing call is currently active.');
      return;
    }

    // Android: already rung natively the moment the push arrived (and the
    // `ringing` receipt sent), before this isolate started. Don't ring twice.
    if (await NativeCallRing.wasRenderedNatively(callId)) {
      logDebug(
          '[FCM_DEBUG] Incoming call already rung natively; skipping Flutter ring (callId: $callId)');
      return;
    }

    final call = IncomingCallData.fromJson(data);
    logDebug(
        '[FCM_DEBUG] Rendering background incoming call notification for caller: ${call.callerName} (callId: ${call.callId})');
    if (call.actionToken.isNotEmpty) {
      unawaited(IncomingCallService.postNativeAction(
        action: 'ringing',
        actionToken: call.actionToken,
        roomUrl: call.roomUrl,
      ));
    }
    await showIncomingCallNotificationOnPlugin(plugin, call, rawData: data);
    return;
  }

  // Chat message or notification payload
  logDebug('[FCM_DEBUG] Rendering chat message notification: $data');
  await showMessageNotificationOnPlugin(plugin, data,
      notification: message.notification);
}

/// Posts ringing call notification with FLAG_INSISTENT, 45s timeout, and Answer/Decline buttons.
Future<void> showIncomingCallNotificationOnPlugin(
  FlutterLocalNotificationsPlugin plugin,
  IncomingCallData call, {
  Map<String, dynamic>? rawData,
}) async {
  final payload =
      rawData != null ? jsonEncode(rawData) : jsonEncode(call.toJson());
  final notifId = (call.callId.isNotEmpty
          ? call.callId.hashCode
          : DateTime.now().millisecondsSinceEpoch ~/ 1000)
      .abs();
  final callSubtitle = call.body.isNotEmpty
      ? call.body
      : (call.isVideo ? 'Incoming video call' : 'Incoming voice call');

  final rawChannel = rawData?['channel']?.toString();
  final channelId =
      resolveCircleConnectChannelId(rawChannel, fallback: kChannelCalls.id);
  final targetChannel = kCircleConnectChannels[channelId] ?? kChannelCalls;

  await plugin.show(
    notifId,
    call.callerName,
    callSubtitle,
    NotificationDetails(
      android: AndroidNotificationDetails(
        targetChannel.id,
        targetChannel.name,
        channelDescription: targetChannel.description,
        icon: 'ic_notification',
        importance: Importance.max,
        priority: Priority.max,
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.call,
        fullScreenIntent: true,
        ongoing: true,
        autoCancel: true,
        timeoutAfter: 60000,
        color: const Color(0xFF0284C7),
        ticker: 'Incoming call from ${call.callerName}',
        additionalFlags: Int32List.fromList(
            [4]), // Notification.FLAG_INSISTENT loops ringtone
        styleInformation: BigTextStyleInformation(
          callSubtitle,
          htmlFormatBigText: true,
          contentTitle: call.callerName,
          htmlFormatContentTitle: true,
          summaryText: call.isVideo ? 'Video Call' : 'Voice Call',
          htmlFormatSummaryText: true,
        ),
        actions: const <AndroidNotificationAction>[
          AndroidNotificationAction(
            'decline',
            'Decline',
            icon: DrawableResourceAndroidBitmap('ic_notification'),
            showsUserInterface: false,
            cancelNotification: true,
          ),
          AndroidNotificationAction(
            'answer',
            'Answer',
            icon: DrawableResourceAndroidBitmap('ic_notification'),
            showsUserInterface: true,
            cancelNotification: true,
          ),
        ],
      ),
      iOS: const DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        sound: 'call_ringtone.aiff',
        interruptionLevel: InterruptionLevel.timeSensitive,
        categoryIdentifier: 'calls_category',
      ),
    ),
    payload: payload,
  );
}

/// Posts missed call notification with Call back and Message action buttons.
Future<void> showMissedCallNotificationOnPlugin(
  FlutterLocalNotificationsPlugin plugin,
  IncomingCallData call, {
  Map<String, dynamic>? rawData,
}) async {
  final notifId = (call.callId.isNotEmpty
          ? call.callId.hashCode
          : DateTime.now().millisecondsSinceEpoch ~/ 1000)
      .abs();
  // Cancel previous ringing notification with same callId
  await plugin.cancel(notifId);
  await plugin.cancel(call.callId.hashCode.abs());

  final payloadMap =
      rawData != null ? Map<String, dynamic>.from(rawData) : call.toJson();
  payloadMap['type'] = 'MISSED_CALL';

  final rawChannel = rawData?['channel']?.toString();
  final channelId = resolveCircleConnectChannelId(rawChannel,
      fallback: kChannelMissedCalls.id);
  final targetChannel =
      kCircleConnectChannels[channelId] ?? kChannelMissedCalls;

  final subtitle = call.body.isNotEmpty
      ? call.body
      : (call.isVideo ? 'Missed video call' : 'Missed voice call');

  await plugin.show(
    notifId,
    call.callerName,
    subtitle,
    NotificationDetails(
      android: AndroidNotificationDetails(
        targetChannel.id,
        targetChannel.name,
        channelDescription: targetChannel.description,
        icon: 'ic_notification',
        importance: targetChannel.importance,
        priority: Priority.high,
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.missedCall,
        autoCancel: true,
        color: const Color(0xFFEF4444),
        styleInformation: BigTextStyleInformation(
          subtitle,
          contentTitle: call.callerName,
          summaryText: 'Missed Call',
        ),
        actions: const <AndroidNotificationAction>[
          AndroidNotificationAction(
            'callback',
            'Call back',
            icon: DrawableResourceAndroidBitmap('ic_notification'),
            showsUserInterface: true,
            cancelNotification: true,
          ),
          AndroidNotificationAction(
            'message',
            'Message',
            icon: DrawableResourceAndroidBitmap('ic_notification'),
            showsUserInterface: true,
            cancelNotification: true,
          ),
        ],
      ),
      iOS: const DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        categoryIdentifier: 'missed_calls_category',
      ),
    ),
    payload: jsonEncode(payloadMap),
  );
}

/// Posts Professional Space (GRID) social activity or messaging notification
/// on the `grid_activity` channel with stacked `MessagingStyleInformation`.
Future<void> showProfessionalSpaceNotification(
  FlutterLocalNotificationsPlugin plugin, {
  required Map<String, dynamic> data,
  RemoteNotification? notification,
}) {
  return ProfessionalSpaceNotifications.instance.present(
    plugin,
    data: data,
    notificationTitle: notification?.title,
    notificationBody: notification?.body,
  );
}

/// Posts Circle Connect Activity notification (mentions, comments, likes, live, etc.)
/// on its designated notification channel with in-place tag replacement and avatar icon.
Future<void> showActivityNotificationOnPlugin(
  FlutterLocalNotificationsPlugin plugin,
  Map<String, dynamic> data, {
  RemoteNotification? notification,
}) async {
  final rawTitle = (notification?.title ?? data['title'] ?? 'Circle Connect')
      .toString()
      .trim();
  final title = rawTitle.isNotEmpty ? rawTitle : 'Circle Connect';
  final body = (notification?.body ?? data['body'] ?? data['message'] ?? '')
      .toString()
      .trim();
  final rawChannel = data['channel']?.toString();
  final channelId =
      resolveCircleConnectChannelId(rawChannel, fallback: 'mentions');
  final targetChannel = kCircleConnectChannels[channelId] ?? kChannelMentions;
  final tag = (data['tag'] ?? data['activity_id'] ?? '').toString().trim();
  final notifId = (tag.isNotEmpty
          ? tag.hashCode
          : (data['activity_id']?.hashCode ??
              DateTime.now().millisecondsSinceEpoch ~/ 1000))
      .abs();
  final avatarUrl = (data['actor_avatar'] ?? '').toString().trim();
  final rawUrl = (data['url'] ?? data['target_url'] ?? data['targetUrl'] ?? '')
      .toString()
      .trim();
  final targetUrl = rawUrl.isNotEmpty
      ? rawUrl
      : 'https://efactor.tech/index.php/grid-chat?open=activity';
  final unread = data['unread'];
  if (unread != null) {
    GridUnreadCountsService.instance.updateUnreadCount(unread);
  }

  ByteArrayAndroidBitmap? largeIconBitmap;
  if (avatarUrl.isNotEmpty && isSafeEfactorUrl(avatarUrl)) {
    try {
      final res = await http
          .get(Uri.parse(avatarUrl))
          .timeout(const Duration(seconds: 3));
      if (res.statusCode == 200 && res.bodyBytes.isNotEmpty) {
        largeIconBitmap = ByteArrayAndroidBitmap(res.bodyBytes);
      }
    } catch (_) {}
  }

  final isHigh = targetChannel.importance == Importance.max ||
      targetChannel.importance == Importance.high;

  final androidDetails = AndroidNotificationDetails(
    targetChannel.id,
    targetChannel.name,
    channelDescription: targetChannel.description,
    importance: targetChannel.importance,
    priority: isHigh ? Priority.high : Priority.defaultPriority,
    icon: 'ic_notification',
    largeIcon: largeIconBitmap,
    tag: tag.isNotEmpty ? tag : null,
    playSound: true,
    enableVibration: true,
    enableLights: true,
  );

  const iosDetails = DarwinNotificationDetails(
    presentAlert: true,
    presentBadge: true,
    presentSound: true,
  );

  final payloadMap = <String, dynamic>{
    'type': 'ACTIVITY',
    'url': targetUrl,
    'target_url': targetUrl,
    ...data,
  };

  await plugin.show(
    notifId,
    title,
    body,
    NotificationDetails(android: androidDetails, iOS: iosDetails),
    payload: jsonEncode(payloadMap),
  );
}

/// Posts chat message notification with inline Reply and Mark as read buttons.
Future<void> showMessageNotificationOnPlugin(
  FlutterLocalNotificationsPlugin plugin,
  Map<String, dynamic> data, {
  RemoteNotification? notification,
}) async {
  final convId =
      (data['conversation_id'] ?? data['conversationId'] ?? '').toString();
  final rawNotifId = int.tryParse(convId) ??
      (convId.isNotEmpty
          ? convId.hashCode
          : DateTime.now().millisecondsSinceEpoch ~/ 1000);
  final notifId = rawNotifId.abs();

  final isLocked = data['locked'] == true || data['locked'] == 'true';
  final isGroup =
      GridChatMessage.isTruthyFlag(data['is_group'] ?? data['isGroup']);
  final pushSenderName = (data['sender_name'] ??
          data['senderName'] ??
          data['name'] ??
          data['user_name'] ??
          data['sender'] ??
          '')
      .toString()
      .trim();
  // Android: a name the user saved in the phone's contacts replaces only
  // sender_name (1:1 title / group "Name: message"), found by sender_grid_id.
  // Never for locked chats. iPhone banners stay as the server sends them.
  final savedSenderName = (isLocked || defaultTargetPlatform != TargetPlatform.android)
      ? null
      : await CircleConnectContactsService.savedName(
          data['sender_grid_id'] ?? data['senderGridId']);
  final senderName = savedSenderName ?? pushSenderName;
  final groupTitle =
      (data['group_title'] ?? data['groupTitle'] ?? '').toString().trim();
  final rawTitle =
      (notification?.title ?? data['title'] ?? '').toString().trim();

  // For group messages (is_group = 1), title is group_title or title ("Test group").
  // On a 1:1 message notification (is_group = 0), the title should be just the sender's name.
  final effectiveTitle = isGroup
      ? (groupTitle.isNotEmpty
          ? groupTitle
          : (rawTitle.isNotEmpty
              ? rawTitle
              : (senderName.isNotEmpty ? senderName : 'Group Chat')))
      : (senderName.isNotEmpty
          ? senderName
          : (rawTitle.isNotEmpty ? rawTitle : 'Circle Connect'));

  final rawBody = notification?.body ??
      data['body'] ??
      data['message'] ??
      data['text'] ??
      data['content'];
  final msgType = (data['msg_type'] ??
          data['msgType'] ??
          data['message_type'] ??
          data['messageType'] ??
          'text')
      .toString()
      .trim()
      .toLowerCase();

  final baseBody = (rawBody != null && rawBody.toString().trim().isNotEmpty)
      ? rawBody.toString().trim()
      : _defaultBodyForMessageType(msgType);

  // For group messages, show line like WhatsApp: "Pavan Nagapuri: message".
  final effectiveBody = (isGroup && senderName.isNotEmpty)
      ? (baseBody.toLowerCase().startsWith('${senderName.toLowerCase()}:')
          ? baseBody
          : '$senderName: $baseBody')
      : baseBody;

  final rawChannel = data['channel']?.toString();
  final channelId = rawChannel != null && rawChannel.trim().isNotEmpty
      ? resolveCircleConnectChannelId(
          rawChannel,
          fallback: isGroup ? kChannelGroupMessages.id : kChannelMessages.id,
        )
      : (isGroup ? kChannelGroupMessages.id : kChannelMessages.id);
  final targetChannel = kCircleConnectChannels[channelId] ??
      (isGroup ? kChannelGroupMessages : kChannelMessages);

  if (isLocked) {
    await plugin.show(
      notifId,
      'Circle Connect',
      'New message',
      NotificationDetails(
        android: AndroidNotificationDetails(
          targetChannel.id,
          targetChannel.name,
          channelDescription: targetChannel.description,
          icon: 'ic_notification',
          importance: targetChannel.importance,
          priority: Priority.high,
          visibility: NotificationVisibility.public,
          autoCancel: true,
          color: const Color(0xFF0284C7),
          styleInformation: const BigTextStyleInformation(
            'New message',
            contentTitle: 'Circle Connect',
            summaryText: 'Locked Content',
          ),
        ),
        iOS: const DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
          categoryIdentifier: 'messages_locked_category',
        ),
      ),
      payload: jsonEncode(data),
    );
    return;
  }

  await plugin.show(
    notifId,
    effectiveTitle,
    effectiveBody,
    NotificationDetails(
      android: AndroidNotificationDetails(
        targetChannel.id,
        targetChannel.name,
        channelDescription: targetChannel.description,
        icon: 'ic_notification',
        importance: targetChannel.importance,
        priority: Priority.high,
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.message,
        autoCancel: true,
        color: const Color(0xFF0284C7),
        styleInformation: BigTextStyleInformation(
          effectiveBody,
          contentTitle: effectiveTitle,
          summaryText: isGroup ? effectiveTitle : 'Circle Connect Chat',
        ),
        actions: const <AndroidNotificationAction>[
          AndroidNotificationAction(
            'reply',
            'Reply',
            icon: DrawableResourceAndroidBitmap('ic_notification'),
            showsUserInterface: true,
            inputs: <AndroidNotificationActionInput>[
              AndroidNotificationActionInput(label: 'Type a reply...'),
            ],
          ),
          AndroidNotificationAction(
            'mark_as_read',
            'Mark as read',
            icon: DrawableResourceAndroidBitmap('ic_notification'),
            showsUserInterface: false,
            cancelNotification: true,
          ),
          AndroidNotificationAction(
            'mute',
            'Mute',
            icon: DrawableResourceAndroidBitmap('ic_notification'),
            showsUserInterface: false,
          ),
        ],
      ),
      iOS: const DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
        categoryIdentifier: 'messages_category',
      ),
    ),
    payload: jsonEncode(data),
  );
}

String _defaultBodyForMessageType(String type) {
  switch (type.toLowerCase().trim()) {
    case 'image':
    case 'photo':
      return '📷 Photo';
    case 'video':
      return '🎥 Video';
    case 'audio':
    case 'voice':
      return '🎤 Voice message';
    case 'file':
    case 'document':
    case 'pdf':
      return '📄 Document';
    default:
      return 'New message';
  }
}

/// Sends background Mark as read request using CircleConnect device key,
/// with fallback to legacy cookie auth if no device key is stored yet.
Future<void> handleMarkAsReadFromNotification(Map<String, dynamic> data) async {
  final convId = (data['conversation_id'] ?? data['conversationId'] ?? '')
      .toString()
      .trim();
  final msgId =
      (data['message_id'] ?? data['messageId'] ?? '').toString().trim();
  var targetUrl =
      (data['url'] ?? IncomingCallData.defaultCallUrl).toString().trim();
  if (targetUrl.isNotEmpty &&
      !targetUrl.startsWith('http://') &&
      !targetUrl.startsWith('https://')) {
    targetUrl =
        'https://efactor.tech/${targetUrl.replaceAll(RegExp(r'^/+'), '')}';
  }

  // 1. Immediately cancel all notifications for this conversation and clear
  // the in-page unread badge in the open Circle Connect WebView (if any).
  if (convId.isNotEmpty) {
    unawaited(
        PushNotificationBootstrap.instance.clearChatNotifications(convId));
    unawaited(GridInAppWebViewPage.notifyGridChatMarkAsRead(convId));
  }

  // 2. Perform authenticated background Mark as Read via CircleConnectDeviceKeyStore
  final handledByDeviceKey =
      await CircleConnectDeviceKeyStore.instance.markAsRead(
    conversationId: convId,
    messageId: msgId,
    targetUrl: targetUrl,
  );

  if (handledByDeviceKey) return;

  // 3. Fallback to legacy cookie-based read only if no device key is stored
  final existingKey = await CircleConnectDeviceKeyStore.instance.getDeviceKey();
  if (existingKey != null && existingKey.isNotEmpty) {
    return;
  }

  final cookies =
      await IncomingCallService.instance.getCookiesForUrl(targetUrl);
  final cleanUrl = targetUrl.split('?').first.replaceAll(RegExp(r'/+$'), '');
  final primaryUri = Uri.tryParse('$cleanUrl/api/chat/read');
  final originUri = Uri.tryParse(targetUrl);
  final fallbackUri = originUri != null
      ? Uri.tryParse('${originUri.origin}/index.php/grid-chat/api/chat/read')
      : null;

  final headers = <String, String>{
    'Content-Type': 'application/x-www-form-urlencoded',
    if (cookies.isNotEmpty) 'Cookie': cookies,
    if (IncomingCallService.instance.activeAccessToken != null)
      'Authorization':
          'Bearer ${IncomingCallService.instance.activeAccessToken}',
  };

  final bodyFields = <String, String>{
    'conversation_id': convId,
    'message_id': msgId,
  };

  try {
    if (primaryUri != null) {
      final resp = await http
          .post(primaryUri, headers: headers, body: bodyFields)
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode >= 200 && resp.statusCode < 300) return;
    }
    if (fallbackUri != null && fallbackUri != primaryUri) {
      await http
          .post(fallbackUri, headers: headers, body: bodyFields)
          .timeout(const Duration(seconds: 10));
    }
  } catch (e) {
    debugPrint('[PushBootstrap] legacy markAsRead error: $e');
  }
}

/// Sends Reply request to server with WebView cookies.
Future<void> handleSendReplyFromNotification(
  Map<String, dynamic> data,
  String replyText,
) async {
  final convId =
      (data['conversation_id'] ?? data['conversationId'] ?? '').toString();
  var targetUrl =
      (data['url'] ?? IncomingCallData.defaultCallUrl).toString().trim();
  if (targetUrl.isNotEmpty &&
      !targetUrl.startsWith('http://') &&
      !targetUrl.startsWith('https://')) {
    targetUrl =
        'https://efactor.tech/${targetUrl.replaceAll(RegExp(r'^/+'), '')}';
  }
  final clientId =
      'reply_${DateTime.now().millisecondsSinceEpoch}_${convId.hashCode}';

  final cookies =
      await IncomingCallService.instance.getCookiesForUrl(targetUrl);
  final cleanUrl = targetUrl.split('?').first.replaceAll(RegExp(r'/+$'), '');
  final primaryUri = Uri.tryParse('$cleanUrl/api/chat/send');
  final originUri = Uri.tryParse(targetUrl);
  final fallbackUri = originUri != null
      ? Uri.tryParse('${originUri.origin}/index.php/grid-chat/api/chat/send')
      : null;

  final headers = <String, String>{
    'Content-Type': 'application/x-www-form-urlencoded',
    if (cookies.isNotEmpty) 'Cookie': cookies,
    if (IncomingCallService.instance.activeAccessToken != null)
      'Authorization':
          'Bearer ${IncomingCallService.instance.activeAccessToken}',
  };

  final bodyFields = <String, String>{
    'conversation_id': convId,
    'msg_type': 'text',
    'message_type': 'text',
    'body': replyText,
    'client_id': clientId,
  };

  try {
    if (primaryUri != null) {
      final resp = await http
          .post(primaryUri, headers: headers, body: bodyFields)
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode >= 200 && resp.statusCode < 300) return;
    }
    if (fallbackUri != null && fallbackUri != primaryUri) {
      await http
          .post(fallbackUri, headers: headers, body: bodyFields)
          .timeout(const Duration(seconds: 10));
    }
  } catch (e) {
    debugPrint('[PushBootstrap] sendReply error: $e');
  }
}

/// Displays an error alert notification when an inline reply fails (e.g., 403 blocked contact).
Future<void> showReplyErrorNotification(
  FlutterLocalNotificationsPlugin plugin, {
  required String conversationId,
  required String errorMessage,
}) async {
  final notifId =
      (int.tryParse(conversationId) ?? conversationId.hashCode).abs();
  final androidDetails = AndroidNotificationDetails(
    PushNotificationBootstrap.activeMessagesChannelId,
    kMessagesChannel.name,
    channelDescription: kMessagesChannel.description,
    icon: 'ic_notification',
    importance: Importance.high,
    priority: Priority.high,
    autoCancel: true,
    color: const Color(0xFFEF4444),
  );
  const iosDetails = DarwinNotificationDetails(
    presentAlert: true,
    presentBadge: true,
    presentSound: true,
  );
  await plugin.show(
    notifId,
    'GRID Chat',
    errorMessage,
    NotificationDetails(android: androidDetails, iOS: iosDetails),
  );
}

/// Wires FCM + local notifications into [IncomingCallService].
///
/// Requires `android/app/google-services.json` and
/// `ios/Runner/GoogleService-Info.plist`. Without them, [initialize] no-ops
/// so the app still boots.
class PushNotificationBootstrap {
  PushNotificationBootstrap._();
  static final PushNotificationBootstrap instance =
      PushNotificationBootstrap._();

  static String _activeCallsChannelId = kChannelCalls.id;
  static String _activeMessagesChannelId = kChannelMessages.id;

  static String get activeCallsChannelId => _activeCallsChannelId;
  static String get activeMessagesChannelId => _activeMessagesChannelId;

  static Future<void> refreshActiveChannels() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedCalls = prefs.getString('circle_connect_calls_channel_id');
      if (savedCalls != null &&
          savedCalls.isNotEmpty &&
          !savedCalls.startsWith('grid_calls')) {
        _activeCallsChannelId = savedCalls;
      } else {
        _activeCallsChannelId = kChannelCalls.id;
      }
      final savedMsgs = prefs.getString('circle_connect_messages_channel_id');
      if (savedMsgs != null &&
          savedMsgs.isNotEmpty &&
          !savedMsgs.startsWith('grid_messages')) {
        _activeMessagesChannelId = savedMsgs;
        GridChatMessageNotifications.activeChannelId = savedMsgs;
      } else {
        _activeMessagesChannelId = kChannelMessages.id;
        GridChatMessageNotifications.activeChannelId = kChannelMessages.id;
      }
    } catch (_) {}
  }

  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();

  var _ready = false;
  Future<void>? _initFuture;
  StreamSubscription<String>? _tokenSub;
  String? _activeConversationId;

  bool get isReady => _ready;
  String? get activeConversationId => _activeConversationId;

  /// Completes once the Firebase.initializeApp() step of [initialize] has
  /// finished, whether it succeeded or failed, so waiters never hang.
  final Completer<void> _firebaseInitDone = Completer<void>();

  /// For code that must not touch Firebase before it is initialized (e.g. a
  /// page opened from a cold-start link). Check [firebaseAppReady] after.
  Future<void> get firebaseReady =>
      firebaseAppReady ? Future<void>.value() : _firebaseInitDone.future;

  /// True when the default Firebase app exists. Never throws (false when the
  /// Firebase platform is unavailable, e.g. in tests).
  static bool get firebaseAppReady {
    try {
      return Firebase.apps.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void _markFirebaseInitDone() {
    if (!_firebaseInitDone.isCompleted) _firebaseInitDone.complete();
  }

  /// Sets the currently active conversation in Circle Connect chat.
  /// When set, foreground notification banners for this conversation are suppressed.
  void setActiveConversationId(String? conversationId) {
    final cleanId = conversationId?.trim();
    _activeConversationId =
        (cleanId == null || cleanId.isEmpty) ? null : cleanId;
    debugPrint(
        '[PushBootstrap] Active conversation set to: $_activeConversationId');
    if (_activeConversationId != null) {
      unawaited(clearChatNotifications(_activeConversationId!));
    }
  }

  bool _localNotificationsReady = false;

  /// Payload of a huddle tap already opened by the cold-start handoff, so the
  /// later launch-details replay does not open it a second time.
  String? _coldStartHuddlePayload;

  Future<void> _cancelLocal(int id, {String? tag}) =>
      _local.cancel(id, tag: tag);

  /// Reads the Answer action that launched a killed app, before Firebase
  /// and before the home dashboard is built.
  Future<void> captureColdStartAnswer() async {
    if (kIsWeb) return;
    // Android: launched by the native ring notification (full-screen / Answer).
    if (await NativeCallRing.consumeColdStartLaunch()) return;
    await _initLocalNotifications();
    try {
      final launchDetails = await _local.getNotificationAppLaunchDetails();
      final response = launchDetails?.notificationResponse;
      if (launchDetails?.didNotificationLaunchApp != true || response == null) {
        return;
      }
      final payload = response.payload;
      if (payload == null || payload.isEmpty) return;
      final data = jsonDecode(payload) as Map<String, dynamic>;
      if (response.actionId == 'answer') {
        final call = IncomingCallData.fromJson(data);
        if (call.callId.isEmpty) return;
        await IncomingCallService.instance.recordNotificationAnswer(call);
        return;
      }
      // Full-screen intent (or body tap) launched the app on a ringing call,
      // with no Answer/Decline action. Present the full-screen ring screen.
      final launchType =
          (data['type'] ?? data['event'] ?? '').toString().toUpperCase();
      if ((response.actionId == null || response.actionId!.isEmpty) &&
          CallLifecycleTracker.kRingCallTypes.contains(launchType)) {
        final call = IncomingCallData.fromJson(data);
        if (call.callId.isEmpty) return;
        if (await CallLifecycleTracker.isCallFinished(call.callId)) return;
        IncomingCallService.instance.recordNotificationRing(call);
        return;
      }
      // Huddle ring tap / Join with the app closed: open target_url as the
      // first screen (AnswerFirstShell handoff), not Home first.
      if (HuddlePush.isHuddlePush(data) &&
          (response.actionId == null ||
              response.actionId!.isEmpty ||
              response.actionId == HuddlePush.actionJoin)) {
        final url = HuddlePush.targetUrlOf(data);
        if (url.isNotEmpty &&
            GridInAppWebViewPage.setPendingTargetUrl(url)) {
          _coldStartHuddlePayload = payload;
          await HuddlePush.cancelRing(data, cancel: _cancelLocal);
        }
        return;
      }
      if (isProfessionalSpacePush(data)) {
        return;
      }
      if (GridChatMessage.isGridChatMessage(data)) {
        final conversationId =
            (data['conversation_id'] ?? data['conversationId'] ?? '')
                .toString()
                .trim();
        if (conversationId.isEmpty) return;
        await GridChatMessageNotifications.instance.storePendingOpen(
          conversationId: conversationId,
          compose: response.actionId == 'reply',
          needsJs: false,
        );
      }
    } catch (e) {
      logDebug('[CALL] cold-start answer capture failed error=$e');
    }
  }

  Future<void> initialize() async {
    if (_ready || kIsWeb) return;
    if (_initFuture != null) return _initFuture;
    _initFuture = _doInitialize();
    return _initFuture;
  }

  Future<void> _doInitialize() async {
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      _markFirebaseInitDone();
    } catch (e) {
      logDebug(
        '[PushBootstrap] Firebase not configured ($e). '
        'Copy google-services.json and GoogleService-Info.plist then rebuild.',
      );
      _initFuture = null;
      _markFirebaseInitDone();
      return;
    }

    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

    await _initLocalNotifications();
    await requestNotificationPermission();

    final messaging = FirebaseMessaging.instance;

    // Wire tap handling BEFORE the (iOS: up to 6s APNs) token capture, so no
    // tap event is dropped during startup. _captureToken is now non-blocking.
    FirebaseMessaging.onMessage.listen(_onForegroundMessage);
    FirebaseMessaging.onMessageOpenedApp.listen(_onMessageOpened);

    // Per-method registration: the channel is shared with OngoingCallService,
    // and a channel-wide handler here would be replaced by (or replace) its.
    CircleConnectChannel.register('openSettingsUrl', (call) async {
      final url = (call.arguments as Map?)?['url']?.toString() ??
          'https://efactor.tech/index.php/grid-chat/settings';
      if (isSafeEfactorUrl(url)) {
        unawaited(GridInAppWebViewPage.loadTargetUrl(url));
      }
      return null;
    });
    // iOS PushKit minted/refreshed the VoIP token: register token_kind:"voip".
    CircleConnectChannel.register('onVoipTokenUpdated', (call) async {
      final data = _coerceStringMap(call.arguments);
      final token = data?['token']?.toString() ?? '';
      if (token.isNotEmpty) {
        final environment = data?['environment']?.toString() ?? 'sandbox';
        final bundleId = data?['bundleId']?.toString() ?? 'com.efactor.sdui';
        unawaited(IncomingCallService.instance.registerVoipToken(
          token: token,
          environment: environment,
          bundleId: bundleId,
          appVersion: data?['appVersion']?.toString() ?? '',
        ));
        _registerHuddleVoip(token, environment, bundleId, 'token-updated',
            appVersion: data?['appVersion']?.toString());
      }
      return null;
    });
    // iOS CallKit Accept on a GRID huddle ring (app running).
    CircleConnectChannel.register('openHuddleOnAnswer', (call) async {
      final data = _coerceStringMap(call.arguments);
      if (data != null && data.isNotEmpty) {
        unawaited(GridHuddleVoip.openOnAnswer(data, cold: false));
      }
      return null;
    });
    // iOS CallKit answer: open GRID Chat on the call (web owns WebRTC).
    CircleConnectChannel.register('openCallOnAnswer', (call) async {
      final data = _coerceStringMap(call.arguments);
      if (data != null && data.isNotEmpty) {
        unawaited(IncomingCallService.instance
            .openAnsweredCall(IncomingCallData.fromJson(data)));
      }
      return null;
    });
    // Android native ring notification, while the app runs: full-screen /
    // Answer tap (nativeCallLaunch) and Decline (nativeCallAction).
    CircleConnectChannel.register('nativeCallLaunch', (call) async {
      await NativeCallRing.handleLaunch(call.arguments, warm: true);
      return null;
    });
    // Phone unlocked (Android USER_PRESENT): end the locked-call mode.
    CircleConnectChannel.register('deviceUnlocked', (call) async {
      LockedCallMode.instance.onUnlocked();
      return null;
    });
    CircleConnectChannel.register('nativeCallAction', (call) async {
      await NativeCallRing.handleAction(call.arguments);
      return null;
    });
    CircleConnectChannel.register('openNotificationPayload', (call) async {
      final data = _coerceStringMap(call.arguments);
      logDebug('[PushBootstrap] native tap received '
          'keys=${data?.keys.join(',') ?? '-'}');
      if (data != null && data.isNotEmpty) _handleRemoteTapData(data);
      return null;
    });
    try {
      final initial = await messaging
          .getInitialMessage()
          .timeout(const Duration(seconds: 2), onTimeout: () => null);
      if (initial != null) {
        _onMessageOpened(initial);
      }
    } catch (e) {
      logDebug('[PushBootstrap] getInitialMessage error: $e');
    }

    // iOS: drain any tap the native bridge buffered before Dart was ready.
    await _drainPendingIosTap();

    // iOS: register the PushKit VoIP token and drain any CallKit answer that
    // launched the app, both buffered natively before Dart was ready.
    await _drainVoipHandoff();

    _tokenSub = messaging.onTokenRefresh.listen((refreshed) {
      IncomingCallService.instance.setDeviceToken(refreshed);
      unawaited(_syncTokenIfLoggedIn(refreshed));
      unawaited(GridInAppWebViewPage.updatePushTokenInWeb(refreshed));
    });

    // Non-blocking: the iOS APNs token loop must not delay tap handling.
    unawaited(_captureToken(messaging));

    try {
      final launchDetails = await _local.getNotificationAppLaunchDetails();
      if (launchDetails != null &&
          launchDetails.didNotificationLaunchApp &&
          launchDetails.notificationResponse != null) {
        logDebug(
          '[PushBootstrap] App launched from notification action: '
          '${launchDetails.notificationResponse?.actionId} '
          'payload: ${launchDetails.notificationResponse?.payload}',
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _handleNotificationResponse(launchDetails.notificationResponse!);
        });
      }
    } catch (e) {
      logDebug('[PushBootstrap] getNotificationAppLaunchDetails error: $e');
    }

    try {
      if (IncomingCallService.instance.activeAccessToken == null) {
        final session = await AuthSecureStorage().readSession();
        final token = session['accessToken'];
        final uid = session['userId'];
        if (token != null && token.isNotEmpty) {
          IncomingCallService.instance.activeAccessToken = token;
          if (uid != null) {
            IncomingCallService.instance.activeUserId = int.tryParse(uid);
          }
          final fcmToken = IncomingCallService.instance.deviceToken;
          if (fcmToken != null && fcmToken.isNotEmpty && uid != null) {
            unawaited(
              IncomingCallService.instance.syncDeviceTokenOnLogin(
                userId: uid,
                accessToken: token,
                tokenOverride: fcmToken,
              ),
            );
          }
        }
      }
    } catch (e) {
      logDebug('[PushBootstrap] Cold start session restore error: $e');
    }

    _ready = true;
    logDebug('[PushBootstrap] READY');
  }

  /// Call after login (or anytime) to refresh OS permission + FCM token.
  Future<void> requestNotificationPermission() async {
    if (kIsWeb) return;
    try {
      if (Platform.isAndroid) {
        final status = await Permission.notification.status;
        if (!status.isGranted) {
          await Permission.notification.request();
        }
      }
      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        criticalAlert: true,
        provisional: false,
        providesAppNotificationSettings: true,
      );
      if (Platform.isIOS) {
        // Prevent Firebase from auto-popping raw, unstacked alert banners in the foreground.
        // Instead, GridChatMessageNotifications / showMessageNotificationOnPlugin controls
        // the rich foreground presentation with deduplication, active-chat suppression,
        // message stacking, and interactive action buttons.
        await messaging.setForegroundNotificationPresentationOptions(
          alert: false,
          badge: true,
          sound: false,
        );
      }
      final android = _local.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.requestNotificationsPermission();
    } catch (e) {
      logDebug('[PushBootstrap] permission request failed: $e');
    }
  }

  /// Ensures a token is present and synced after authentication.
  Future<void> ensureTokenSynced({
    required String userId,
    required String accessToken,
  }) async {
    if (!_ready) {
      await initialize();
    }
    await requestNotificationPermission();
    try {
      if (!kIsWeb && Platform.isIOS) {
        // iOS requires APNs token to be acquired first before FCM token can be generated
        int retries = 0;
        while (retries < 6) {
          final apns = await FirebaseMessaging.instance.getAPNSToken();
          if (apns != null && apns.isNotEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 1000));
          retries++;
        }
      }
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null && token.isNotEmpty) {
        IncomingCallService.instance.setDeviceToken(token);
        logDebug('''
========================================================================
[FCM_DEBUG] DEVICE FCM TOKEN ACQUIRED FOR USER: $userId
Token: $token
========================================================================
''');
        await IncomingCallService.instance.syncDeviceTokenOnLogin(
          userId: userId,
          accessToken: accessToken,
          tokenOverride: token,
        );
      } else {
        logDebug('[FCM_DEBUG] No FCM token returned from Firebase after login.');
      }
    } catch (e) {
      logDebug('[FCM_DEBUG] ensureTokenSynced failed: $e');
    }
  }

  Future<void> _captureToken(FirebaseMessaging messaging) async {
    try {
      if (!kIsWeb && Platform.isIOS) {
        int retries = 0;
        while (retries < 6) {
          final apns = await messaging.getAPNSToken();
          if (apns != null && apns.isNotEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 1000));
          retries++;
        }
      }
      final token = await messaging.getToken();
      if (token != null && token.isNotEmpty) {
        IncomingCallService.instance.setDeviceToken(token);
        logDebug(
            '[FCM_DEBUG] Startup FCM token captured (${token.length} chars)');
      }
    } catch (e) {
      logDebug('[FCM_DEBUG] Startup getToken failed: $e');
    }
  }

  Future<void> _syncTokenIfLoggedIn(String token) async {
    final uid = IncomingCallService.instance.activeUserId;
    final access = IncomingCallService.instance.activeAccessToken;
    if (uid == null || access == null || access.isEmpty) return;
    await IncomingCallService.instance.syncDeviceTokenOnLogin(
      userId: uid.toString(),
      accessToken: access,
      tokenOverride: token,
    );
  }

  Future<void> _initLocalNotifications() async {
    if (_localNotificationsReady) return;
    await refreshActiveChannels();
    const android = AndroidInitializationSettings('ic_notification');
    final ios = DarwinInitializationSettings(
      notificationCategories: kDarwinNotificationCategories,
    );
    await _local.initialize(
      InitializationSettings(android: android, iOS: ios),
      onDidReceiveNotificationResponse: _handleNotificationResponse,
      onDidReceiveBackgroundNotificationResponse: notificationTapBackground,
    );

    final androidPlugin = _local.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    for (final oldId in const [
      'grid_calls',
      'grid_calls_v2',
      'grid_calls_v3',
      'grid_calls_v4',
      'grid_calls_v5',
      'grid_calls_v6',
      'grid_calls_v7',
      'grid_calls_v8',
      'grid_calls_v9',
      'grid_calls_v10',
      'grid_messages',
      'grid_messages_v2',
      'grid_messages_v3',
      'grid_messages_v4',
      'grid_messages_v5',
      'grid_messages_v6',
      'grid_messages_v7',
      'grid_messages_v8',
      'grid_messages_v9',
      'grid_messages_v10',
    ]) {
      try {
        await androidPlugin?.deleteNotificationChannel(oldId);
      } catch (_) {}
    }
    await androidPlugin?.createNotificationChannelGroup(kGroupGridChatMessages);
    await androidPlugin?.createNotificationChannelGroup(kGroupGridChatActivity);
    for (final channel in kCircleConnectChannels.values) {
      await androidPlugin?.createNotificationChannel(channel);
    }
    await androidPlugin?.createNotificationChannel(kGridActivityChannel);
    await androidPlugin?.createNotificationChannel(kGridHuddlesChannel);
    _localNotificationsReady = true;
  }

  Future<void> _onForegroundMessage(RemoteMessage message) async {
    final data = Map<String, dynamic>.from(message.data);
    final type = (data['type'] ?? data['event'] ?? '').toString().toUpperCase();

    logDebug('''
========================================================================
[FCM_DEBUG] >>> FOREGROUND FCM RECEIVED! <<<
Message ID: ${message.messageId}
Type: $type
Data: $data
Notification: ${message.notification?.title} | ${message.notification?.body}
========================================================================
''');

    // Silent GPS field-tracking start/stop command — applied immediately in the
    // foreground. Never show a notification.
    if (type == 'FIELD_TRACKING') {
      await FieldTrackerIntegration.instance.handlePush(data, foreground: true);
      return;
    }

    // Multi-device tray sync (spec §4): silent NOTIFICATION_CLEAR from the server
    // when another of the user's devices handled this chat — cancel locally, no UI.
    if (type == 'NOTIFICATION_CLEAR') {
      // Read on another device: the Updates count should drop too.
      GridNotificationsService.instance.refreshSoon();
      await handleNotificationClear(data, plugin: _local);
      return;
    }

    // Silent GRID_SYNC re-sync nudge: never show a notification. Forward it into
    // the live GRID Chat webview so ticks/read/incoming apply live; if the
    // webview is not alive there is nothing on screen to update, so ignore it.
    if (type == 'GRID_SYNC') {
      await GridInAppWebViewPage.forwardPushToGridChat(data);
      return;
    }

    final callId = (data['call_id'] ?? data['callId'] ?? data['id'] ?? '')
        .toString()
        .trim();

    // A1. Check endTypes before treating a push as a call
    if (CallLifecycleTracker.kEndCallTypes.contains(type)) {
      if (callId.isNotEmpty) {
        unawaited(CallLifecycleTracker.markCallFinished(callId));
        unawaited(cancelCallNotification(callId));
      }
      IncomingCallService.instance.handleIncomingPayload(data);
      return;
    }

    final isChatMessage =
        type == 'CHAT_MESSAGE' || type == 'MESSAGE' || type == 'NEW_MESSAGE';

    // A1. Only ringTypes. Never treat as call merely because of call_id!
    final isCall =
        !isChatMessage && CallLifecycleTracker.kRingCallTypes.contains(type);

    if (isCall) {
      // A2. Never ring again for a call that's already over.
      if (callId.isNotEmpty &&
          (CallLifecycleTracker.isCallFinishedSync(callId) ||
              await CallLifecycleTracker.isCallFinished(callId))) {
        logDebug(
            '[FCM_DEBUG] Suppressing foreground incoming call: callId $callId is already finished.');
        return;
      }

      // A2. While OngoingCallService has an active call, don't start the ring and don't post a ringing notification.
      if (OngoingCallService.instance.isCallActive ||
          await CallLifecycleTracker.isOngoingCallActive()) {
        logDebug(
            '[FCM_DEBUG] Suppressing foreground incoming call: an ongoing call is currently active.');
        return;
      }

      final call = IncomingCallData.fromJson(data);
      if (call.actionToken.isNotEmpty) {
        unawaited(IncomingCallService.postNativeAction(
          action: 'ringing',
          actionToken: call.actionToken,
          roomUrl: call.roomUrl,
        ));
      }
      IncomingCallService.instance.handleIncomingPayload(data);
      return;
    }

    if (isProfessionalSpacePush(data)) {
      // Show the new message (and count) in Grid > Updates without waiting.
      GridNotificationsService.instance.refreshSoon();
      // Huddle ring (Join / Decline) and its silent stop pushes.
      if (await HuddlePush.handleOnPlugin(
        _local,
        data,
        hasNotificationBlock: message.notification != null,
        sentTime: message.sentTime,
      )) {
        return;
      }
      if (message.notification != null) {
        debugPrint(
          '[PushBootstrap] Professional Space push in foreground has notification block; skipping duplicate local notification.',
        );
        return;
      }
      unawaited(
        showProfessionalSpaceNotification(
          _local,
          data: data,
          notification: message.notification,
        ),
      );
      return;
    }

    if (GridChatMessage.isGridChatMessage(data)) {
      GridNotificationsService.instance.refreshSoon();
      final convId = (data['conversation_id'] ??
              data['conversationId'] ??
              data['chat_id'] ??
              data['chatId'] ??
              '')
          .toString()
          .trim();
      final msgId = (data['message_id'] ??
              data['messageId'] ??
              data['msg_id'] ??
              data['msgId'] ??
              '')
          .toString()
          .trim();
      final targetUrl =
          (data['url'] ?? data['target_url'] ?? data['targetUrl'])?.toString();

      // 1. Kick off delivery report HTTP request immediately
      final deliveryFuture = (convId.isNotEmpty && msgId.isNotEmpty)
          ? CircleConnectDeviceKeyStore.instance.sendDelivered(
              conversationId: convId,
              messageId: msgId,
              targetUrl: targetUrl,
            )
          : Future<bool>.value(false);

      final resumed =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      await GridChatMessageNotifications.instance.present(
        _local,
        data,
        appResumed: resumed,
        activeConversationId: _activeConversationId,
        // While foreground, show the app-owned banner (guaranteed dwell,
        // tappable) instead of the OEM-controlled system heads-up. Falls back
        // to the heads-up if no overlay is mounted yet.
        // Action callbacks reuse the same device-key services as the system
        // notification's Reply/Mark/Mute buttons (encrypted, offline-queued,
        // 403-aware). Reply/mark/mute never navigate the WebView; only a body
        // tap opens the chat.
        foregroundBanner: (message) => MessageBanner.instance.show(
          title: GridChatMessageNotifications.notificationTitle(message),
          body: GridChatMessageNotifications.formatNotificationBody(message),
          onTap: () => unawaited(
            IncomingCallService.instance.openChatFromNotification(
              conversationId: message.conversationId,
              url: targetUrl ?? '',
            ),
          ),
          onReply: message.messageId.isEmpty
              ? null
              : (text) async {
                  final result =
                      await CircleConnectDeviceKeyStore.instance.sendReply(
                    conversationId: message.conversationId,
                    messageId: message.messageId,
                    text: text,
                    targetUrl: targetUrl,
                  );
                  if (result.statusCode == 403) {
                    await showReplyErrorNotification(
                      _local,
                      conversationId: message.conversationId,
                      errorMessage: result.errorMessage ??
                          'Action not allowed or contact blocked.',
                    );
                  }
                },
          onMarkRead: () =>
              handleMarkAsReadFromNotification(<String, dynamic>{
            'conversation_id': message.conversationId,
            'message_id': message.messageId,
            'url': targetUrl ?? '',
          }),
          onMute: () => CircleConnectDeviceKeyStore.instance.muteChat(
            conversationId: message.conversationId,
            targetUrl: targetUrl,
          ),
        ),
      );

      // If GRID Chat is open, also forward the message into the webview so it
      // appears live (the active-conversation banner is already suppressed by
      // present()). No-op when the webview is not alive.
      unawaited(GridInAppWebViewPage.forwardPushToGridChat(data));

      try {
        await deliveryFuture;
      } catch (e) {
        debugPrint('[PushBootstrap] Foreground sendDelivered error: $e');
      }
      return;
    }
    if (type == 'ACTIVITY') {
      unawaited(showActivityNotificationOnPlugin(_local, data));
      return;
    }
    unawaited(showMessageNotificationOnPlugin(_local, data,
        notification: message.notification));
  }

  void _onMessageOpened(RemoteMessage message) {
    final data = Map<String, dynamic>.from(message.data);
    final msgId = message.messageId;
    if (msgId != null && msgId.isNotEmpty) {
      data.putIfAbsent('_fcm_message_id', () => msgId);
    }
    _handleRemoteTapData(data);
  }

  final Map<String, int> _recentTapTimestamps = <String, int>{};

  /// Unified entry for notification taps from BOTH the iOS native bridge
  /// (openNotificationPayload / getPendingNotificationTap) and FirebaseMessaging
  /// (onMessageOpenedApp / getInitialMessage). Deduplicates within 4s, rewrites
  /// relative URLs to absolute efactor.tech URLs, then routes via the existing
  /// [_handlePayloadMap].
  void _handleRemoteTapData(Map<String, dynamic> data) {
    final key = notificationTapDedupKey(data);
    final now = DateTime.now().millisecondsSinceEpoch;
    _recentTapTimestamps.removeWhere((_, t) => now - t > 10000);
    if (key.isNotEmpty) {
      final last = _recentTapTimestamps[key];
      if (last != null && now - last < 4000) {
        logDebug('[PushBootstrap] duplicate tap suppressed key=$key');
        return;
      }
      _recentTapTimestamps[key] = now;
    }
    normalizeRelativeNotificationUrls(data);
    _handlePayloadMap(data);
  }

  Map<String, dynamic>? _coerceStringMap(dynamic args) {
    if (args is Map) {
      return args.map((key, value) => MapEntry(key.toString(), value));
    }
    return null;
  }

  Future<void> _drainPendingIosTap() async {
    if (kIsWeb || !Platform.isIOS) return;
    try {
      const channel = MethodChannel('tech.efactor/circle_connect');
      final pending =
          await channel.invokeMethod<dynamic>('getPendingNotificationTap');
      final data = _coerceStringMap(pending);
      if (data != null && data.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _handleRemoteTapData(data);
        });
      }
    } catch (e) {
      logDebug('[PushBootstrap] getPendingNotificationTap error: $e');
    }
  }

  /// GRID huddle VoIP: remember the token, mark the native side signed in,
  /// and register with GRID (needs a web session; retried on page loads).
  void _registerHuddleVoip(
      String token, String environment, String bundleId, String reason,
      {String? appVersion}) {
    GridHuddleVoip.noteVoipToken(token,
        environment: environment, bundleId: bundleId, appVersion: appVersion);
    unawaited(GridHuddleVoip.setSignedIn(true));
    unawaited(GridHuddleVoip.register(reason: reason));
    // An open GRID page gets the new token too (it registers itself with it).
    unawaited(GridInAppWebViewPage.refreshVoipFlagsInWeb());
  }

  /// iOS only: register the PushKit VoIP token and open any CallKit answer that
  /// launched the app, both buffered natively before Dart was ready.
  Future<void> _drainVoipHandoff() async {
    if (kIsWeb || !Platform.isIOS) return;
    const channel = MethodChannel('tech.efactor/circle_connect');
    try {
      final tokenInfo = _coerceStringMap(
        await channel.invokeMethod<dynamic>('getVoipToken'),
      );
      final token = tokenInfo?['token']?.toString() ?? '';
      if (token.isNotEmpty) {
        final environment = tokenInfo?['environment']?.toString() ?? 'sandbox';
        final bundleId = tokenInfo?['bundleId']?.toString() ?? 'com.efactor.sdui';
        unawaited(IncomingCallService.instance.registerVoipToken(
          token: token,
          environment: environment,
          bundleId: bundleId,
          appVersion: tokenInfo?['appVersion']?.toString() ?? '',
        ));
        _registerHuddleVoip(token, environment, bundleId, 'launch',
            appVersion: tokenInfo?['appVersion']?.toString());
      }
    } catch (e) {
      logDebug('[PushBootstrap] getVoipToken error: $e');
    }
    try {
      final pendingHuddle = _coerceStringMap(
        await channel.invokeMethod<dynamic>('getPendingHuddleAnswer'),
      );
      if (pendingHuddle != null && pendingHuddle.isNotEmpty) {
        unawaited(GridHuddleVoip.openOnAnswer(pendingHuddle, cold: true));
      }
    } catch (e) {
      logDebug('[PushBootstrap] getPendingHuddleAnswer error: $e');
    }
    try {
      final pending = _coerceStringMap(
        await channel.invokeMethod<dynamic>('getPendingCallAnswer'),
      );
      if (pending != null && pending.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(IncomingCallService.instance
              .openAnsweredCall(IncomingCallData.fromJson(pending)));
        });
      }
    } catch (e) {
      logDebug('[PushBootstrap] getPendingCallAnswer error: $e');
    }
  }

  Future<void> _handleNotificationResponse(
    NotificationResponse response,
  ) async {
    final payload = response.payload;
    if (payload == null || payload.isEmpty) return;

    try {
      final data = jsonDecode(payload) as Map<String, dynamic>;
      final type =
          (data['type'] ?? data['event'] ?? '').toString().toUpperCase();
      final actionId = response.actionId;

      if (actionId == 'stop_live_location') {
        await GridLiveLocationService.instance.stopAll(postStop: true);
        return;
      }
      // Huddle ring: Decline only removes the ring; Join or a tap on the ring
      // removes it and opens target_url (the huddle).
      if (HuddlePush.isHuddlePush(data)) {
        if (actionId == HuddlePush.actionDecline) {
          await HuddlePush.cancelRing(data, cancel: _cancelLocal);
          return;
        }
        if (actionId == HuddlePush.actionJoin ||
            actionId == null ||
            actionId.isEmpty) {
          if (_coldStartHuddlePayload != null &&
              _coldStartHuddlePayload == payload) {
            // Cold start: AnswerFirstShell already opened target_url.
            _coldStartHuddlePayload = null;
            return;
          }
          await HuddlePush.cancelRing(data, cancel: _cancelLocal);
          if (await routeProfessionalSpaceNotificationTap(data)) return;
        }
      }
      if (actionId == 'decline') {
        final call = IncomingCallData.fromJson(data);
        if (call.callId.isNotEmpty) {
          unawaited(CallLifecycleTracker.markCallFinished(call.callId));
        }
        await IncomingCallService.instance.declineCall(call);
        return;
      }
      if (actionId == 'answer') {
        final call = IncomingCallData.fromJson(data);
        if (call.callId.isNotEmpty) {
          unawaited(CallLifecycleTracker.markCallFinished(call.callId));
        }
        await IncomingCallService.instance.answerCall(call);
        return;
      }
      if (actionId == null || actionId.isEmpty) {
        final tappedCallId =
            (data['call_id'] ?? data['callId'] ?? '').toString();
        if (IncomingCallService.instance
            .shouldIgnoreNotificationBodyTap(tappedCallId)) {
          logDebug(
            '[CALL] ignored notification dismiss call_id=$tappedCallId',
          );
          return;
        }
      }
      if (actionId == 'callback') {
        final call = IncomingCallData.fromJson(data);
        await IncomingCallService.instance.callbackCall(call);
        return;
      }
      if (actionId == 'message') {
        final call = IncomingCallData.fromJson(data);
        await IncomingCallService.instance.messageCall(call);
        return;
      }
      if (actionId == 'mark_as_read') {
        await handleMarkAsReadFromNotification(data);
        final convId = (data['conversation_id'] ?? data['conversationId'] ?? '')
            .toString()
            .trim();
        if (convId.isNotEmpty) {
          final notifId = GridChatMessage.notificationIdForConversation(convId);
          final tag = (data['tag'] ?? 'conv-$convId').toString().trim();
          await _local.cancel(notifId, tag: tag);
          await _local.cancel(notifId);
          await GridChatMessageNotifications.instance.clearConversation(
            convId,
            _local,
          );
        }
        return;
      }
      if (actionId == 'reply') {
        final replyText = (response.input ?? '').trim();
        final convId = (data['conversation_id'] ?? data['conversationId'] ?? '')
            .toString()
            .trim();
        final msgId =
            (data['message_id'] ?? data['messageId'] ?? '').toString().trim();
        if (replyText.isNotEmpty && convId.isNotEmpty) {
          final result = await CircleConnectDeviceKeyStore.instance.sendReply(
            conversationId: convId,
            messageId: msgId,
            text: replyText,
            targetUrl: data['url']?.toString(),
          );
          if (result.statusCode == 403) {
            await showReplyErrorNotification(
              _local,
              conversationId: convId,
              errorMessage: result.errorMessage ??
                  'Action not allowed or contact blocked.',
            );
          } else {
            final notifId =
                GridChatMessage.notificationIdForConversation(convId);
            final tag = (data['tag'] ?? 'conv-$convId').toString().trim();
            await _local.cancel(notifId, tag: tag);
            await _local.cancel(notifId);
            await GridChatMessageNotifications.instance.clearConversation(
              convId,
              _local,
            );
          }
        } else if (convId.isNotEmpty) {
          await IncomingCallService.instance.openChatFromNotification(
            conversationId: convId,
            url: '',
            compose: true,
          );
          await GridChatMessageNotifications.instance.clearConversation(
            convId,
            _local,
          );
        }
        return;
      }
      if (actionId == 'mute') {
        final convId = (data['conversation_id'] ?? data['conversationId'] ?? '')
            .toString()
            .trim();
        if (convId.isNotEmpty) {
          await CircleConnectDeviceKeyStore.instance.muteChat(
            conversationId: convId,
            targetUrl: data['url']?.toString(),
          );
          final notifId = GridChatMessage.notificationIdForConversation(convId);
          final tag = (data['tag'] ?? 'conv-$convId').toString().trim();
          await _local.cancel(notifId, tag: tag);
          await _local.cancel(notifId);
          await GridChatMessageNotifications.instance.clearConversation(
            convId,
            _local,
          );
        }
        return;
      }

      // No button clicked -> user tapped notification banner / full-screen intent
      if (type == 'INCOMING_CALL' || type == 'CALL') {
        final call = IncomingCallData.fromJson(data);
        await IncomingCallService.instance.showCallScreen(call);
      } else if (type == 'MISSED_CALL') {
        final call = IncomingCallData.fromJson(data);
        await IncomingCallService.instance.openCallScreenWithoutAction(call);
      } else if (type == 'ACTIVITY') {
        final rawUrl =
            (data['url'] ?? data['target_url'] ?? data['targetUrl'] ?? '')
                .toString()
                .trim();
        final effectiveUrl = rawUrl.isNotEmpty
            ? rawUrl
            : 'https://efactor.tech/index.php/grid-chat?open=activity';
        if (isSafeEfactorUrl(effectiveUrl)) {
          unawaited(GridInAppWebViewPage.loadTargetUrl(effectiveUrl));
          return;
        }
      } else {
        // Check explicit Professional Space / Team / DM classification before
        // Circle Connect fallback so DM/Team pushes route to exact target_url.
        if (await routeProfessionalSpaceNotificationTap(data)) {
          return;
        }

        // Generic safe target_url tap
        final targetUrl =
            (data['target_url'] ?? data['targetUrl'] ?? '').toString().trim();
        if (type == 'PROFESSIONAL_SPACE_EVENT' ||
            isProfessionalSpacePush(data) ||
            targetUrl.isNotEmpty) {
          unawaited(ProfessionalSpaceNotifications.instance.clearForData(data));
          final effectiveUrl = targetUrl.isNotEmpty
              ? targetUrl
              : (data['url'] ?? '').toString().trim();
          if (effectiveUrl.isNotEmpty && isSafeEfactorUrl(effectiveUrl)) {
            unawaited(GridInAppWebViewPage.loadTargetUrl(effectiveUrl));
            return;
          }
          return;
        }

        // Message notification tap
        final convId = (data['conversation_id'] ?? data['conversationId'] ?? '')
            .toString();
        final url = (data['url'] ?? '').toString();
        await IncomingCallService.instance.openChatFromNotification(
          conversationId: convId,
          url: url,
        );
      }
    } catch (e) {
      debugPrint('[PushBootstrap] _handleNotificationResponse error: $e');
    }
  }

  void _handlePayloadMap(Map<String, dynamic> data) {
    // A button on a call notification (iPhone: INCOMING_CALL / MISSED_CALL).
    // Same handling as the app's own call notification buttons.
    final callAction = callNotificationAction(data);
    if (callAction != null) {
      final call = IncomingCallData.fromJson(data);
      switch (callAction) {
        case 'answer':
          if (call.callId.isNotEmpty) {
            unawaited(CallLifecycleTracker.markCallFinished(call.callId));
          }
          unawaited(IncomingCallService.instance.answerCall(call));
        case 'decline':
          if (call.callId.isNotEmpty) {
            unawaited(CallLifecycleTracker.markCallFinished(call.callId));
          }
          unawaited(IncomingCallService.instance.declineCall(call));
        case 'callback':
          unawaited(IncomingCallService.instance.callbackCall(call));
        case 'message':
          unawaited(IncomingCallService.instance.messageCall(call));
      }
      return;
    }
    final type = (data['type'] ?? data['event'] ?? '').toString().toUpperCase();
    if (CallLifecycleTracker.kRingCallTypes.contains(type)) {
      final call = IncomingCallData.fromJson(data);
      if (CallLifecycleTracker.isCallFinishedSync(call.callId)) {
        debugPrint(
            '[PushBootstrap] Suppressing showCallScreen: call is finished ${call.callId}');
        return;
      }
      unawaited(
        IncomingCallService.instance.showCallScreen(call),
      );
      return;
    }
    if (type == 'MISSED_CALL' || type == 'CALL_MISSED') {
      final call = IncomingCallData.fromJson(data);
      unawaited(
        IncomingCallService.instance.openCallScreenWithoutAction(call),
      );
      return;
    }
    if (type == 'ACTIVITY') {
      final rawUrl =
          (data['url'] ?? data['target_url'] ?? data['targetUrl'] ?? '')
              .toString()
              .trim();
      final effectiveUrl = rawUrl.isNotEmpty
          ? rawUrl
          : 'https://efactor.tech/index.php/grid-chat?open=activity';
      if (isSafeEfactorUrl(effectiveUrl)) {
        unawaited(GridInAppWebViewPage.loadTargetUrl(effectiveUrl));
        return;
      }
    }

    // Check Professional Space / Team / DM pushes before Circle Connect chat
    // classification so `grid_dm` with `conversation_id` does not route into
    // Circle Connect.
    if (isProfessionalSpacePush(data) || type == 'PROFESSIONAL_SPACE_EVENT') {
      unawaited(routeProfessionalSpaceNotificationTap(data));
      return;
    }

    // Circle Connect chat pushes carry a conversation_id (and may also carry a
    // generic /grid-chat target_url). They must route to the chat, not be
    // swallowed by the generic target_url branch below.
    final isChatPush =
        (data['conversation_id'] ?? data['conversationId'] ?? '')
                .toString()
                .trim()
                .isNotEmpty ||
            GridChatMessage.isGridChatMessage(data);

    // Generic target_url tap
    final targetUrl =
        (data['target_url'] ?? data['targetUrl'] ?? '').toString().trim();
    if (!isChatPush &&
        (type == 'PROFESSIONAL_SPACE_EVENT' ||
            isProfessionalSpacePush(data) ||
            targetUrl.isNotEmpty)) {
      if (type == 'PROFESSIONAL_SPACE_EVENT' || isProfessionalSpacePush(data)) {
        unawaited(ProfessionalSpaceNotifications.instance.clearForData(data));
      }
      final effectiveUrl = targetUrl.isNotEmpty
          ? targetUrl
          : (data['url'] ?? '').toString().trim();
      if (effectiveUrl.isNotEmpty && isSafeEfactorUrl(effectiveUrl)) {
        unawaited(GridInAppWebViewPage.loadTargetUrl(effectiveUrl));
        return;
      }
      return;
    }

    final convId =
        (data['conversation_id'] ?? data['conversationId'] ?? '').toString();
    final url = (data['url'] ?? '').toString();
    unawaited(
      IncomingCallService.instance.openChatFromNotification(
        conversationId: convId,
        url: url,
      ),
    );
  }

  final Set<String> _postedIncomingCallIds = <String>{};

  /// Public API called by [IncomingCallService] and [GridInAppWebViewPage].
  /// The same call_id is posted once until it is cancelled.
  Future<void> showIncomingCallNotification(IncomingCallData call) async {
    final id = call.callId.trim();
    if (id.isNotEmpty && _postedIncomingCallIds.contains(id)) {
      return;
    }
    if (OngoingCallService.instance.isCallActive ||
        await CallLifecycleTracker.isOngoingCallActive() ||
        (id.isNotEmpty && await CallLifecycleTracker.isCallFinished(id))) {
      debugPrint(
          '[PushBootstrap] Suppressing showIncomingCallNotification: call is finished or ongoing active: $id');
      return;
    }
    try {
      await showIncomingCallNotificationOnPlugin(_local, call);
      if (id.isNotEmpty) {
        _postedIncomingCallIds.add(id);
      }
    } catch (e) {
      debugPrint('[PushBootstrap] showIncomingCallNotification error: $e');
    }
  }

  Future<void> showMissedCallNotification(IncomingCallData call) async {
    try {
      await showMissedCallNotificationOnPlugin(_local, call);
    } catch (e) {
      debugPrint('[PushBootstrap] showMissedCallNotification error: $e');
    }
  }

  /// Public API for chat message push notifications.
  Future<void> showMessageNotification(Map<String, dynamic> data) async {
    final convId = (data['conversation_id'] ??
            data['conversationId'] ??
            data['chat_id'] ??
            '')
        .toString()
        .trim();
    if (_activeConversationId != null &&
        convId.isNotEmpty &&
        _activeConversationId == convId) {
      debugPrint(
          '[PushBootstrap] Suppressing showMessageNotification for active conversation: $convId');
      return;
    }
    try {
      await showMessageNotificationOnPlugin(_local, data);
    } catch (e) {
      debugPrint('[PushBootstrap] showMessageNotification error: $e');
    }
  }

  Future<void> handleCallHandled(String callId) async {
    final id = callId.trim();
    if (id.isNotEmpty) {
      unawaited(CallLifecycleTracker.markCallFinished(id));
    }
    _postedIncomingCallIds.remove(id);
    try {
      await _local.cancel(callId.hashCode.abs());
    } catch (_) {}
  }

  Future<void> cancelCallNotification(String callId) async {
    final id = callId.trim();
    if (id.isNotEmpty) {
      unawaited(CallLifecycleTracker.markCallFinished(id));
    }
    IncomingCallService.instance.markNotificationCleared(id);
    if (id.isEmpty) {
      _postedIncomingCallIds.clear();
    } else {
      _postedIncomingCallIds.remove(id);
    }
    try {
      await _local.cancel(callId.hashCode.abs());
    } catch (_) {}
    if (id.isNotEmpty) unawaited(NativeCallRing.cancel(id));
  }

  /// Drops Android incoming-call notifications already on screen, including
  /// ones posted by the background isolate before GRID Chat took the call.
  Future<void> cancelVisibleIncomingCallNotifications() async {
    try {
      final active = await _local.getActiveNotifications();
      for (final notification in active) {
        final id = notification.id;
        if (id == null) continue;
        final channelId = notification.channelId;
        if (channelId != null && channelId != kCallsChannel.id) continue;
        if (channelId == null) {
          final payload = notification.payload ?? '';
          if (!payload.contains('call_id') &&
              !payload.contains('INCOMING_CALL')) {
            continue;
          }
        }
        final payload = notification.payload ?? '';
        if (payload.isNotEmpty) {
          try {
            final decoded = jsonDecode(payload);
            if (decoded is Map) {
              final callId =
                  (decoded['call_id'] ?? decoded['callId'] ?? '').toString();
              IncomingCallService.instance.markNotificationCleared(callId);
            }
          } catch (_) {}
        }
        await _local.cancel(id);
      }
    } catch (e) {
      debugPrint('[PushBootstrap] cancelVisibleIncomingCallNotifications: $e');
    }
    for (final id in _postedIncomingCallIds) {
      IncomingCallService.instance.markNotificationCleared(id);
    }
    _postedIncomingCallIds.clear();
  }

  Future<void> clearChatNotifications(String conversationId) async {
    await GridChatMessageNotifications.instance.clearConversation(
      conversationId,
      _local,
    );
  }

  /// Clears Professional Space (GRID) social activity notifications from the system tray.
  Future<void> clearGridActivityNotifications() async {
    await ProfessionalSpaceNotifications.instance.clearAll();
    try {
      final active = await _local.getActiveNotifications();
      for (final notification in active) {
        final id = notification.id;
        if (id == null) continue;
        final tag = notification.tag ?? '';
        if (notification.channelId == kGridActivityChannel.id ||
            tag == 'grid_activity' ||
            tag.startsWith('grid_')) {
          await _local.cancel(id, tag: notification.tag);
        }
      }
    } catch (e) {
      debugPrint('[PushBootstrap] clearGridActivityNotifications error: $e');
    }
  }

  /// Clears all chat message notifications from the system tray.
  Future<void> clearAllChatMessageNotifications() async {
    try {
      final active = await _local.getActiveNotifications();
      for (final notification in active) {
        final id = notification.id;
        if (id == null) continue;
        if (notification.channelId == kMessagesChannel.id ||
            (notification.tag != null &&
                notification.tag!.startsWith('conv-'))) {
          await _local.cancel(id, tag: notification.tag);
        }
      }
    } catch (e) {
      debugPrint('[PushBootstrap] clearAllChatMessageNotifications error: $e');
    }
  }

  Future<void> dispose() async {
    await _tokenSub?.cancel();
    _tokenSub = null;
  }
}
