package com.sharkduck.sharkduck

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.pm.PackageManager
import android.graphics.*
import android.media.*
import android.os.*
import android.provider.MediaStore
import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.webrtc.VideoFrame
import org.webrtc.VideoSink
import org.webrtc.VideoTrack
import org.webrtc.YuvHelper
import java.io.File
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Platform thread attaches and detaches. A single worker consumes at most one frame at a time. */
internal class DuckCapture(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "sharkduck/capture")
    private val main = Handler(Looper.getMainLooper())
    private val context = activity.applicationContext
    private var active: Job? = null
    // Activity.onStop and Flutter lifecycle notifications can arrive in either order.
    private var completedToken: String? = null
    private var completedError: String? = null

    private fun respond(reply: MethodChannel.Result, error: String?) {
        if (error == null) reply.success(null) else reply.error(error, null, null)
    }

    init { channel.setMethodCallHandler(::handle) }

    private fun handle(call: MethodCall, reply: MethodChannel.Result) {
        try {
            val token = requireNotNull(call.argument<String>("token"))
            if (call.method == "stop") {
                val job = active
                when {
                    job != null && job.token == token -> job.finish(reply)
                    completedToken == token -> respond(reply, completedError)
                    else -> reply.error("failed", null, null)
                }
                return
            }
            require(call.method == "start" || call.method == "photo")
            check(active == null)
            if (Build.VERSION.SDK_INT < 29 &&
                activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
                activity.requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), 71)
                reply.error("permission", null, null)
                return
            }
            val plugin = FlutterWebRTCPlugin.sharedSingleton
            val id = requireNotNull(call.argument<String>("trackId"))
            val peer = requireNotNull(call.argument<String>("peerId"))
            check(id.isNotBlank() && peer.isNotBlank() && plugin.getLocalTrack(id) == null)
            val track = plugin.getTrackForId(id, peer) as VideoTrack
            val job = Job(token, track, call.method == "photo", call.argument<Int>("turns") ?: 0, reply)
            active = job
            try {
                track.addSink(job)
                main.postDelayed({ if (active === job && job.pending != null) job.finish(error = "failed") }, 5000)
            } catch (_: Throwable) {
                job.finish(error = "failed")
            }
        } catch (_: Throwable) {
            reply.error("failed", null, null)
        }
    }

    fun interrupt() { active?.finish() }

    private inner class Job(
        val token: String, private val track: VideoTrack, private val photo: Boolean,
        private val turns: Int, var pending: MethodChannel.Result?
    ) : VideoSink {
        private val worker = Executors.newSingleThreadExecutor()
        private val busy = AtomicBoolean()
        @Volatile var ending = false
        private var last = 0L
        private val file = File(context.cacheDir, "duck-" + UUID.randomUUID() + if (photo) ".jpg" else ".mp4")
        private val movie = if (photo) null else SilentMovie(file)
        private var errorCode: String? = null
        private var captured = false
        private val stopReplies = mutableListOf<MethodChannel.Result>()

        override fun onFrame(frame: VideoFrame) {
            val now = SystemClock.elapsedRealtimeNanos()
            if (ending || now - last < 40_000_000L || !busy.compareAndSet(false, true)) return
            last = now
            frame.retain()
            try {
                worker.execute {
                    try {
                        if (!ending) {
                            if (context.cacheDir.usableSpace < reserve(file.length())) throw NoSpace()
                            val angle = (frame.rotation + turns * 90) % 360
                            val planes = requireNotNull(frame.buffer.toI420())
                            try {
                                require(planes.width in 2..4096 && planes.height in 2..4096 &&
                                    planes.width % 2 == 0 && planes.height % 2 == 0)
                                if (movie != null) movie.write(planes, angle, now)
                                else writePhoto(file, planes, angle)
                                captured = true
                            } finally {
                                planes.release()
                            }
                            main.post {
                                if (!ending) {
                                    if (photo) finish()
                                    else {
                                        pending?.success(null)
                                        pending = null
                                    }
                                }
                            }
                        }
                    } catch (e: Throwable) {
                        errorCode = code(e)
                        main.post { finish(error = errorCode) }
                    } finally {
                        frame.release()
                        if (!photo) busy.set(false)
                    }
                }
            } catch (_: Throwable) {
                frame.release()
                main.post { finish(error = "failed") }
            }
        }

        private fun code(e: Throwable) = when {
            e is NoSpace || context.cacheDir.usableSpace < reserve(file.length()) -> "space"
            e is SecurityException -> "permission"
            else -> "failed"
        }

        fun finish(stopReply: MethodChannel.Result? = null, error: String? = null) {
            if (stopReply != null) stopReplies.add(stopReply)
            if (ending) return
            ending = true
            runCatching { track.removeSink(this) }
            worker.execute {
                var failure = error ?: errorCode
                try {
                    if (failure == null) {
                        check(captured)
                        movie?.finish()
                        validate(file, photo)
                        publish(file, photo)
                    }
                } catch (e: Throwable) {
                    failure = code(e)
                } finally {
                    movie?.close()
                    file.delete()
                }
                main.post {
                    if (active === this) active = null
                    val outcome = failure
                    val startReply = pending
                    pending = null
                    completedToken = token
                    completedError = outcome
                    if (stopReplies.isEmpty() && (startReply == null || !photo && outcome == null)) {
                        channel.invokeMethod(if (outcome == null) "saved" else "failed",
                            mapOf("token" to token, "code" to outcome))
                    }
                    if (startReply != null) respond(startReply, outcome)
                    stopReplies.forEach { respond(it, outcome) }
                    stopReplies.clear()
                }
            }
            worker.shutdown()
        }
    }

    private fun publish(file: File, photo: Boolean) {
        if (context.cacheDir.usableSpace < reserve(file.length())) throw NoSpace()
        val folder = if (photo) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_MOVIES
        val name = "SharkDuck-" + UUID.randomUUID() + if (photo) ".jpg" else ".mp4"
        val mime = if (photo) "image/jpeg" else "video/mp4"
        val resolver = context.contentResolver
        val collection = if (photo) MediaStore.Images.Media.EXTERNAL_CONTENT_URI else MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            if (Build.VERSION.SDK_INT >= 29) {
                put(MediaStore.MediaColumns.RELATIVE_PATH, "$folder/SharkDuck")
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            } else {
                @Suppress("DEPRECATION")
                val dir = File(Environment.getExternalStoragePublicDirectory(folder), "SharkDuck")
                check(dir.isDirectory || dir.mkdirs())
                if (dir.usableSpace < reserve(file.length())) throw NoSpace()
                put(MediaStore.MediaColumns.DATA, File(dir, name).absolutePath)
            }
        }
        val uri = requireNotNull(resolver.insert(collection, values))
        try {
            requireNotNull(resolver.openOutputStream(uri)).use { out ->
                file.inputStream().use { check(it.copyTo(out) == file.length()) }
            }
            if (Build.VERSION.SDK_INT >= 29) {
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                check(resolver.update(uri, values, null, null) == 1)
            }
        } catch (e: Throwable) {
            runCatching { resolver.delete(uri, null, null) }
            throw e
        }
    }
}

