package com.example.efactor_sdui

import android.app.KeyguardManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationChannelGroup
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaScannerConnection
import android.media.Ringtone
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.MediaStore
import android.provider.Settings
import android.util.Base64
import android.util.Log
import android.util.Rational
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.WebView
import androidx.annotation.ChecksSdkIntAtLeast
import androidx.lifecycle.Lifecycle
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import androidx.webkit.ScriptHandler
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugins.webviewflutter.WebViewFlutterAndroidExternalApi
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

/**
 * Application host.
 *
 * Efactor Cloud / Provision / Discovery / Data are registered automatically by
 * the local `efactor_provisioning` Flutter plugin.
 *
 * This activity registers Android OS Wi-Fi capabilities and Circle Connect /
 * Professional Space WebKit cookie synchronization.
 */
class MainActivity : FlutterActivity() {
    companion object {
        private const val REQUEST_CODE_RINGTONE_PICKER = 9921
        private const val REQUEST_CODE_BATTERY_OPTI = 9922
        private const val PREFS_NAME = "FlutterSharedPreferences"
        private const val PREF_CALLS_CHANNEL_ID = "flutter.circle_connect_calls_channel_id"
        private const val PREF_MESSAGES_CHANNEL_ID = "flutter.circle_connect_messages_channel_id"
        private const val PREF_RINGTONE_CHOICE = "flutter.circle_connect_ringtone_choice"
        private const val PREF_RINGTONE_URI = "flutter.circle_connect_ringtone_uri"
        private const val PREF_RINGTONE_SOUND_ID = "flutter.circle_connect_ringtone_sound_id"
        private const val PREF_CALLS_CHANNEL_VER = "flutter.circle_connect_calls_channel_version"
        private const val PREF_NOTIF_CHOICE = "flutter.circle_connect_notification_choice"
        private const val PREF_NOTIF_URI = "flutter.circle_connect_notification_uri"
        private const val PREF_NOTIF_SOUND_ID = "flutter.circle_connect_notification_sound_id"
        private const val PREF_MESSAGES_CHANNEL_VER = "flutter.circle_connect_messages_channel_version"

        private const val ACTION_PIP_BUTTON = "com.example.efactor_sdui.action.PIP_BUTTON"
        private const val EXTRA_PIP_ACTION = "pip_action"

        /** Circle Connect channel of the running Flutter engine (null when none). */
        @Volatile
        private var dartChannel: MethodChannel? = null

        /** Native ring / answer launch waiting for Dart (cold start). */
        @Volatile
        private var pendingNativeCallLaunch: Map<String, String>? = null

        /**
         * Hands a native notification action (decline) to a running Flutter
         * engine. False when no engine is running, so the caller acts natively.
         */
        fun forwardCallActionToDart(action: String, payload: String?): Boolean {
            val channel = dartChannel ?: return false
            return try {
                channel.invokeMethod(
                    "nativeCallAction",
                    mapOf("action" to action, "payload" to (payload ?: "")),
                )
                true
            } catch (_: Throwable) {
                false
            }
        }
    }

    /** True while a native ring launch is on screen (keeps it over the lock screen). */
    private var nativeRingLaunch = false

    private lateinit var wifiNativeBridge: WifiNativeBridge
    private val subjectCutoutBridge = SubjectCutoutBridge()
    // Circle Connect App lock / Locked chats (window.CircleConnectLock).
    private var circleConnectLockBridge: CircleConnectLockBridge? = null
    // Huddle screen share (the page's getDisplayMedia).
    private var screenShareBridge: ScreenShareBridge? = null
    // Circle Connect: names from the phone's contacts (No. 5).
    private var contactsBridge: ContactsBridge? = null
    private var incomingRingtone: Ringtone? = null
    private var previewRingtone: Ringtone? = null
    private var pendingRingtoneResult: MethodChannel.Result? = null
    private var pendingRingtoneKind: String? = null
    private var pendingRequestId: String? = null
    private var pendingBatteryOptiResult: MethodChannel.Result? = null
    private val callWebViewHandler = Handler(Looper.getMainLooper())
    private val resumeCallWebViewRunnable = Runnable {
        if (OngoingCallService.isCallActive) {
            resumeCallWebViews()
        }
    }

    // --- Circle Connect picture-in-picture (small call window, Android 8+) ---
    // Only during a video call: Home / leaving the app opens the small window;
    // Back on the last page opens it too (leaveDuringCall). A voice call, or a
    // phone without PiP, sends the whole app to the background instead, so a
    // live call is never hidden inside the app with the mic on.

    /** A Circle Connect video call is connected (startOngoingCallService /
     *  startCallAudio / callMediaTypeChanged; cleared on stopOngoingCallService). */
    private var isVideoCallActive = false

