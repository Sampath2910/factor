package com.example.efactor_sdui

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import android.webkit.CookieManager
import androidx.core.app.NotificationCompat
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Foreground Service that keeps WebRTC audio and video streaming active when
 * the app is minimized, screen is locked, or user switches to another app
 * during an active Circle Connect call.
 *
 * Provides the persistent "Ongoing call · tap to return" status bar notification.
 */
class OngoingCallService : Service() {

    companion object {
        const val TAG = "OngoingCallService"
        const val NOTIFICATION_ID = 88412
        const val CHANNEL_ID = "grid_ongoing_calls_v1"
        const val CHANNEL_NAME = "Active Calls"

        const val ACTION_START_CALL = "com.example.efactor_sdui.action.START_ONGOING_CALL"
        const val ACTION_STOP_CALL = "com.example.efactor_sdui.action.STOP_ONGOING_CALL"
        const val ACTION_HANGUP = "com.example.efactor_sdui.action.HANGUP_ONGOING_CALL"
        /** Camera turned on / off mid-call: re-promote with / without the camera type. */
        const val ACTION_UPDATE_MEDIA = "com.example.efactor_sdui.action.UPDATE_ONGOING_CALL_MEDIA"
        const val EXTRA_VIDEO = "video"

        const val EXTRA_CALL_ID = "call_id"
        const val EXTRA_CALL_TYPE = "call_type"
        const val EXTRA_NAME = "name"
        const val EXTRA_IS_GROUP = "is_group"
        const val EXTRA_PEER_GRID_ID = "peer_grid_id"
        const val EXTRA_CONVERSATION_ID = "conversation_id"

        // Circle Connect end-call endpoint (symmetric hang-up, either party).
        private const val END_CALL_URL =
            "https://efactor.tech/index.php/grid-chat/api/call/end"
        private const val COOKIE_ORIGIN = "https://efactor.tech"
        /** "huddle" for a GRID huddle (notification "In a huddle · #channel"). */
        const val EXTRA_KIND = "kind"

        var isCallActive: Boolean = false
            private set
        var activeCallId: String? = null
            private set
    }

    private var wakeLock: PowerManager.WakeLock? = null
    private var lastName: String = ""
    private var lastIsGroup: Boolean = false
    private var lastKind: String = ""
    private var wifiLock: WifiManager.WifiLock? = null
    private var activePeerGridId: String = ""
    private var activeConversationId: String = ""
    private var activeIsGroup: Boolean = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: return START_NOT_STICKY

        when (action) {
            ACTION_START_CALL -> {
                val callId = intent.getStringExtra(EXTRA_CALL_ID) ?: ""
                val callType = intent.getStringExtra(EXTRA_CALL_TYPE) ?: "audio"
                val name = intent.getStringExtra(EXTRA_NAME) ?: ""
                val isGroup = intent.getBooleanExtra(EXTRA_IS_GROUP, false)
                activePeerGridId = intent.getStringExtra(EXTRA_PEER_GRID_ID) ?: ""
                activeConversationId = intent.getStringExtra(EXTRA_CONVERSATION_ID) ?: ""
                activeIsGroup = isGroup
                val kind = intent.getStringExtra(EXTRA_KIND) ?: ""

                startOngoingCallForeground(callId, callType, name, isGroup, kind)
            }
            ACTION_STOP_CALL -> {
                stopOngoingCallForeground()
            }
            ACTION_HANGUP -> {
                hangUpCall()
            }
            ACTION_UPDATE_MEDIA -> {
                val callId = activeCallId
                if (isCallActive && callId != null) {
                    val video = intent.getBooleanExtra(EXTRA_VIDEO, false)
                    Log.i(TAG, "Updating call media video=$video")
                    startOngoingCallForeground(
                        callId, if (video) "video" else "audio", lastName, lastIsGroup, lastKind,
                    )
                }
            }
        }