private class NoSpace : Exception()
private fun reserve(bytes: Long) = bytes + 24L * 1024 * 1024

private fun validate(file: File, photo: Boolean) {
    require(file.length() > 0)
    if (photo) {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        check(bounds.outMimeType == "image/jpeg" && bounds.outWidth > 0 && bounds.outHeight > 0)
    } else {
        val probe = MediaExtractor()
        try {
            probe.setDataSource(file.path)
            check(probe.trackCount == 1)
            val format = probe.getTrackFormat(0)
            check(format.getString(MediaFormat.KEY_MIME) == "video/avc" && format.getLong(MediaFormat.KEY_DURATION) > 0)
            probe.selectTrack(0)
            check(probe.sampleTime >= 0 && probe.advance())
        } finally {
            probe.release()
        }
    }
}

private fun writePhoto(file: File, frame: VideoFrame.I420Buffer, angle: Int) {
    val width = frame.width
    val height = frame.height
    val nv21 = ByteBuffer.allocateDirect(width * height * 3 / 2)
    YuvHelper.I420ToNV12(frame.dataY, frame.strideY, frame.dataV, frame.strideV,
        frame.dataU, frame.strideU, nv21, width, height)
    val bytes = ByteArray(nv21.capacity())
    nv21.rewind()
    nv21.get(bytes)
    val image = YuvImage(bytes, ImageFormat.NV21, width, height, null)
    file.outputStream().use { check(image.compressToJpeg(Rect(0, 0, width, height), 94, it)) }
    if (angle != 0) {
        val bitmap = requireNotNull(BitmapFactory.decodeFile(file.path))
        val rotated = Bitmap.createBitmap(bitmap, 0, 0, width, height, Matrix().apply { postRotate(angle.toFloat()) }, true)
        file.outputStream().use { check(rotated.compress(Bitmap.CompressFormat.JPEG, 94, it)) }
        rotated.recycle()
        bitmap.recycle()
    }
}
