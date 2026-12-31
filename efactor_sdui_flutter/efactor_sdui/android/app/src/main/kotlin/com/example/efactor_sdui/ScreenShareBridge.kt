package com.example.efactor_sdui

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Handler
import android.os.Looper
import android.util.DisplayMetrics
import android.util.Log
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.webrtc.DataChannel
import org.webrtc.DefaultVideoDecoderFactory
import org.webrtc.DefaultVideoEncoderFactory
import org.webrtc.EglBase
import org.webrtc.IceCandidate
import org.webrtc.MediaConstraints
import org.webrtc.MediaStream
import org.webrtc.PeerConnection
import org.webrtc.PeerConnectionFactory
import org.webrtc.RtpReceiver
import org.webrtc.ScreenCapturerAndroid
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import org.webrtc.SurfaceTextureHelper
import org.webrtc.VideoSource
import org.webrtc.VideoTrack
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Huddle screen share on Android (Flutter side:
 * lib/services/screen_share_service.dart; page side: the app's
 * `navigator.mediaDevices.getDisplayMedia()` for the GRID page, agreed with
 * the GRID team).
 *
 * Android WebView has no getDisplayMedia, so the app captures the screen
 * (MediaProjection, with Android's own consent each time) and hands it to the
 * page as a normal video track over a WebRTC connection inside the phone:
 * this side sends the offer, the page answers, both exchange candidates
 * through the app. The page's own huddle code then shares that track as it
 * does on desktop.
 *
 * Nothing here runs until the page asks to share; the WebRTC library is
 * loaded only then.
 */
class ScreenShareBridge(private val activity: Activity) {
    companion object {
        const val CHANNEL = "tech.efactor/screen_share"
        const val REQUEST_CODE_SCREEN_CAPTURE = 9924
        private const val TAG = "ScreenShare"
        private const val MAX_LONG_SIDE = 1280
        private const val FPS = 15
    }

    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var pendingStart: MethodChannel.Result? = null

    private var factory: PeerConnectionFactory? = null
    private var eglBase: EglBase? = null
    private var capturer: ScreenCapturerAndroid? = null
    private var surfaceHelper: SurfaceTextureHelper? = null
    private var source: VideoSource? = null
    private var track: VideoTrack? = null
    private var peer: PeerConnection? = null
    private var captureWidth = 0
    private var captureHeight = 0

    /** The phone turned: send the new shape, not a stretched picture. */
    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {}
        override fun onDisplayRemoved(displayId: Int) {}
        override fun onDisplayChanged(displayId: Int) {
            val cap = capturer ?: return
            val (w, h) = captureSize()
            if (w == captureWidth && h == captureHeight) return
            captureWidth = w
            captureHeight = h
            try {
                cap.changeCaptureFormat(w, h, FPS)
                Log.i(TAG, "rotated: ${w}x$h")
            } catch (e: Exception) {
                Log.w(TAG, "could not change format: ${e.javaClass.simpleName}")
            }
        }
    }

    private val active: Boolean get() = peer != null || capturer != null

    fun register(engine: FlutterEngine) {
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> start(result)
                    "signal" -> {
                        signal(call.arguments as? Map<*, *>)
                        result.success(true)
                    }
                    "stop" -> {
                        stop("page")
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    // ------------------------------------------------------------ consent

    private fun start(result: MethodChannel.Result) {
        if (pendingStart != null || active) {
            result.error("busy", null, null)
            return
        }
        val manager = activity.getSystemService(MediaProjectionManager::class.java)
        if (manager == null) {
            result.error("unavailable", null, null)
            return
        }
        pendingStart = result
        try {
            // NO_USER_ACTION: the consent screen is not "the user left the
            // app", so it never opens the huddle small window by itself.
            val intent = manager.createScreenCaptureIntent()
                .addFlags(Intent.FLAG_ACTIVITY_NO_USER_ACTION)
            activity.startActivityForResult(intent, REQUEST_CODE_SCREEN_CAPTURE)
        } catch (e: Exception) {
            Log.w(TAG, "consent screen not opened: ${e.javaClass.simpleName}")
            pendingStart = null
            result.error("failed", null, null)
        }
    }

    /** MainActivity forwards the consent result here. */
    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_SCREEN_CAPTURE) return false
        val result = pendingStart
        if (resultCode != Activity.RESULT_OK || data == null) {
            Log.i(TAG, "consent declined")
            pendingStart = null
            result?.error("cancelled", null, null)
            return true
        }
        // Android 14+: the mediaProjection foreground service must run first.
        ScreenShareService.onStarted = { main.post { begin(data) } }
        ScreenShareService.onStopRequested = { main.post { stop("notification") } }
        try {
            ContextCompat.startForegroundService(
                activity, Intent(activity, ScreenShareService::class.java),
            )
        } catch (e: Exception) {
            Log.w(TAG, "service not started: ${e.javaClass.simpleName}")
            ScreenShareService.onStarted = null
            pendingStart = null
            result?.error("failed", null, null)
        }
        return true
    }

    // ------------------------------------------------------------ capture

    private fun begin(permission: Intent) {
        val result = pendingStart
        try {
            val f = ensureFactory()
            val egl = eglBase!!.eglBaseContext
            val cap = ScreenCapturerAndroid(permission, object : MediaProjection.Callback() {
                override fun onStop() {
                    // The system's own "Stop sharing".
                    main.post { stop("system") }
                }
            })
            val helper = SurfaceTextureHelper.create("EfactorScreenShare", egl)
            val src = f.createVideoSource(true)
            cap.initialize(helper, activity.applicationContext, src.capturerObserver)
            val (width, height) = captureSize()
            cap.startCapture(width, height, FPS)
            captureWidth = width
            captureHeight = height
            capturer = cap
            try {
                (activity.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager)
                    ?.registerDisplayListener(displayListener, main)
            } catch (_: Exception) {}
            surfaceHelper = helper
            source = src
            val videoTrack = f.createVideoTrack("efactor-screen-video", src)
            track = videoTrack

            val config = PeerConnection.RTCConfiguration(emptyList()).apply {
                sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
            }
            val pc = f.createPeerConnection(config, peerObserver)
                ?: throw IllegalStateException("no peer connection")
            peer = pc
            pc.addTrack(videoTrack, listOf("efactor-screen"))
            pc.createOffer(object : SimpleSdp() {
                override fun onCreateSuccess(offer: SessionDescription) {
                    pc.setLocalDescription(object : SimpleSdp() {
                        override fun onSetSuccess() {
                            main.post {
                                send(mapOf("type" to "offer", "sdp" to offer.description))
                                pendingStart = null
                                result?.success(true)
                            }
                        }

                        override fun onSetFailure(error: String?) {
                            main.post { failStart("set offer") }
                        }
                    }, offer)
                }

                override fun onCreateFailure(error: String?) {
                    main.post { failStart("create offer") }
                }
            }, MediaConstraints())
            Log.i(TAG, "capturing ${width}x$height @ $FPS fps")
        } catch (e: Exception) {
            Log.w(TAG, "capture failed: ${e.javaClass.simpleName}")
            failStart("capture")
        }
    }

    private fun failStart(step: String) {
        Log.w(TAG, "start failed at $step")
        val result = pendingStart
        pendingStart = null
        stop("failed", notifyPage = false)
        result?.error("failed", null, null)
    }

    private fun ensureFactory(): PeerConnectionFactory {
        factory?.let { return it }
        PeerConnectionFactory.initialize(
            PeerConnectionFactory.InitializationOptions.builder(activity.applicationContext)
                .createInitializationOptions(),
        )
        val egl = EglBase.create()
        eglBase = egl
        val created = PeerConnectionFactory.builder()
            .setVideoEncoderFactory(DefaultVideoEncoderFactory(egl.eglBaseContext, true, true))
            .setVideoDecoderFactory(DefaultVideoDecoderFactory(egl.eglBaseContext))
            .createPeerConnectionFactory()
        factory = created
        return created
    }

    /** Screen size scaled so the long side is at most 1280 (even numbers). */
    @Suppress("DEPRECATION")
    private fun captureSize(): Pair<Int, Int> {
        // The real size right now (also right after the phone turned).
        val metrics = DisplayMetrics()
        try {
            activity.windowManager.defaultDisplay.getRealMetrics(metrics)
        } catch (_: Exception) {
            metrics.setTo(activity.resources.displayMetrics)
        }
        val w = metrics.widthPixels.coerceAtLeast(2)
        val h = metrics.heightPixels.coerceAtLeast(2)
        val scale = minOf(1.0, MAX_LONG_SIDE.toDouble() / max(w, h))
        fun even(v: Double) = ((v / 2.0).roundToInt() * 2).coerceAtLeast(2)
        return Pair(even(w * scale), even(h * scale))
    }

    // ------------------------------------------------------------ signalling

    private fun send(message: Map<String, Any?>) {
        channel?.invokeMethod("screenShareSignal", message)
    }

    private fun signal(message: Map<*, *>?) {
        val pc = peer ?: return
        when (message?.get("type")?.toString()) {
            "answer" -> {
                val sdp = message["sdp"]?.toString() ?: return
                pc.setRemoteDescription(object : SimpleSdp() {
                    override fun onSetFailure(error: String?) {
                        main.post { stop("failed") }
                    }
                }, SessionDescription(SessionDescription.Type.ANSWER, sdp))
            }
            "candidate" -> {
                val candidate = message["candidate"]?.toString() ?: return
                val mid = message["sdpMid"]?.toString()
                val index = (message["sdpMLineIndex"] as? Number)?.toInt() ?: 0
                pc.addIceCandidate(IceCandidate(mid, index, candidate))
            }
        }
    }

    private val peerObserver = object : PeerConnection.Observer {
        override fun onIceCandidate(candidate: IceCandidate) {
            main.post {
                send(
                    mapOf(
                        "type" to "candidate",
                        "candidate" to candidate.sdp,
                        "sdpMid" to candidate.sdpMid,
                        "sdpMLineIndex" to candidate.sdpMLineIndex,
                    ),
                )
            }
        }

        override fun onConnectionChange(newState: PeerConnection.PeerConnectionState) {
            Log.i(TAG, "connection $newState")
            if (newState == PeerConnection.PeerConnectionState.FAILED) {
                main.post { stop("failed") }
            }
        }

        override fun onSignalingChange(state: PeerConnection.SignalingState) {}
        override fun onIceConnectionChange(state: PeerConnection.IceConnectionState) {}
        override fun onIceConnectionReceivingChange(receiving: Boolean) {}
        override fun onIceGatheringChange(state: PeerConnection.IceGatheringState) {}
        override fun onIceCandidatesRemoved(candidates: Array<out IceCandidate>) {}
        override fun onAddStream(stream: MediaStream) {}
        override fun onRemoveStream(stream: MediaStream) {}
        override fun onDataChannel(dataChannel: DataChannel) {}
        override fun onRenegotiationNeeded() {}
        override fun onAddTrack(receiver: RtpReceiver, streams: Array<out MediaStream>) {}
    }

    // ------------------------------------------------------------ stop

    /** Ends the share: capture, connection and the foreground service. */
    fun stop(reason: String, notifyPage: Boolean = true) {
        val wasActive = active
        try {
            (activity.getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager)
                ?.unregisterDisplayListener(displayListener)
        } catch (_: Exception) {}
        try { capturer?.stopCapture() } catch (_: Exception) {}
        try { capturer?.dispose() } catch (_: Exception) {}
        capturer = null
        try { peer?.close() } catch (_: Exception) {}
        try { peer?.dispose() } catch (_: Exception) {}
        peer = null
        try { track?.dispose() } catch (_: Exception) {}
        track = null
        try { source?.dispose() } catch (_: Exception) {}
        source = null
        try { surfaceHelper?.dispose() } catch (_: Exception) {}
        surfaceHelper = null
        ScreenShareService.onStarted = null
        ScreenShareService.onStopRequested = null
        try {
            activity.stopService(Intent(activity, ScreenShareService::class.java))
        } catch (_: Exception) {}
        if (wasActive) Log.i(TAG, "stopped ($reason)")
        if (wasActive && notifyPage) {
            channel?.invokeMethod("screenShareEnded", mapOf("reason" to reason))
        }
    }

    private open class SimpleSdp : SdpObserver {
        override fun onCreateSuccess(description: SessionDescription) {}
        override fun onSetSuccess() {}
        override fun onCreateFailure(error: String?) {}
        override fun onSetFailure(error: String?) {}
    }
}
