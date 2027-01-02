package com.example.efactor_sdui

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

/**
 * Native incoming-call ring for Android.
 *
 * With the app killed, a call push used to wait ~10 s for the Flutter background
 * isolate to start before the ring notification was posted, so a short ring was
 * missed. [EfactorFcmService] calls [onPush] the moment the push arrives, and
 * this posts the full-screen ring notification natively, before Flutter starts.
 * Flutter still receives the push afterwards; its background handler skips its
 * own ring when [wasRenderedNatively] (the `efactor_native_ring_<callId>` pref).
 *
 * Full-screen / body tap and Answer open [MainActivity] with [EXTRA_ACTION] and
 * the push data as JSON ([EXTRA_PAYLOAD]); MainActivity hands them to Dart
 * (IncomingCallService.recordNotificationRing / answer). Decline is handled here
 * natively ([NativeCallActionReceiver]) without starting Flutter.
 *
 * Mirrors Dart: ring / end types (CallLifecycleTracker), payload keys
 * (IncomingCallData.fromJson), the `calls` channel, and the finished-call and
 * ongoing-call state saved in FlutterSharedPreferences.
 */
object NativeCallRing {
    const val TAG = "NATIVE_RING"

    const val EXTRA_ACTION = "efactor_native_call_action"
    const val EXTRA_PAYLOAD = "efactor_native_call_payload"
    const val ACTION_RING = "ring"
    const val ACTION_ANSWER = "answer"
    const val ACTION_DECLINE = "tech.efactor.NATIVE_CALL_DECLINE"

    private const val CHANNEL_ID = "calls"
    private const val PREFS_NAME = "FlutterSharedPreferences"
    private const val KEY_FINISHED = "flutter.efactor_finished_call_ids_v1"
    private const val KEY_ONGOING_ACTIVE = "flutter.efactor_ongoing_call_active_v1"
    private const val KEY_ONGOING_START = "flutter.efactor_ongoing_call_start_ts_v1"
    private const val KEY_NATIVE_PREFIX = "flutter.efactor_native_ring_"
    private const val FINISHED_TTL_MS = 10 * 60 * 1000L
    private const val ONGOING_MAX_MS = 6 * 60 * 60 * 1000L
    private const val RING_TIMEOUT_MS = 60_000L
    private const val DEFAULT_API_BASE = "https://efactor.tech"

    /** CallLifecycleTracker.kRingCallTypes */
    private val RING_TYPES = setOf("INCOMING_CALL", "CALL", "VOIP_CALL", "CALL_REQUEST", "RINGING")

    /** CallLifecycleTracker.kEndCallTypes */
    private val END_TYPES = setOf(
        "MISSED_CALL", "CALL_MISSED", "CALL_HANDLED", "CALL_CANCELLED",
        "CANCEL_CALL", "REJECTED", "HANGUP", "CALL_ENDED",
    )

    private val CHAT_TYPES = setOf("CHAT_MESSAGE", "MESSAGE", "NEW_MESSAGE")

    /** kCircleConnectChannels ids (push_notification_bootstrap.dart). */
    private val KNOWN_CHANNELS = setOf(
        "messages", "group_messages", "calls", "missed_calls", "mentions", "comments",
        "likes", "live", "channels", "groups", "location", "polls", "contacts",
    )

