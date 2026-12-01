package com.example.helmet_monitor

import android.media.MediaMetadataRetriever
import android.graphics.Bitmap
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val frameExecutor = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "helmet_monitor/video_frames",
        ).setMethodCallHandler { call, result ->
            if (call.method != "extractFrame") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val path = call.argument<String>("path")
            val timeMs = call.argument<Number>("timeMs")?.toLong()
            if (path.isNullOrBlank() || timeMs == null || timeMs < 0) {
                result.error("invalid_arguments", "Path atau waktu video tidak valid.", null)
                return@setMethodCallHandler
            }

            frameExecutor.execute {
                val frameBytes = try {
                    extractFrame(path, timeMs)
                } catch (error: Exception) {
                    runOnUiThread {
                        result.error("frame_extraction_failed", error.message, null)
                    }
                    return@execute
                }
                runOnUiThread { result.success(frameBytes) }
            }
        }
    }

    override fun onDestroy() {
        frameExecutor.shutdown()
        super.onDestroy()
    }

    private fun extractFrame(path: String, timeMs: Long): ByteArray {
        val retriever = MediaMetadataRetriever()
        var bitmap: Bitmap? = null
        try {
            retriever.setDataSource(path)
            bitmap = retriever.getFrameAtTime(
                timeMs * 1000,
                MediaMetadataRetriever.OPTION_CLOSEST,
            ) ?: throw IllegalStateException("Frame video tidak ditemukan.")
            return ByteArrayOutputStream().use { output ->
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 80, output)) {
                    throw IllegalStateException("Frame video gagal dikompres.")
                }
                output.toByteArray()
            }
        } finally {
            bitmap?.recycle()
            retriever.release()
        }
    }
}