    /** A GRID huddle is joined (huddleJoined .. huddleLeft / huddleEnded): the
     *  small window opens on leaving the app, audio or video, with Mute/Unmute
     *  and Leave buttons; closing the window counts as Leave. */
    private var huddlePipActive = false
    private var huddleMuted = false
    private var pipActionReceiverRegistered = false
    private val pipActionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val action = intent?.getStringExtra(EXTRA_PIP_ACTION) ?: return
            Log.i("CallPip", "pip button=$action")
            try {
                dartChannel?.invokeMethod("pipAction", mapOf("action" to action))
            } catch (_: Throwable) {
            }
        }
    }

    private val pipEligible: Boolean
        get() = isVideoCallActive || huddlePipActive
    private val pipHandler = Handler(Looper.getMainLooper())
    private val closePipAfterCallEnd = Runnable {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && isInPictureInPictureMode &&
            !OngoingCallService.isCallActive
        ) {
            moveTaskToBack(true)
        }
    }

    @ChecksSdkIntAtLeast(api = Build.VERSION_CODES.O)
    private fun canUsePip(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    @RequiresApi(Build.VERSION_CODES.O)
    private fun pipParams(): PictureInPictureParams =
        PictureInPictureParams.Builder()
            .setAspectRatio(Rational(9, 16))
            .setActions(if (huddlePipActive) huddlePipActions() else emptyList())
            .apply {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    setAutoEnterEnabled(pipEligible)
                    setSeamlessResizeEnabled(false)
                }
            }
            .build()

    /** Window buttons for a huddle: Mute / Unmute (from huddleState) and Leave. */
    @RequiresApi(Build.VERSION_CODES.O)
    private fun huddlePipActions(): List<RemoteAction> {
        fun button(action: String, label: String, icon: Int, code: Int): RemoteAction {
            val intent = Intent(ACTION_PIP_BUTTON)
                .setPackage(packageName)
                .putExtra(EXTRA_PIP_ACTION, action)
            val pending = PendingIntent.getBroadcast(
                this, code, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            return RemoteAction(Icon.createWithResource(this, icon), label, label, pending)
        }
        val mute = if (huddleMuted) {
            button("unmute", "Unmute", android.R.drawable.ic_lock_silent_mode_off, 7101)
        } else {
            button("mute", "Mute", android.R.drawable.ic_lock_silent_mode, 7101)
        }
        val leave = button("leave", "Leave", android.R.drawable.ic_menu_close_clear_cancel, 7102)
        return listOf(mute, leave)
    }

    private fun applyPipParams() {
        if (!canUsePip()) return
        try {
            setPictureInPictureParams(pipParams())
        } catch (e: IllegalStateException) {
            Log.w("CallPip", "setPictureInPictureParams failed: ${e.message}")
        }
    }

    private fun setHuddlePip(active: Boolean, muted: Boolean) {
        huddlePipActive = active
        huddleMuted = muted
        Log.i("CallPip", "huddle active=$active muted=$muted")
        if (active && !pipActionReceiverRegistered) {
            ContextCompat.registerReceiver(
                this,
                pipActionReceiver,
                IntentFilter(ACTION_PIP_BUTTON),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            pipActionReceiverRegistered = true
        }
        applyPipParams()
    }

    private fun setVideoCallActive(active: Boolean) {
        if (isVideoCallActive == active) return
        isVideoCallActive = active
        Log.i("CallPip", "videoCallActive=$active")
        applyPipParams()
    }

    /** False when not a video call / huddle, PiP unsupported, or switched off by the user. */
    private fun enterCallPip(): Boolean {
        if (!pipEligible || !OngoingCallService.isCallActive || !canUsePip()) return false
        return try {
            enterPictureInPictureMode(pipParams())
        } catch (e: IllegalStateException) {
            Log.w("CallPip", "enterPictureInPictureMode failed: ${e.message}")
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Android 12+ enters by itself (setAutoEnterEnabled).
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) enterCallPip()
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        // Window closed with X (not expanded back to full screen): the activity
        // is left stopped. For a huddle that counts as Leave (handled in Dart).
        val dismissed = !isInPictureInPictureMode &&
            lifecycle.currentState == Lifecycle.State.CREATED
        Log.i("CallPip", "inPip=$isInPictureInPictureMode dismissed=$dismissed")
        try {
            dartChannel?.invokeMethod(
                "pipChanged",
                mapOf("inPip" to isInPictureInPictureMode, "dismissed" to dismissed),
            )
        } catch (_: Throwable) {
        }
        // The small window is paused but visible: keep the call WebView running.
        if (isInPictureInPictureMode) scheduleCallWebViewResume()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        createDefaultNotificationChannels()
        try {
            ContextCompat.registerReceiver(
                this,
                userPresentReceiver,
                android.content.IntentFilter(Intent.ACTION_USER_PRESENT),
                ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            userPresentRegistered = true
        } catch (_: Throwable) {
        }
        huddleLaunchOf(intent)?.let { huddle ->
            // Native huddle ring Join / tap: Dart opens the huddle. Not a call,
            // so no lock-screen behaviour.
            pendingNativeCallLaunch = huddle
            Log.i(NativeCallRing.TAG, "cold launch action=huddle_join")
        }
        val nativeLaunch = NativeCallRing.launchOf(intent)
        if (nativeLaunch != null) {
            // Native ring notification (full-screen / Answer): Dart picks it up
            // with getPendingNativeCallLaunch once it starts.
            pendingNativeCallLaunch = nativeLaunch
            nativeRingLaunch = true
            Log.i(NativeCallRing.TAG, "cold launch action=${nativeLaunch["action"]}")
        }
        // Only show over / wake the lock screen when there is an active call.
        // For a normal launch the app must stay behind the keyguard like any
        // other app (Dart calls the `wakeAndUnlock` method channel for calls).
        if (OngoingCallService.isCallActive || nativeRingLaunch) {
            wakeAndUnlock()
        } else {
            clearShowWhenLocked()
        }
    }

    private fun createDefaultNotificationChannels() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return

            // Channel Groups
            notificationManager.createNotificationChannelGroup(
                NotificationChannelGroup("grid_chat_messages", "GRID Chat messages")
            )
            notificationManager.createNotificationChannelGroup(
                NotificationChannelGroup("grid_chat_activity", "GRID Chat activity")
            )

            // 1. Calls channel (in GRID Chat messages group, with user's saved ringtone)
            val ringtoneUri = getSavedRingtoneUri()
            val callsChannel = NotificationChannel(
                "calls",
                "Calls",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                group = "grid_chat_messages"
                description = "Circle Connect incoming voice and video calls"
                enableLights(true)
                enableVibration(true)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                val audioAttributes = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                setSound(ringtoneUri, audioAttributes)
            }
            notificationManager.createNotificationChannel(callsChannel)

            // 2. Messages channels (in GRID Chat messages group, with user's saved notification sound)
            val notifUri = getSavedNotificationUri()
            val msgAudioAttributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()

            val messagesChannel = NotificationChannel(
                "messages",
                "Messages",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                group = "grid_chat_messages"
                description = "Circle Connect direct chat messages"
                enableLights(true)
                enableVibration(true)
                setSound(notifUri, msgAudioAttributes)
            }
            notificationManager.createNotificationChannel(messagesChannel)

            val groupMessagesChannel = NotificationChannel(
                "group_messages",
                "Group messages",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                group = "grid_chat_messages"
                description = "Circle Connect group chat messages"
                enableLights(true)
                enableVibration(true)
                setSound(notifUri, msgAudioAttributes)
            }
            notificationManager.createNotificationChannel(groupMessagesChannel)

            // 3. Missed calls channel (in GRID Chat messages group)
            val missedCallsChannel = NotificationChannel(
                "missed_calls",
                "Missed calls",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                group = "grid_chat_messages"
                description = "Circle Connect missed call notifications"
                enableLights(true)
                enableVibration(true)
            }
            notificationManager.createNotificationChannel(missedCallsChannel)

            // 4. Professional Space (GRID) notification channel
            val activityChannel = NotificationChannel(
                "grid_activity",
                "Professional Space",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Notifications for posts, comments, connections, and activity in Professional Space"
                enableLights(true)
                enableVibration(true)
                setShowBadge(true)
            }
            notificationManager.createNotificationChannel(activityChannel)

            // Clean up old legacy channels that show under "Other"
            val channels = notificationManager.notificationChannels
            for (ch in channels) {
                if (ch.id.startsWith("grid_calls") || ch.id.startsWith("grid_messages")) {
                    try {
                        notificationManager.deleteNotificationChannel(ch.id)
                    } catch (_: Exception) {}
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // Bring this same Activity forward. Do not load the chat URL again.
        setIntent(intent)
        huddleLaunchOf(intent)?.let { huddle ->
            val channel = dartChannel
            if (channel != null) {
                Log.i(NativeCallRing.TAG, "warm launch action=huddle_join")
                channel.invokeMethod("nativeCallLaunch", huddle)
            } else {
                pendingNativeCallLaunch = huddle
            }
            return
        }
        wakeAndUnlock()
        val nativeLaunch = NativeCallRing.launchOf(intent) ?: return
        nativeRingLaunch = true
        val channel = dartChannel
        if (channel != null) {
            Log.i(NativeCallRing.TAG, "warm launch action=${nativeLaunch["action"]}")
            channel.invokeMethod("nativeCallLaunch", nativeLaunch)
        } else {
            pendingNativeCallLaunch = nativeLaunch
        }
    }

    /**
     * Shows the app over the lock screen and turns the screen on, WITHOUT
     * removing the lock (like WhatsApp): the call screen shows on top of the
     * keyguard, the phone stays locked underneath. Used for ringing, answering
     * and the ongoing call. Leaving the call asks for the unlock separately
     * ([requestUnlock]).
     */
    private fun wakeAndUnlock() {
        Log.i("FCM_DEBUG", "[NATIVE_WAKE] MainActivity.wakeAndUnlock() triggered: screen ON, shown over the lock screen (lock kept)")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            )
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    /** Native huddle ring Join / tap: removes the ring, returns the Dart launch. */
    private fun huddleLaunchOf(intent: Intent?): Map<String, String>? {
        if (intent?.getStringExtra(NativeCallRing.EXTRA_ACTION) != NativeHuddleRing.ACTION_JOIN) return null
        val payload = intent.getStringExtra(NativeCallRing.EXTRA_PAYLOAD) ?: return null
        NativeHuddleRing.cancel(applicationContext, intent.getStringExtra(NativeHuddleRing.EXTRA_TAG) ?: "")
        return mapOf("action" to NativeHuddleRing.ACTION_JOIN, "payload" to payload)
    }

    private fun isDeviceLocked(): Boolean {
        val keyguardManager = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        return keyguardManager?.isKeyguardLocked ?: false
    }

    /** Asks for the PIN / fingerprint. Calls [done] with true once unlocked. */
    private fun requestUnlock(done: (Boolean) -> Unit) {
        if (!isDeviceLocked()) {
            done(true)
            return
        }
        val keyguardManager = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (keyguardManager == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            @Suppress("DEPRECATION")
            window.addFlags(WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD)
            done(true)
            return
        }
        var answered = false
        fun reply(ok: Boolean) {
            if (answered) return
            answered = true
            done(ok)
        }
        keyguardManager.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
            override fun onDismissSucceeded() = reply(true)
            override fun onDismissCancelled() = reply(false)
            override fun onDismissError() = reply(false)
        })
    }

    /** "Phone unlocked" (ACTION_USER_PRESENT) -> Dart `deviceUnlocked`. */
    private val userPresentReceiver = object : android.content.BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != Intent.ACTION_USER_PRESENT) return
            Log.i(NativeCallRing.TAG, "device unlocked")
            try {
                dartChannel?.invokeMethod("deviceUnlocked", null)
            } catch (_: Throwable) {
            }
        }
    }
    private var userPresentRegistered = false

    /**
     * Reverts the show-over-lockscreen / turn-screen-on flags so the app does
     * NOT appear on top of the keyguard. Called on normal launch/resume when no
     * call is active, so the over-lock behaviour is scoped to active calls only.
     */
    private fun clearShowWhenLocked() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                setShowWhenLocked(false)
                setTurnScreenOn(false)
            } else {
                @Suppress("DEPRECATION")
                window.clearFlags(
                    WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                        WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
                )
            }
        } catch (_: Exception) {
        }
    }

    /** One document-start script per WebView (replaced when it changes). */
    private val documentStartScripts = mutableMapOf<Long, ScriptHandler>()

    @Suppress("DEPRECATION")
    private fun addDocumentStartScript(engine: FlutterEngine, webViewId: Long, script: String): Boolean {
        return try {
            if (!WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) return false
            val webView = WebViewFlutterAndroidExternalApi.getWebView(engine, webViewId) ?: return false
            documentStartScripts.remove(webViewId)?.remove()
            documentStartScripts[webViewId] =
                WebViewCompat.addDocumentStartJavaScript(webView, script, setOf("https://efactor.tech"))
            true
        } catch (e: Exception) {
            Log.w("DocStartScript", "not added: ${e.javaClass.simpleName}")
            false
        }
    }

    /** e.g. "1.0.0+5" (versionName + versionCode). */
    private fun appVersionString(): String = try {
        val info = packageManager.getPackageInfo(packageName, 0)
        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION") info.versionCode.toLong()
        }
        "${info.versionName ?: ""}+$code"
    } catch (_: Exception) {
        ""
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        wifiNativeBridge = WifiNativeBridge(this)
        wifiNativeBridge.register(flutterEngine)
        subjectCutoutBridge.register(flutterEngine)
        circleConnectLockBridge = CircleConnectLockBridge(this).also {
            it.register(flutterEngine)
        }
        screenShareBridge = ScreenShareBridge(this).also { it.register(flutterEngine) }
        contactsBridge = ContactsBridge(this).also { it.register(flutterEngine) }

        val circleConnectChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "tech.efactor/circle_connect",
        )
        val callAudio = CallAudioController(applicationContext, circleConnectChannel)
        dartChannel = circleConnectChannel
        circleConnectChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPendingNativeCallLaunch" -> {
                    val launch = pendingNativeCallLaunch
                    pendingNativeCallLaunch = null
                    result.success(launch)
                }
                "cancelNativeCallNotification" -> {
                    val callId = call.argument<String>("callId") ?: ""
                    NativeCallRing.cancel(applicationContext, callId)
                    nativeRingLaunch = false
                    result.success(true)
                }
                "startCallAudio" -> {
                    if (call.argument<Boolean>("video") == true && OngoingCallService.isCallActive) {
                        setVideoCallActive(true)
                    }
                    callAudio.startCallAudio(
                        call.argument<String>("callId"),
                        call.argument<Boolean>("video") ?: false,
                        call.argument<String>("preferredRoute"),
                    )
                    result.success(true)
                }
                "getCallAudioRoutes" -> {
                    callAudio.getCallAudioRoutes()
                    result.success(true)
                }
                "setCallAudioRoute" -> {
                    callAudio.setCallAudioRoute(
                        call.argument<String>("routeId"),
                        call.argument<String>("routeType"),
                    )
                    result.success(true)
                }
                "callMediaTypeChanged" -> {
                    if (OngoingCallService.isCallActive || isVideoCallActive) {
                        setVideoCallActive(call.argument<Boolean>("video") ?: false)
                    }
                    callAudio.callMediaTypeChanged(
                        call.argument<String>("callId"),
                        call.argument<Boolean>("video") ?: false,
                    )
                    result.success(true)
                }
                "endCallAudio" -> {
                    setVideoCallActive(false)
                    callAudio.endCallAudio(call.argument<String>("callId"))
                    result.success(true)
                }
                "wakeAndUnlock" -> {
                    wakeAndUnlock()
                    result.success(true)
                }
                "isDeviceLocked" -> result.success(isDeviceLocked())
                "requestUnlock" -> requestUnlock { ok -> result.success(ok) }
                "finishCallOverLockScreen" -> {
                    // Call ended while the phone is locked: back to the lock
                    // screen, nothing of the app left on top of it.
                    if (isDeviceLocked()) {
                        nativeRingLaunch = false
                        clearShowWhenLocked()
                        moveTaskToBack(true)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "getCookies" -> {
                    val url = call.argument<String>("url") ?: "https://efactor.tech"
                    val cookies = CookieManager.getInstance().getCookie(url) ?: ""
                    result.success(cookies)
                }
                "saveImageToGallery" -> {
                    val base64Data = call.argument<String>("base64") ?: ""
                    val fileName = call.argument<String>("fileName") ?: "grid-card.png"
                    val mimeType = call.argument<String>("mimeType") ?: "image/png"
                    val album = call.argument<String>("album")?.takeIf { it.isNotBlank() } ?: "GRID"
                    try {
                        val cleanBase64 = if (base64Data.contains(",")) {
                            base64Data.substringAfter(",")
                        } else {
                            base64Data
                        }.trim()
                        val bytes = Base64.decode(cleanBase64, Base64.DEFAULT)

                        val resolver = applicationContext.contentResolver
                        val contentValues = ContentValues().apply {
                            put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/" + album)
                                put(MediaStore.MediaColumns.IS_PENDING, 1)
                            }
                        }

                        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, contentValues)
                        if (uri != null) {
                            resolver.openOutputStream(uri)?.use { stream ->
                                stream.write(bytes)
                                stream.flush()
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                contentValues.clear()
                                contentValues.put(MediaStore.MediaColumns.IS_PENDING, 0)
                                resolver.update(uri, contentValues, null, null)
                            }
                            result.success(true)
                        } else {
                            val picturesDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
                            val gridDir = File(picturesDir, album)
                            if (!gridDir.exists()) gridDir.mkdirs()
                            val destFile = File(gridDir, fileName)
                            FileOutputStream(destFile).use { fos ->
                                fos.write(bytes)
                                fos.flush()
                            }
                            MediaScannerConnection.scanFile(
                                applicationContext,
                                arrayOf(destFile.absolutePath),
                                arrayOf(mimeType),
                                null
                            )
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        Log.e("MainActivity", "Error saving image to gallery", e)
                        result.error("SAVE_FAILED", e.message, null)
                    }
                }
                "saveVideoToGallery" -> {
                    val filePath = call.argument<String>("filePath") ?: ""
                    val fileName = call.argument<String>("fileName") ?: "GRID-video.mp4"
                    val mimeType = call.argument<String>("mimeType") ?: "video/mp4"
                    val album = call.argument<String>("album")?.takeIf { it.isNotBlank() } ?: "Circle Connect"
                    try {
                        val sourceFile = File(filePath)
                        if (!sourceFile.exists()) {
                            result.error("FILE_NOT_FOUND", "Source video file does not exist: $filePath", null)
                            return@setMethodCallHandler
                        }

                        val resolver = applicationContext.contentResolver
                        val contentValues = ContentValues().apply {
                            put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_MOVIES + "/" + album)
                                put(MediaStore.MediaColumns.IS_PENDING, 1)
                            }
                        }

                        val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, contentValues)
                        if (uri != null) {
                            resolver.openOutputStream(uri)?.use { outputStream ->
                                sourceFile.inputStream().use { inputStream ->
                                    inputStream.copyTo(outputStream)
                                }
                                outputStream.flush()
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                contentValues.clear()
                                contentValues.put(MediaStore.MediaColumns.IS_PENDING, 0)
                                resolver.update(uri, contentValues, null, null)
                            }
                            result.success(true)
                        } else {
                            val moviesDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES)
                            val targetDir = File(moviesDir, album)
                            if (!targetDir.exists()) targetDir.mkdirs()
                            val destFile = File(targetDir, fileName)
                            sourceFile.copyTo(destFile, overwrite = true)
                            MediaScannerConnection.scanFile(
                                applicationContext,
                                arrayOf(destFile.absolutePath),
                                arrayOf(mimeType),
                                null
                            )
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        Log.e("MainActivity", "Error saving video to gallery", e)
                        result.error("SAVE_FAILED", e.message, null)
                    }
                }
                "openFile" -> {
                    val filePath = call.argument<String>("filePath") ?: ""
                    val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                    try {
                        val file = File(filePath)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "File does not exist: $filePath", null)
                            return@setMethodCallHandler
                        }
                        val contentUri = FileProvider.getUriForFile(
                            applicationContext,
                            "${applicationContext.packageName}.fileprovider",
                            file
                        )
                        val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(contentUri, mimeType)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        val chooser = Intent.createChooser(viewIntent, "Open with").apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(chooser)
                        result.success(mapOf("success" to true, "type" to "done"))
                    } catch (e: Exception) {
                        Log.e("MainActivity", "Error opening file natively", e)
                        result.error("OPEN_FAILED", e.message, null)
                    }
                }
                "saveFileToDownloads" -> {
                    val filePath = call.argument<String>("filePath") ?: ""
                    val fileName = call.argument<String>("fileName") ?: "document"
                    val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                    try {
                        val sourceFile = File(filePath)
                        if (!sourceFile.exists()) {
                            result.error("FILE_NOT_FOUND", "Source file does not exist: $filePath", null)
                            return@setMethodCallHandler
                        }

                        val resolver = applicationContext.contentResolver
                        val contentValues = ContentValues().apply {
                            put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                            put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                                put(MediaStore.MediaColumns.IS_PENDING, 1)
                            }
                        }

                        val uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, contentValues)
                        } else {
                            null
                        }

                        if (uri != null) {
                            resolver.openOutputStream(uri)?.use { outputStream ->
                                sourceFile.inputStream().use { inputStream ->
                                    inputStream.copyTo(outputStream)
                                }
                                outputStream.flush()
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                contentValues.clear()
                                contentValues.put(MediaStore.MediaColumns.IS_PENDING, 0)
                                resolver.update(uri, contentValues, null, null)
                            }
                            result.success(true)
                        } else {
                            val downloadsDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
                            if (!downloadsDir.exists()) downloadsDir.mkdirs()
                            val destFile = File(downloadsDir, fileName)
                            sourceFile.copyTo(destFile, overwrite = true)
                            MediaScannerConnection.scanFile(
                                applicationContext,
                                arrayOf(destFile.absolutePath),
                                arrayOf(mimeType),
                                null
                            )
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        Log.e("MainActivity", "Error saving file to Downloads", e)
                        result.error("SAVE_FAILED", e.message, null)
                    }
                }
                "canDrawOverlays" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        result.success(Settings.canDrawOverlays(this))
                    } else {
                        result.success(true)
                    }
                }
                "openOverlaySettings" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        try {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName")
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            try {
                                val intent = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                                result.success(true)
                            } catch (e2: Exception) {
                                result.error("OVERLAY_ERROR", e2.message, null)
                            }
                        }
                    } else {
                        result.success(true)
                    }
                }
                "openNotificationChannelSettings" -> {
                    val channelId = call.argument<String>("channelId") ?: "calls"
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val intent = Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                putExtra(Settings.EXTRA_CHANNEL_ID, channelId)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } else {
                            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        try {
                            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e2: Exception) {
                            result.error("CHANNEL_SETTINGS_ERROR", e2.message, null)
                        }
                    }
                }
                "openAppNotificationSettings", "openNotificationSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } else {
                            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        try {
                            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e2: Exception) {
                            result.error("APP_NOTIF_SETTINGS_ERROR", e2.message, null)
                        }
                    }
                }
                "canUseFullScreenIntent" -> {
                    if (Build.VERSION.SDK_INT >= 34) {
                        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                        result.success(nm?.canUseFullScreenIntent() ?: true)
                    } else {
                        result.success(true)
                    }
                }
                "openFullScreenIntentSettings" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= 34) {
                            val intent = Intent("android.settings.MANAGE_APP_USE_FULL_SCREEN_INTENT").apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } else {
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }
                "isIgnoringBatteryOptimizations" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                        result.success(pm?.isIgnoringBatteryOptimizations(packageName) ?: true)
                    } else {
                        result.success(true)
                    }
                }
                "requestIgnoreBatteryOptimizations" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                        if (pm?.isIgnoringBatteryOptimizations(packageName) == true) {
                            result.success(true)
                        } else {
                            pendingBatteryOptiResult?.success(false)
                            pendingBatteryOptiResult = result
                            try {
                                val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                    data = Uri.parse("package:$packageName")
                                }
                                startActivityForResult(intent, REQUEST_CODE_BATTERY_OPTI)
                            } catch (e: Exception) {
                                try {
                                    val fallbackIntent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                                    startActivityForResult(fallbackIntent, REQUEST_CODE_BATTERY_OPTI)
                                } catch (e2: Exception) {
                                    pendingBatteryOptiResult = null
                                    result.error("BATTERY_OPTI_ERROR", e2.message, null)
                                }
                            }
                        }
                    } else {
                        result.success(true)
                    }
                }
                "openAutostartSettings" -> {
                    val opened = openOemAutostartSettings()
                    result.success(opened)
                }
                "getDeviceManufacturer" -> {
                    result.success(Build.MANUFACTURER.lowercase())
                }
                "startOngoingCallService" -> {
                    val callId = call.argument<String>("callId") ?: ""
                    val callType = call.argument<String>("callType") ?: "audio"
                    val name = call.argument<String>("name") ?: ""
                    val isGroup = call.argument<Boolean>("isGroup") ?: false
                    val peerGridId = call.argument<String>("peerGridId") ?: ""
                    val conversationId = call.argument<String>("conversationId") ?: ""
                    val kind = call.argument<String>("kind") ?: ""
                    setVideoCallActive(callType.equals("video", ignoreCase = true))

                    val serviceIntent = Intent(this, OngoingCallService::class.java).apply {
                        action = OngoingCallService.ACTION_START_CALL
                        putExtra(OngoingCallService.EXTRA_CALL_ID, callId)
                        putExtra(OngoingCallService.EXTRA_CALL_TYPE, callType)
                        putExtra(OngoingCallService.EXTRA_NAME, name)
                        putExtra(OngoingCallService.EXTRA_IS_GROUP, isGroup)
                        putExtra(OngoingCallService.EXTRA_PEER_GRID_ID, peerGridId)
                        putExtra(OngoingCallService.EXTRA_CONVERSATION_ID, conversationId)
                        putExtra(OngoingCallService.EXTRA_KIND, kind)
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        ContextCompat.startForegroundService(this, serviceIntent)
                    } else {
                        startService(serviceIntent)
                    }
                    result.success(true)
                }
                "stopOngoingCallService" -> {
                    val serviceIntent = Intent(this, OngoingCallService::class.java).apply {
                        action = OngoingCallService.ACTION_STOP_CALL
                    }
                    startService(serviceIntent)
                    setVideoCallActive(false)
                    if (huddlePipActive) setHuddlePip(false, false)
                    // Call ended in the small window: let "Call ended" show for a
                    // moment, then close the window (the user stays in the other app).
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && isInPictureInPictureMode) {
                        pipHandler.removeCallbacks(closePipAfterCallEnd)
                        pipHandler.postDelayed(closePipAfterCallEnd, 1000)
                    }
                    result.success(true)
                }
                "updateOngoingCallMedia" -> {
                    if (OngoingCallService.isCallActive) {
                        val serviceIntent = Intent(this, OngoingCallService::class.java).apply {
                            action = OngoingCallService.ACTION_UPDATE_MEDIA
                            putExtra(OngoingCallService.EXTRA_VIDEO, call.argument<Boolean>("video") ?: false)
                        }
                        // Already a foreground service: a plain start delivers the update.
                        startService(serviceIntent)
                    }
                    result.success(true)
                }
                "setHuddlePip" -> {
                    setHuddlePip(
                        call.argument<Boolean>("active") ?: false,
                        call.argument<Boolean>("muted") ?: false,
                    )
                    result.success(true)
                }
                "leaveDuringCall" -> {
                    // Back on the last page during a call: video -> small window;
                    // voice call or no PiP -> the whole app to the background.
                    val pip = enterCallPip()
                    if (!pip) moveTaskToBack(true)
                    Log.i("CallPip", "leaveDuringCall pip=$pip")
                    result.success(pip)
                }
                "isInPip" -> {
                    result.success(
                        Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && isInPictureInPictureMode,
                    )
                }
                "isOngoingCallActive" -> {
                    result.success(OngoingCallService.isCallActive)
                }
                "getAppVersion" -> result.success(appVersionString())
                "addDocumentStartScript" -> {
                    // Circle Connect: a script that runs before the page's own
                    // scripts, only for https://efactor.tech (CircleConnectPush).
                    val id = (call.argument<Number>("webViewId"))?.toLong()
                    val script = call.argument<String>("script") ?: ""
                    result.success(
                        if (id != null && script.isNotEmpty()) {
                            addDocumentStartScript(flutterEngine, id, script)
                        } else {
                            false
                        },
                    )
                }
                "startIncomingRing" -> {
                    startIncomingRing()
                    result.success(true)
                }
                "stopIncomingRing" -> {
                    stopIncomingRing()
                    result.success(true)
                }
                "pickSystemSound" -> {
                    val kind = call.argument<String>("kind") ?: "ringtone"
                    val requestId = call.argument<String>("requestId") ?: ""
                    val currentUri = call.argument<String>("currentUri") ?: ""

                    pendingRingtoneResult = result
                    pendingRingtoneKind = kind
                    pendingRequestId = requestId

                    val intent = Intent(RingtoneManager.ACTION_RINGTONE_PICKER).apply {
                        val type = if (kind == "notification") RingtoneManager.TYPE_NOTIFICATION else RingtoneManager.TYPE_RINGTONE
                        putExtra(RingtoneManager.EXTRA_RINGTONE_TYPE, type)
                        putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, true)
                        putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
                        if (currentUri.isNotBlank()) {
                            try {
                                putExtra(RingtoneManager.EXTRA_RINGTONE_EXISTING_URI, Uri.parse(currentUri))
                            } catch (_: Exception) {}
                        }
                    }
                    try {
                        startActivityForResult(intent, REQUEST_CODE_RINGTONE_PICKER)
                    } catch (e: Exception) {
                        pendingRingtoneResult = null
                        pendingRingtoneKind = null
                        pendingRequestId = null
                        result.error("PICKER_ERROR", e.message, null)
                    }
                }
                "setAppSound" -> {
                    val kind = call.argument<String>("kind") ?: "ringtone"
                    val choice = call.argument<String>("choice") ?: "phone_default"
                    val uri = call.argument<String>("uri") ?: ""
                    val soundId = call.argument<String>("soundId") ?: ""
                    handleSetAppSound(kind, choice, uri, soundId, result)
                }
                "playAppSound" -> {
                    val kind = call.argument<String>("kind") ?: "ringtone"
                    handlePlayAppSound(kind, result)
                }
                "stopAppSound" -> {
                    stopPreviewSound()
                    result.success(true)
                }
                "launchAppByPackage" -> {
                    // Opens another installed app by package name (schema-driven,
                    // e.g. Google Home "manage.package"). Returns false when it is
                    // not installed so Flutter opens the fallback URL instead.
                    // startActivity + ActivityNotFoundException needs no <queries>.
                    val pkg = call.argument<String>("package")?.trim().orEmpty()
                    if (pkg.isEmpty()) {
                        result.success(false)
                    } else {
                        try {
                            val intent = packageManager.getLaunchIntentForPackage(pkg)
                                ?: Intent(Intent.ACTION_MAIN).apply {
                                    addCategory(Intent.CATEGORY_LAUNCHER)
                                    setPackage(pkg)
                                }
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                }
                "openUrlInPackage" -> {
                    // Opens a link directly in one app (schema-driven, e.g. the
                    // Google Home linking deep link). Targeting the package skips
                    // Android's app-link verification, so it works even when the
                    // OEM (e.g. Vivo FunTouch) leaves "Open supported links" off.
                    // Returns false when the app isn't installed or doesn't accept
                    // the link, so Flutter falls back to the browser.
                    val url = call.argument<String>("url")?.trim().orEmpty()
                    val pkg = call.argument<String>("package")?.trim().orEmpty()
                    if (url.isEmpty() || pkg.isEmpty()) {
                        result.success(false)
                    } else {
                        try {
                            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                setPackage(pkg)
                                addCategory(Intent.CATEGORY_BROWSABLE)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                }
                "getActiveNotificationChannels" -> {
                    val prefs = getPrefs()
                    val callsChannelId = prefs.getString(PREF_CALLS_CHANNEL_ID, "calls") ?: "calls"
                    val messagesChannelId = prefs.getString(PREF_MESSAGES_CHANNEL_ID, "messages") ?: "messages"
                    result.success(mapOf(
                        "callsChannelId" to callsChannelId,
                        "messagesChannelId" to messagesChannelId
                    ))
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onPause() {
        super.onPause()
        NativeCallRing.appInForeground = false
        scheduleCallWebViewResume()
    }

    override fun onStop() {
        super.onStop()
        // Home / Recents hides the window after onPause, and WebView pauses itself then.
        scheduleCallWebViewResume()
    }

    override fun onResume() {
        callWebViewHandler.removeCallbacks(resumeCallWebViewRunnable)
        super.onResume()
        NativeCallRing.appInForeground = true
        // When resuming outside an active call, ensure the app is not left
        // showing over the lock screen (e.g. after a prior call enabled it).
        // A native ring launch stays over the lock screen until handled.
        if (!OngoingCallService.isCallActive && !nativeRingLaunch) {
            clearShowWhenLocked()
        }
    }

    /**
     * Flutter calls WebView.onPause() after the Activity pauses. Timers alone
     * do not restore the mic and camera. onResume() on the same WebView does.
     */
    private fun scheduleCallWebViewResume() {
        if (!OngoingCallService.isCallActive) return
        resumeCallWebViews()
        callWebViewHandler.removeCallbacks(resumeCallWebViewRunnable)
        window?.decorView?.post(resumeCallWebViewRunnable)
        callWebViewHandler.postDelayed(resumeCallWebViewRunnable, 250)
    }

    private fun resumeCallWebViews() {
        val root = window?.decorView ?: return
        resumeWebViewTree(root)
    }

    private fun resumeWebViewTree(view: View) {
        if (view is WebView) {
            try {
                view.onResume()
                view.resumeTimers()
            } catch (_: Exception) {
            }
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                resumeWebViewTree(view.getChildAt(i))
            }
        }
    }

    private fun openOemAutostartSettings(): Boolean {
        val autostartIntents = listOf(
            // Xiaomi / Poco / Redmi
            Intent().setComponent(ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity")),
            // Vivo / iQOO
            Intent().setComponent(ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity")),
            Intent().setComponent(ComponentName("com.vivo.permissionmanager", "com.vivo.permissionmanager.activity.BgStartUpManagerActivity")),
            Intent().setComponent(ComponentName("com.iqoo.secure", "com.iqoo.secure.MainGuideActivity")),
            // Oppo / Realme
            Intent().setComponent(ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity")),
            Intent().setComponent(ComponentName("com.oppo.safe", "com.oppo.safe.permission.startup.StartupAppListActivity")),
            Intent().setComponent(ComponentName("com.coloros.safecenter", "com.coloros.safecenter.startupapp.StartupAppListActivity")),
            // Huawei / Honor
            Intent().setComponent(ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.optimize.process.ProtectActivity")),
            Intent().setComponent(ComponentName("com.huawei.systemmanager", "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity")),
            // Samsung Device Care
            Intent().setComponent(ComponentName("com.samsung.android.lool", "com.samsung.android.sm.battery.ui.BatteryActivity")),
            Intent().setComponent(ComponentName("com.samsung.android.sm", "com.samsung.android.sm.ui.battery.BatteryActivity"))
        )

        for (intent in autostartIntents) {
            try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(intent)
                return true
            } catch (_: Exception) {}
        }

        // Generic fallback to Application Details Settings
        try {
            val genericIntent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(genericIntent)
            return true
        } catch (_: Exception) {
            return false
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        contactsBridge?.handlePermissionResult(requestCode, grantResults)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (circleConnectLockBridge?.handleActivityResult(requestCode, resultCode) == true) return
        if (screenShareBridge?.handleActivityResult(requestCode, resultCode, data) == true) return
        if (requestCode == REQUEST_CODE_BATTERY_OPTI) {
            val res = pendingBatteryOptiResult
            pendingBatteryOptiResult = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                res?.success(pm?.isIgnoringBatteryOptimizations(packageName) ?: true)
            } else {
                res?.success(true)
            }
            return
        }
        if (requestCode == REQUEST_CODE_RINGTONE_PICKER) {
            val res = pendingRingtoneResult
            val reqId = pendingRequestId ?: ""
            val kind = pendingRingtoneKind ?: "ringtone"
            pendingRingtoneResult = null
            pendingRequestId = null
            pendingRingtoneKind = null

            if (resultCode == RESULT_OK && data != null) {
                val uri: Uri? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    data.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    data.getParcelableExtra(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
                }
                if (uri != null) {
                    val title = try {
                        RingtoneManager.getRingtone(applicationContext, uri)?.getTitle(applicationContext) ?: "Selected Sound"
                    } catch (_: Exception) {
                        "Selected Sound"
                    }
                    res?.success(mapOf(
                        "requestId" to reqId,
                        "kind" to kind,
                        "uri" to uri.toString(),
                        "title" to title,
                        "cancelled" to false
                    ))
                    return
                }
            }
            res?.success(mapOf(
                "requestId" to reqId,
                "kind" to kind,
                "cancelled" to true
            ))
        }
    }

    private fun getPrefs(): SharedPreferences {
        return getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    private fun getSavedRingtoneUri(): Uri? {
        val prefs = getPrefs()
        val choice = prefs.getString(PREF_RINGTONE_CHOICE, "phone_default") ?: "phone_default"
        val uriStr = prefs.getString(PREF_RINGTONE_URI, "") ?: ""
        val soundId = prefs.getString(PREF_RINGTONE_SOUND_ID, "") ?: ""
        return resolveSoundUri("ringtone", choice, uriStr, soundId)
    }

    private fun getSavedNotificationUri(): Uri? {
        val prefs = getPrefs()
        val choice = prefs.getString(PREF_NOTIF_CHOICE, "phone_default") ?: "phone_default"
        val uriStr = prefs.getString(PREF_NOTIF_URI, "") ?: ""
        val soundId = prefs.getString(PREF_NOTIF_SOUND_ID, "") ?: ""
        return resolveSoundUri("notification", choice, uriStr, soundId)
    }

    private fun resolveSoundUri(kind: String, choice: String, uriStr: String, soundId: String): Uri? {
        val isRingtone = (kind == "ringtone")
        val defaultUri = if (isRingtone) {
            Settings.System.DEFAULT_RINGTONE_URI
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        } else {
            Settings.System.DEFAULT_NOTIFICATION_URI
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        }

        return when (choice) {
            "phone_sound" -> {
                if (uriStr.isNotBlank()) {
                    try {
                        Uri.parse(uriStr)
                    } catch (_: Exception) {
                        defaultUri
                    }
                } else {
                    defaultUri
                }
            }
            "app_sound" -> {
                if (soundId.isNotBlank()) {
                    val rawName = soundId.replace('-', '_').lowercase()
                    val resId = resources.getIdentifier(rawName, "raw", packageName)
                    if (resId != 0) {
                        Uri.parse("android.resource://$packageName/raw/$rawName")
                    } else {
                        defaultUri
                    }
                } else {
                    defaultUri
                }
            }
            "custom", "phone_default" -> defaultUri
            else -> defaultUri
        }
    }

    private fun handleSetAppSound(
        kind: String,
        choice: String,
        uri: String,
        soundId: String,
        result: MethodChannel.Result
    ) {
        val prefs = getPrefs()
        val isRingtone = (kind == "ringtone")
        val choicePref = if (isRingtone) PREF_RINGTONE_CHOICE else PREF_NOTIF_CHOICE
        val uriPref = if (isRingtone) PREF_RINGTONE_URI else PREF_NOTIF_URI
        val soundIdPref = if (isRingtone) PREF_RINGTONE_SOUND_ID else PREF_NOTIF_SOUND_ID
        val channelIdPref = if (isRingtone) PREF_CALLS_CHANNEL_ID else PREF_MESSAGES_CHANNEL_ID
        val targetChannelId = if (isRingtone) "calls" else "messages"

        val oldChoice = prefs.getString(choicePref, "") ?: ""
        val oldUri = prefs.getString(uriPref, "") ?: ""
        val oldSoundId = prefs.getString(soundIdPref, "") ?: ""
        val currentChannelId = prefs.getString(channelIdPref, targetChannelId) ?: targetChannelId

        // If nothing changed, do not recreate channel
        if (oldChoice == choice && oldUri == uri && oldSoundId == soundId && prefs.contains(channelIdPref)) {
            result.success(mapOf("changed" to false, "channelId" to currentChannelId))
            return
        }

        val resolvedUri = resolveSoundUri(kind, choice, uri, soundId)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            if (notificationManager != null) {
                if (isRingtone) {
                    try {
                        notificationManager.deleteNotificationChannel("calls")
                    } catch (_: Exception) {}

                    val channel = NotificationChannel(
                        "calls",
                        "Calls",
                        NotificationManager.IMPORTANCE_HIGH
                    ).apply {
                        group = "grid_chat_messages"
                        description = "Circle Connect incoming voice and video calls"
                        enableVibration(true)
                        enableLights(true)
                        lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                        val audioAttributes = AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                        setSound(resolvedUri, audioAttributes)
                    }
                    notificationManager.createNotificationChannel(channel)
                } else {
                    try {
                        notificationManager.deleteNotificationChannel("messages")
                        notificationManager.deleteNotificationChannel("group_messages")
                    } catch (_: Exception) {}

                    val audioAttributes = AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()

                    val directMsgChannel = NotificationChannel(
                        "messages",
                        "Messages",
                        NotificationManager.IMPORTANCE_HIGH
                    ).apply {
                        group = "grid_chat_messages"
                        description = "Circle Connect direct chat messages"
                        enableVibration(true)
                        enableLights(true)
                        setSound(resolvedUri, audioAttributes)
                    }
                    notificationManager.createNotificationChannel(directMsgChannel)

                    val groupMsgChannel = NotificationChannel(
                        "group_messages",
                        "Group messages",
                        NotificationManager.IMPORTANCE_HIGH
                    ).apply {
                        group = "grid_chat_messages"
                        description = "Circle Connect group chat messages"
                        enableVibration(true)
                        enableLights(true)
                        setSound(resolvedUri, audioAttributes)
                    }
                    notificationManager.createNotificationChannel(groupMsgChannel)
                }
            }
        }

        prefs.edit()
            .putString(choicePref, choice)
            .putString(uriPref, uri)
            .putString(soundIdPref, soundId)
            .putString(channelIdPref, targetChannelId)
            .apply()

        Log.i("MainActivity", "[SOUND] Updated $kind sound to choice=$choice, channel=$targetChannelId")
        result.success(mapOf("changed" to true, "channelId" to targetChannelId))
    }

    private fun handlePlayAppSound(kind: String, result: MethodChannel.Result) {
        val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        if (audioManager != null && audioManager.ringerMode != AudioManager.RINGER_MODE_NORMAL) {
            Log.i("MainActivity", "[SOUND] Skipping playAppSound because ringerMode is ${audioManager.ringerMode}")
            result.success(false)
            return
        }

        stopPreviewSound()

        val isRingtone = (kind == "ringtone")
        val resolvedUri = if (isRingtone) getSavedRingtoneUri() else getSavedNotificationUri()

        try {
            val tone = RingtoneManager.getRingtone(applicationContext, resolvedUri)
            if (tone != null) {
                val usage = if (isRingtone) AudioAttributes.USAGE_NOTIFICATION_RINGTONE else AudioAttributes.USAGE_NOTIFICATION
                tone.audioAttributes = AudioAttributes.Builder()
                    .setUsage(usage)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    tone.isLooping = isRingtone
                }
                tone.play()
                previewRingtone = tone
                result.success(true)
                return
            }
        } catch (e: Exception) {
            Log.w("MainActivity", "playAppSound failed: ${e.message}")
        }
        result.success(false)
    }

    private fun stopPreviewSound() {
        try {
            previewRingtone?.stop()
        } catch (_: Exception) {}
        previewRingtone = null
    }

    override fun onDestroy() {
        if (pipActionReceiverRegistered) {
            try {
                unregisterReceiver(pipActionReceiver)
            } catch (_: Throwable) {
            }
            pipActionReceiverRegistered = false
        }
        NativeCallRing.appInForeground = false
        dartChannel = null
        if (userPresentRegistered) {
            try {
                unregisterReceiver(userPresentReceiver)
            } catch (_: Throwable) {
            }
            userPresentRegistered = false
        }
        stopIncomingRing()
        stopPreviewSound()
        callWebViewHandler.removeCallbacks(resumeCallWebViewRunnable)
        if (::wifiNativeBridge.isInitialized) {
            wifiNativeBridge.dispose()
        }
        super.onDestroy()
    }

    private fun startIncomingRing() {
        stopIncomingRing()
        try {
            val uri = getSavedRingtoneUri()
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            val tone = RingtoneManager.getRingtone(applicationContext, uri)
            tone?.audioAttributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                tone?.isLooping = true
            }
            tone?.play()
            incomingRingtone = tone
        } catch (e: Exception) {
            Log.w("IncomingRing", "ringtone failed: ${e.message}")
        }
        try {
            val pattern = longArrayOf(0, 700, 500, 700, 800)
            val vibrator = incomingVibrator()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                vibrator?.vibrate(pattern, 0)
            }
        } catch (e: Exception) {
            Log.w("IncomingRing", "vibrate failed: ${e.message}")
        }
    }

    private fun stopIncomingRing() {
        try {
            incomingRingtone?.stop()
        } catch (_: Exception) {
        }
        incomingRingtone = null
        try {
            incomingVibrator()?.cancel()
        } catch (_: Exception) {
        }
    }

    private fun incomingVibrator(): Vibrator? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val manager = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
            manager?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
    }
}
