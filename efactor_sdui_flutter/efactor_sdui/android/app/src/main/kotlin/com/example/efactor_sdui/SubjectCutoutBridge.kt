package com.example.efactor_sdui

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.segmentation.subject.SubjectSegmentation
import com.google.mlkit.vision.segmentation.subject.SubjectSegmenterOptions
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * On-device subject cut-out for the Grid Chat "Create sticker" editor
 * (Flutter side: lib/services/subject_cutout_service.dart).
 *
 * Input: image bytes (JPEG/PNG). Output: transparent PNG bytes containing
 * only the foreground subject, or null when nothing usable is found (the web
 * editor then falls back to manual editing). Uses Google ML Kit Subject
 * Segmentation via Google Play services. Nothing leaves the phone.
 */
class SubjectCutoutBridge {
    companion object {
        private const val CHANNEL_NAME = "tech.efactor/subject_cutout"
        private const val TAG = "EfactorSubjectCutout"
    }

    // One photo at a time, off the main thread.
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "removeBackground" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val maxDimension = call.argument<Int>("maxDimension") ?: 0
                    val timeoutMs = call.argument<Number>("timeoutMs")?.toLong() ?: 0L
                    if (bytes == null || bytes.isEmpty()) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    executor.execute {
                        val png = try {
                            cutout(bytes, maxDimension, timeoutMs)
                        } catch (t: Throwable) {
                            Log.w(TAG, "cut-out failed: ${t.javaClass.simpleName}: ${t.message}")
                            null
                        }
                        mainHandler.post { result.success(png) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun cutout(bytes: ByteArray, maxDimension: Int, timeoutMs: Long): ByteArray? {
        val source = decodeScaled(bytes, maxDimension) ?: return null
        val segmenter = SubjectSegmentation.getClient(
            SubjectSegmenterOptions.Builder()
                .enableForegroundBitmap()
                .build(),
        )
        try {
            val task = segmenter.process(InputImage.fromBitmap(source, 0))
            val segmentation = if (timeoutMs > 0) {
                Tasks.await(task, timeoutMs, TimeUnit.MILLISECONDS)
            } else {
                Tasks.await(task)
            }
            val foreground = segmentation.foregroundBitmap ?: return null
            if (!hasVisiblePixel(foreground)) return null
            val out = ByteArrayOutputStream()
            if (!foreground.compress(Bitmap.CompressFormat.PNG, 100, out)) return null
            return out.toByteArray()
        } finally {
            segmenter.close()
            source.recycle()
        }
    }

    /** Decodes and shrinks so the longest side is at most [maxDimension]. */
    private fun decodeScaled(bytes: ByteArray, maxDimension: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

        var sample = 1
        if (maxDimension > 0) {
            val longestSide = max(bounds.outWidth, bounds.outHeight)
            while (longestSide / (sample * 2) >= maxDimension) sample *= 2
        }
        val options = BitmapFactory.Options().apply {
            inSampleSize = sample
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: return null
        val longest = max(decoded.width, decoded.height)
        if (maxDimension <= 0 || longest <= maxDimension) return decoded

        val scale = maxDimension.toFloat() / longest
        val scaled = Bitmap.createScaledBitmap(
            decoded,
            max(1, (decoded.width * scale).roundToInt()),
            max(1, (decoded.height * scale).roundToInt()),
            true,
        )
        if (scaled !== decoded) decoded.recycle()
        return scaled
    }

    /** False when segmentation found no subject (fully transparent output). */
    private fun hasVisiblePixel(bitmap: Bitmap): Boolean {
        val row = IntArray(bitmap.width)
        for (y in 0 until bitmap.height) {
            bitmap.getPixels(row, 0, bitmap.width, 0, y, bitmap.width, 1)
            for (pixel in row) {
                if ((pixel ushr 24) != 0) return true
            }
        }
        return false
    }
}