    /** resolveCircleConnectChannelId(push channel, fallback: calls), as the Dart ring does. */
    private fun channelFor(data: Map<String, String>, nm: NotificationManager): String {
        val raw = data["channel"]?.trim()?.lowercase() ?: ""
        val id = if (raw in KNOWN_CHANNELS) raw else CHANNEL_ID
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && id != CHANNEL_ID &&
            nm.getNotificationChannel(id) == null
        ) {
            return CHANNEL_ID
        }
        return id
    }

    private val io = Executors.newSingleThreadExecutor()

    /** Set by MainActivity: the app is on screen, so Dart shows the in-app call screen. */
    @Volatile
    var appInForeground: Boolean = false

    private fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private fun str(data: Map<String, String>, vararg keys: String): String {
        for (k in keys) {
            val v = data[k]?.trim()
            if (!v.isNullOrEmpty()) return v
        }
        return ""
    }

    fun typeOf(data: Map<String, String>): String =
        str(data, "type", "event").uppercase()

    fun callIdOf(data: Map<String, String>): String = str(data, "call_id", "callId", "id")

    fun notificationIdFor(callId: String): Int = ("native_call_$callId").hashCode() and 0x7fffffff

    /** Called for every push before Flutter sees it. Never throws. */
    fun onPush(context: Context, data: Map<String, String>) {
        try {
            val type = typeOf(data)
            val callId = callIdOf(data)
            if (type in END_TYPES) {
                if (callId.isNotEmpty()) {
                    cancel(context, callId)
                    Log.i(TAG, "end event $type: ring cancelled call=$callId")
                }
                return
            }
            if (type in CHAT_TYPES || type !in RING_TYPES) return
            if (callId.isEmpty()) return
            if (appInForeground) {
                Log.i(TAG, "app on screen: in-app call screen handles call=$callId")
                return
            }
            if (isCallFinished(context, callId)) {
                Log.i(TAG, "skip: call already finished call=$callId")
                return
            }
            if (isOngoingCallActive(context)) {
                Log.i(TAG, "skip: another call is in progress call=$callId")
                return
            }
            showRing(context, data, callId)
        } catch (t: Throwable) {
            Log.w(TAG, "onPush failed: ${t.javaClass.simpleName}: ${t.message}")
        }
    }

    /**
     * The name saved for [gridId] by Circle Connect's setNames (Flutter
     * SharedPreferences: cc_contact_names_active -> cc_contact_names.<account>).
     */
    private fun savedContactName(context: Context, gridId: String): String? {
        if (gridId.isBlank()) return null
        return try {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val account = prefs.getString("flutter.cc_contact_names_active", null) ?: return null
            val raw = prefs.getString("flutter.cc_contact_names.$account", null) ?: return null
            org.json.JSONObject(raw).optString(gridId.trim()).trim().ifEmpty { null }
        } catch (_: Exception) {
            null
        }
    }

    private fun showRing(context: Context, data: Map<String, String>, callId: String) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        ensureCallsChannel(context, nm)
        val channelId = channelFor(data, nm)

        // A name the user saved in the phone's contacts wins (Circle Connect No. 5).
        val callerName = savedContactName(context, str(data, "caller_grid_id", "callerGridId"))
            ?: str(data, "title", "caller_name", "callerName", "name").ifEmpty { "Efactor Member" }
        val isVideo = str(data, "call_type", "callType").equals("video", ignoreCase = true)
        val subtitle = str(data, "body").ifEmpty { if (isVideo) "Incoming video call" else "Incoming voice call" }
        val payload = JSONObject(data as Map<*, *>).toString()
        val notifId = notificationIdFor(callId)

        val ringIntent = launchIntent(context, ACTION_RING, payload, notifId * 3)
        val answerIntent = launchIntent(context, ACTION_ANSWER, payload, notifId * 3 + 1)
        val declineIntent = PendingIntent.getBroadcast(
            context,
            notifId * 3 + 2,
            Intent(context, NativeCallActionReceiver::class.java)
                .setAction(ACTION_DECLINE)
                .putExtra(EXTRA_PAYLOAD, payload),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(callerName)
            .setContentText(subtitle)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setAutoCancel(true)
            .setTimeoutAfter(RING_TIMEOUT_MS)
            .setColor(0xFF0284C7.toInt())
            .setTicker("Incoming call from $callerName")
            .setContentIntent(ringIntent)
            .setFullScreenIntent(ringIntent, true)

        val styled = try {
            val caller = Person.Builder().setName(callerName).setImportant(true).build()
            builder.setStyle(NotificationCompat.CallStyle.forIncomingCall(caller, declineIntent, answerIntent))
            buildInsistent(builder)
        } catch (t: Throwable) {
            null
        }
        val notification = styled ?: run {
            // Older devices / CallStyle refused: the same buttons as the Dart notification.
            val plain = NotificationCompat.Builder(context, channelId)
                .setSmallIcon(R.drawable.ic_notification)
                .setContentTitle(callerName)
                .setContentText(subtitle)
                .setCategory(NotificationCompat.CATEGORY_CALL)
                .setPriority(NotificationCompat.PRIORITY_MAX)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setOngoing(true)
                .setAutoCancel(true)
                .setTimeoutAfter(RING_TIMEOUT_MS)
                .setContentIntent(ringIntent)
                .setFullScreenIntent(ringIntent, true)
                .addAction(0, "Decline", declineIntent)
                .addAction(0, "Answer", answerIntent)
            buildInsistent(plain)
        }

        // Mark before posting, so Flutter's background handler (which starts
        // after this returns) never posts a second ring for the same call.
        prefs(context).edit().putLong(KEY_NATIVE_PREFIX + callId, System.currentTimeMillis()).commit()
        try {
            nm.notify(notifId, notification)
        } catch (t: Throwable) {
            // Posting failed: let Flutter ring as before.
            prefs(context).edit().remove(KEY_NATIVE_PREFIX + callId).commit()
            Log.w(TAG, "notify failed, Flutter will ring: ${t.javaClass.simpleName}")
            return
        }
        val fsiAllowed = Build.VERSION.SDK_INT < 34 || nm.canUseFullScreenIntent()
        Log.i(TAG, "ring shown call=$callId video=$isVideo fullScreen=$fsiAllowed style=${if (styled != null) "call" else "plain"}")

        val token = str(data, "action_token", "actionToken", "call_token", "token")
        if (token.isNotEmpty()) {
            postNativeAction("ringing", token, str(data, "url", "room_url", "roomUrl"))
        }
    }

    private fun buildInsistent(builder: NotificationCompat.Builder): Notification =
        builder.build().apply { flags = flags or Notification.FLAG_INSISTENT }

    private fun launchIntent(context: Context, action: String, payload: String, requestCode: Int): PendingIntent {
        val intent = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EXTRA_ACTION, action)
            .putExtra(EXTRA_PAYLOAD, payload)
        return PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /** The `calls` channel normally exists (MainActivity creates it with the saved ringtone). */
    private fun ensureCallsChannel(context: Context, nm: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(CHANNEL_ID, "Calls", NotificationManager.IMPORTANCE_HIGH).apply {
            group = "grid_chat_messages"
            description = "Circle Connect incoming voice and video calls"
            enableLights(true)
            enableVibration(true)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setSound(
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
        }
        try {
            nm.createNotificationChannelGroup(android.app.NotificationChannelGroup("grid_chat_messages", "GRID Chat messages"))
        } catch (_: Throwable) {
        }
        nm.createNotificationChannel(channel)
    }

    /** Removes the native ring (answered, declined, cancelled, or handled in the app). */
    fun cancel(context: Context, callId: String) {
        if (callId.isEmpty()) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        try {
            nm?.cancel(notificationIdFor(callId))
        } catch (_: Throwable) {
        }
        prefs(context).edit().remove(KEY_NATIVE_PREFIX + callId).apply()
    }

    /** Same record as CallLifecycleTracker.markCallFinished (JSON map callId -> ms). */
    fun markCallFinished(context: Context, callId: String) {
        if (callId.isEmpty()) return
        val p = prefs(context)
        val now = System.currentTimeMillis()
        val map = try {
            JSONObject(p.getString(KEY_FINISHED, null) ?: "{}")
        } catch (_: Throwable) {
            JSONObject()
        }
        val keys = map.keys().asSequence().toList()
        for (k in keys) {
            if (now - map.optLong(k, 0L) >= FINISHED_TTL_MS) map.remove(k)
        }
        map.put(callId, now)
        p.edit().putString(KEY_FINISHED, map.toString()).commit()
    }

    private fun isCallFinished(context: Context, callId: String): Boolean {
        val raw = prefs(context).getString(KEY_FINISHED, null) ?: return false
        return try {
            val ts = JSONObject(raw).optLong(callId, 0L)
            ts > 0L && System.currentTimeMillis() - ts < FINISHED_TTL_MS
        } catch (_: Throwable) {
            false
        }
    }

    /** For [NativeHuddleRing]: a call is in progress, so a huddle doesn't ring. */
    fun isOngoingCallActiveFor(context: Context): Boolean = isOngoingCallActive(context)

    private fun isOngoingCallActive(context: Context): Boolean {
        if (OngoingCallService.isCallActive) return true
        val p = prefs(context)
        if (!p.getBoolean(KEY_ONGOING_ACTIVE, false)) return false
        val start = try {
            p.getLong(KEY_ONGOING_START, 0L)
        } catch (_: Throwable) {
            0L
        }
        return !(start > 0L && System.currentTimeMillis() - start > ONGOING_MAX_MS)
    }

    /** https efactor.tech / *.efactor.tech origin of [roomUrl], else the default. */
    fun apiOrigin(roomUrl: String?): String {
        val uri = try {
            Uri.parse(roomUrl?.trim() ?: "")
        } catch (_: Throwable) {
            null
        }
        val host = uri?.host?.lowercase() ?: ""
        val trusted = uri?.scheme?.lowercase() == "https" &&
            (host == "efactor.tech" || host.endsWith(".efactor.tech"))
        return if (trusted) "https://$host" else DEFAULT_API_BASE
    }

    /** POST {action, action_token} to /grid-chat/api/call/native_action off the main thread. */
    fun postNativeAction(action: String, actionToken: String, roomUrl: String?, done: (() -> Unit)? = null) {
        io.execute {
            var status = -1
            try {
                val url = URL("${apiOrigin(roomUrl)}/grid-chat/api/call/native_action")
                val conn = url.openConnection() as HttpURLConnection
                conn.requestMethod = "POST"
                conn.connectTimeout = 10_000
                conn.readTimeout = 10_000
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json")
                conn.setRequestProperty("Accept", "application/json")
                val body = JSONObject().put("action", action).put("action_token", actionToken).toString()
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                status = conn.responseCode
                conn.disconnect()
            } catch (t: Throwable) {
                Log.w(TAG, "$action POST failed: ${t.javaClass.simpleName}")
            } finally {
                Log.i(TAG, "$action POST status=$status")
                done?.invoke()
            }
        }
    }

    /** Push data for a native launch intent, or null when the intent is not one. */
    fun launchOf(intent: Intent?): Map<String, String>? {
        val action = intent?.getStringExtra(EXTRA_ACTION) ?: return null
        val payload = intent.getStringExtra(EXTRA_PAYLOAD) ?: return null
        if (action != ACTION_RING && action != ACTION_ANSWER) return null
        return mapOf("action" to action, "payload" to payload)
    }

    fun payloadMap(payload: String?): Map<String, String> {
        if (payload.isNullOrEmpty()) return emptyMap()
        return try {
            val o = JSONObject(payload)
            o.keys().asSequence().associateWith { o.optString(it) }
        } catch (_: Throwable) {
            emptyMap()
        }
    }
}
