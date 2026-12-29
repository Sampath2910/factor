package com.example.efactor_sdui

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import org.json.JSONObject

/**
 * Native ring for GRID huddles (Android). Like [NativeCallRing] the ring is
 * posted the moment the push arrives, before Flutter starts, but as a
 * heads-up notification only: no full-screen intent and no lock-screen
 * takeover.
 *
 * Mirrors lib/services/huddle_notification.dart (GRID contract of 29 Dec):
 * - `HUDDLE_STARTED` with `ring` "1"/"true": ring on the `grid_huddles`
 *   channel with Join / Decline, looping ringtone, 60 s timeout. Not when the
 *   push is more than 60 s late or a call is in progress (Flutter then shows
 *   it without ringing, as before).
 * - `HUDDLE_ENDED` / `HUDDLE_JOINED`: remove every ring with that tag.
 * Flutter skips its own ring when `efactor_native_huddle_<tag>` is set.
 */
object NativeHuddleRing {
    const val ACTION_JOIN = "huddle_join"
    const val ACTION_DECLINE = "tech.efactor.NATIVE_HUDDLE_DECLINE"
    const val EXTRA_TAG = "efactor_native_huddle_tag"

    private const val CHANNEL_ID = "grid_huddles"
    private const val PREFS_NAME = "FlutterSharedPreferences"
    private const val KEY_NATIVE_PREFIX = "flutter.efactor_native_huddle_"
    private const val RING_TIMEOUT_MS = 60_000L

    /** One id for every native huddle ring; the tag tells them apart. */
    private const val NOTIFICATION_ID = 0x4855444C // "HUDL"

    private fun text(data: Map<String, String>, vararg keys: String): String {
        for (k in keys) {
            val v = data[k]?.trim()
            if (!v.isNullOrEmpty() && v != "null") return v
        }
        return ""
    }

    fun eventOf(data: Map<String, String>): String {
        if (text(data, "type").uppercase() != "PROFESSIONAL_SPACE_EVENT") return ""
        val event = text(data, "event").uppercase()
        return if (event.startsWith("HUDDLE_")) event else ""
    }

    fun tagOf(data: Map<String, String>): String {
        val tag = text(data, "tag")
        if (tag.isNotEmpty()) return tag
        val channelId = text(data, "channel_id", "channelId")
        return if (channelId.isEmpty()) "" else "grid_huddle_$channelId"
    }

    /** Called for every push before Flutter sees it. Never throws. */
    fun onPush(context: Context, data: Map<String, String>, sentTimeMs: Long) {
        try {
            val event = eventOf(data)
            if (event.isEmpty()) return
            val tag = tagOf(data)
            if (tag.isEmpty()) return
            if (event == "HUDDLE_ENDED" || event == "HUDDLE_JOINED") {
                cancel(context, tag)
                Log.i(NativeCallRing.TAG, "huddle $event: ring removed tag=$tag")
                return
            }
            if (event != "HUDDLE_STARTED") return
            val ring = text(data, "ring").lowercase()
            if (ring != "1" && ring != "true") return
            if (NativeCallRing.appInForeground) {
                Log.i(NativeCallRing.TAG, "huddle: app on screen, Flutter rings tag=$tag")
                return
            }
            if (sentTimeMs > 0 && System.currentTimeMillis() - sentTimeMs > RING_TIMEOUT_MS) {
                Log.i(NativeCallRing.TAG, "huddle: push late, shown without ringing tag=$tag")
                return
            }
            if (NativeCallRing.isOngoingCallActiveFor(context)) {
                Log.i(NativeCallRing.TAG, "huddle: call in progress, shown without ringing tag=$tag")
                return
            }
            showRing(context, data, tag)
        } catch (t: Throwable) {
            Log.w(NativeCallRing.TAG, "huddle onPush failed: ${t.javaClass.simpleName}: ${t.message}")
        }
    }

    private fun showRing(context: Context, data: Map<String, String>, tag: String) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        ensureChannel(nm)

        val title = text(data, "title", "actor_name", "channel_name").ifEmpty { "Huddle" }
        val body = text(data, "body", "text", "channel_name")
        val workspace = text(data, "workspace_name", "team_name")
        val payload = JSONObject(data as Map<*, *>).put("tag", tag).toString()
        val requestBase = tag.hashCode() and 0x3fffffff

        val joinIntent = PendingIntent.getActivity(
            context,
            requestBase * 2,
            Intent(context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra(NativeCallRing.EXTRA_ACTION, ACTION_JOIN)
                .putExtra(NativeCallRing.EXTRA_PAYLOAD, payload)
                .putExtra(EXTRA_TAG, tag),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val declineIntent = PendingIntent.getBroadcast(
            context,
            requestBase * 2 + 1,
            Intent(context, NativeCallActionReceiver::class.java)
                .setAction(ACTION_DECLINE)
                .putExtra(EXTRA_TAG, tag),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText(body)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setAutoCancel(true)
            .setTimeoutAfter(RING_TIMEOUT_MS)
            .setColor(0xFF0284C7.toInt())
            .setTicker(title)
            // Tapping the ring opens the huddle, like Join. No full-screen intent.
            .setContentIntent(joinIntent)
            .addAction(0, "Decline", declineIntent)
            .addAction(0, "Join", joinIntent)
        if (body.isNotEmpty() || workspace.isNotEmpty()) {
            val style = NotificationCompat.BigTextStyle().bigText(body).setBigContentTitle(title)
            if (workspace.isNotEmpty()) style.setSummaryText(workspace)
            builder.setStyle(style)
        }
        val notification = builder.build().apply { flags = flags or Notification.FLAG_INSISTENT }

        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit().putLong(KEY_NATIVE_PREFIX + tag, System.currentTimeMillis()).commit()
        try {
            nm.notify(tag, NOTIFICATION_ID, notification)
        } catch (t: Throwable) {
            prefs.edit().remove(KEY_NATIVE_PREFIX + tag).commit()
            Log.w(NativeCallRing.TAG, "huddle notify failed, Flutter will ring: ${t.javaClass.simpleName}")
            return
        }
        Log.i(NativeCallRing.TAG, "huddle ring shown tag=$tag")
    }

    /** Same settings as kGridHuddlesChannel (Dart), if Flutter has not created it yet. */
    private fun ensureChannel(nm: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(CHANNEL_ID, "Huddles", NotificationManager.IMPORTANCE_HIGH).apply {
            description = "Ringing alerts when a huddle starts in your Professional Space channels"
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
        nm.createNotificationChannel(channel)
    }

    /** Removes every ring (native or Flutter) for this huddle tag. */
    fun cancel(context: Context, tag: String) {
        if (tag.isEmpty()) return
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        try {
            nm?.cancel(tag, NOTIFICATION_ID)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                nm?.activeNotifications?.filter { it.tag == tag }?.forEach { nm.cancel(it.tag, it.id) }
            }
        } catch (_: Throwable) {
        }
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit().remove(KEY_NATIVE_PREFIX + tag).apply()
    }
}
