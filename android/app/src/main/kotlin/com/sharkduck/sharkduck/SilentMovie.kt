package com.sharkduck.sharkduck

import android.media.MediaCodec
import android.media.MediaCodecInfo.CodecCapabilities
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.SystemClock
import org.webrtc.VideoFrame
import org.webrtc.YuvHelper
import java.io.File

/** Confined to the capture worker. No audio, UI calls or unbounded dequeue loops. */
internal class SilentMovie(private val file: File) {
    private var encoder: MediaCodec? = null
    private var muxer: MediaMuxer? = null
    private val info = MediaCodec.BufferInfo()
    private var track = -1
    private var width = 0
    private var height = 0
    private var stride = 0
    private var slice = 0
    private var planar = false
    private var first = 0L
    private var last = 0L

    private fun open(w: Int, h: Int, angle: Int, now: Long) {
        width = w
        height = h
        first = now
        val mime = MediaFormat.MIMETYPE_VIDEO_AVC
        val codec = MediaCodec.createEncoderByType(mime)
        encoder = codec
        val formats = codec.codecInfo.getCapabilitiesForType(mime).colorFormats
        planar = CodecCapabilities.COLOR_FormatYUV420Planar in formats
        val color = if (planar) CodecCapabilities.COLOR_FormatYUV420Planar else CodecCapabilities.COLOR_FormatYUV420SemiPlanar
        check(color in formats)
        val format = MediaFormat.createVideoFormat(mime, w, h).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, color)
            setInteger(MediaFormat.KEY_BIT_RATE, (w * h * 4).coerceIn(600000, 12000000))
            setInteger(MediaFormat.KEY_FRAME_RATE, 25)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        codec.start()
        val input = codec.inputFormat
        stride = if (input.containsKey(MediaFormat.KEY_STRIDE)) maxOf(w, input.getInteger(MediaFormat.KEY_STRIDE)) else w
        slice = if (input.containsKey(MediaFormat.KEY_SLICE_HEIGHT)) maxOf(h, input.getInteger(MediaFormat.KEY_SLICE_HEIGHT)) else h
        check(stride in w..8192 && slice in h..8192 && stride % 2 == 0 && slice % 2 == 0)
        muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        muxer!!.setOrientationHint(angle)
    }

    fun write(src: VideoFrame.I420Buffer, angle: Int, now: Long) {
        if (encoder == null) open(src.width, src.height, angle, now)
        require(width == src.width && height == src.height)
        val codec = requireNotNull(encoder)
        drain(false)
        val index = codec.dequeueInputBuffer(30000)
        check(index >= 0)
        val buffer = requireNotNull(codec.getInputBuffer(index))
        buffer.clear()
        val bytes = stride * slice * 3 / 2
        check(buffer.isDirect && bytes <= buffer.capacity())
        if (planar) {
            YuvHelper.I420Copy(src.dataY, src.strideY, src.dataU, src.strideU, src.dataV, src.strideV,
                buffer, width, height, stride, slice)
        } else {
            YuvHelper.I420ToNV12(src.dataY, src.strideY, src.dataU, src.strideU, src.dataV, src.strideV,
                buffer, width, height, stride, slice)
        }
        last = (now - first) / 1000
        codec.queueInputBuffer(index, 0, bytes, last, 0)
        drain(false)
    }

    private fun drain(end: Boolean) {
        val codec = requireNotNull(encoder)
        val writer = requireNotNull(muxer)
        val deadline = SystemClock.elapsedRealtime() + 2000
        while (SystemClock.elapsedRealtime() < deadline) {
            val index = codec.dequeueOutputBuffer(info, if (end) 15000L else 0L)
            when {
                index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    check(track < 0)
                    track = writer.addTrack(codec.outputFormat)
                    writer.start()
                }
                index == MediaCodec.INFO_TRY_AGAIN_LATER -> if (!end) return
                index >= 0 -> {
                    try {
                        if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            check(track >= 0)
                            writer.writeSampleData(track, requireNotNull(codec.getOutputBuffer(index)), info)
                        }
                    } finally {
                        codec.releaseOutputBuffer(index, false)
                    }
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                }
            }
        }
        error("Encoder timeout")
    }

    fun finish() {
        val codec = requireNotNull(encoder)
        drain(false)
        val index = codec.dequeueInputBuffer(250000)
        check(index >= 0)
        codec.queueInputBuffer(index, 0, 0, last + 40000, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
        drain(true)
        check(track >= 0)
        muxer!!.stop()
        muxer!!.release()
        muxer = null
    }

    fun close() {
        runCatching { encoder?.stop() }
        runCatching { encoder?.release() }
        runCatching { muxer?.release() }
    }
}