        return START_NOT_STICKY
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            val existing = notificationManager?.getNotificationChannel(CHANNEL_ID)
            if (existing == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    CHANNEL_NAME,
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Persistent notification for ongoing Circle Connect calls"
                    setShowBadge(false)
                    enableLights(false)
                    enableVibration(false)
                }
                notificationManager?.createNotificationChannel(channel)
            }
        }
    }

    private fun startOngoingCallForeground(
        callId: String,
        callType: String,
        name: String,
        isGroup: Boolean,
        kind: String = "",
    ) {
        Log.i(TAG, "Starting OngoingCallService for callId=$callId, type=$callType, name=$name, isGroup=$isGroup")
        isCallActive = true
        activeCallId = callId
        lastName = name
        lastIsGroup = isGroup
        lastKind = kind

        // Acquire partial WakeLock so CPU doesn't sleep during ongoing call audio/video streaming
        try {
            if (wakeLock == null) {
                val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager
                wakeLock = powerManager?.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "efactor:ongoing_call_wakelock"
                )?.apply {
                    setReferenceCounted(false)
                    acquire(2 * 60 * 60 * 1000L) // 2 hours max safety timeout
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed acquiring WakeLock: ${e.message}")
        }

        // Acquire WifiLock so Wi-Fi does not throttle when screen turns off
        try {
            if (wifiLock == null) {
                val wifiManager = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                @Suppress("DEPRECATION")
                wifiLock = wifiManager?.createWifiLock(
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF,
                    "efactor:ongoing_call_wifilock"
                )?.apply {
                    setReferenceCounted(false)
                    acquire()
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed acquiring WifiLock: ${e.message}")
        }

        // Reuse the existing singleTop MainActivity and its WebView.
        // Do not add data that would reload the chat URL; a reload ends the call.
        val tapIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
            putExtra("route_to_call", true)
            putExtra("call_id", callId)
        }
        val pendingIntent = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            tapIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val isVideo = callType.equals("video", ignoreCase = true)
        val isHuddle = kind.equals("huddle", ignoreCase = true)
        val title = when {
            isHuddle -> if (name.isNotBlank()) "In a huddle · $name" else "In a huddle"
            name.isNotBlank() -> name
            isGroup -> "Circle Connect Group Call"
            isVideo -> "Circle Connect Video Call"
            else -> "Circle Connect Voice Call"
        }
        val subtitle = if (isHuddle) {
            "Tap to return"
        } else if (isVideo) {
            "Ongoing video call · tap to return"
        } else {
            "Ongoing call · tap to return"
        }

        // "Hang up" action: ends the call server-side via call/end without
        // bringing the app forward (handled in-service, see hangUpCall()).
        val hangupIntent = Intent(this, OngoingCallService::class.java).apply {
            action = ACTION_HANGUP
        }
        val hangupPending = PendingIntent.getService(
            this,
            NOTIFICATION_ID + 1,
            hangupIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // Hang up only for a one-to-one Circle Connect call with a known peer:
        // call/end takes {call_id, peer_grid_id} and must never get a
        // conversation_id (that ends a group call for everyone). No button for
        // group calls or huddles.
        val canHangUp = !isHuddle && !isGroup && activePeerGridId.isNotBlank() && callId.isNotBlank()

        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText(subtitle)
            .setSubText(
                if (isHuddle) "Huddle"
                else if (isGroup) "Group Call"
                else (if (isVideo) "Video Call" else "Voice Call"),
            )
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setOngoing(true)
            .setAutoCancel(false)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(pendingIntent)
        if (canHangUp) {
            builder.addAction(R.drawable.ic_notification, "Hang up", hangupPending)
        }
        val notification = builder.build()

        promoteToForeground(notification, isVideo)
        // Audio focus/mode/routing are owned solely by CallAudioController
        // (startCallAudio/endCallAudio). This service keeps only the foreground
        // service, ongoing-call notification, PiP and background lifecycle.
    }

    /**
     * Android 14+ throws SecurityException if type phoneCall is used without a
     * dialer role or a self-managed ConnectionService. Voice uses microphone.
     * Video adds camera. A failed video start falls back to microphone only.
     */
    private fun promoteToForeground(notification: Notification, isVideo: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            startForeground(NOTIFICATION_ID, notification)
            Log.i(TAG, "Foreground service started without microphone type (API < 30)")
            return
        }

        val microphone = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        if (isVideo) {
            val microphoneAndCamera = microphone or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
            try {
                startForeground(NOTIFICATION_ID, notification, microphoneAndCamera)
                Log.i(TAG, "Foreground service type=microphone|camera")
                return
            } catch (e: Exception) {
                Log.w(TAG, "microphone|camera rejected, falling back to microphone: ${e.message}")
            }
        }

        startForeground(NOTIFICATION_ID, notification, microphone)
        Log.i(TAG, "Foreground service type=microphone")
    }

    /**
     * Hang up from the ongoing-call notification without bringing the app
     * forward. Posts Circle Connect's symmetric call/end with the WebView's
     * session cookie; Circle Connect then tears down the WebRTC session over
     * its realtime socket (reflected by `self_delivered`). The foreground
     * service + locks are released here regardless.
     */
    private fun hangUpCall() {
        val callId = activeCallId ?: ""
        val isGroup = activeIsGroup
        val peerGridId = activePeerGridId
        Log.i(TAG, "Hang up tapped: callId=$callId isGroup=$isGroup")
        if (isGroup || peerGridId.isBlank() || callId.isBlank()) {
            // Never end a group call for everyone from here.
            Log.w(TAG, "Hang up ignored: not a one-to-one call with a known peer")
            return
        }

        Thread {
            try {
                val cookie = CookieManager.getInstance().getCookie(COOKIE_ORIGIN) ?: ""
                val body = JSONObject().apply {
                    put("call_id", callId)
                    put("peer_grid_id", peerGridId)
                }.toString()

                val conn = (URL(END_CALL_URL).openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 15000
                    readTimeout = 15000
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json")
                    setRequestProperty("X-Requested-With", "XMLHttpRequest")
                    if (cookie.isNotEmpty()) setRequestProperty("Cookie", cookie)
                }
                conn.outputStream.use { it.write(body.toByteArray(Charsets.UTF_8)) }
                val code = conn.responseCode
                val stream = if (code in 200..299) conn.inputStream else conn.errorStream
                val resp = stream?.bufferedReader()?.use { it.readText() } ?: ""
                conn.disconnect()
                Log.i(TAG, "call/end -> HTTP $code $resp")
                if (code in 200..299) {
                    val selfDelivered = try {
                        JSONObject(resp).optInt("self_delivered", -1)
                    } catch (_: Exception) {
                        -1
                    }
                    if (selfDelivered == 0) {
                        Log.w(
                            TAG,
                            "call/end self_delivered=0: WebView never got teardown; " +
                                "mic may still be live (callId=$callId)"
                        )
                    }
                } else {
                    Log.w(TAG, "call/end failed HTTP $code for callId=$callId")
                }
            } catch (e: Exception) {
                Log.w(TAG, "call/end error: ${e.message}")
            } finally {
                Handler(Looper.getMainLooper()).post { stopOngoingCallForeground() }
            }
        }.start()
    }

    private fun stopOngoingCallForeground() {
        Log.i(TAG, "Stopping OngoingCallService for activeCallId=$activeCallId")
        isCallActive = false
        activeCallId = null

        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
            wakeLock = null
        } catch (e: Exception) {
            Log.w(TAG, "Error releasing wakeLock: ${e.message}")
        }

        try {
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
            }
            wifiLock = null
        } catch (e: Exception) {
            Log.w(TAG, "Error releasing wifiLock: ${e.message}")
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
        stopSelf()
    }

    override fun onDestroy() {
        stopOngoingCallForeground()
        super.onDestroy()
    }
}
