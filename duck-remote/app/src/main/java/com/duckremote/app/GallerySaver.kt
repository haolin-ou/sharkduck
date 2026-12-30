package com.duckremote.app

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Base64
import android.util.Log
import android.webkit.JavascriptInterface
import java.io.IOException
import java.io.OutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID

/**
 * Writes the controller's photos and clips to the phone's gallery.
 *
 * The page can only add new files of a few kinds in this app's own album; it cannot read, name or
 * change anything. Android 10 and later need no permission for that. Called on a WebView thread.
 */
class GallerySaver(context: Context) {
    private class OpenFile(val uri: Uri, val stream: OutputStream, val isPhoto: Boolean) { var hasData = false }

    private val resolver = context.applicationContext.contentResolver
    private val files = mutableMapOf<String, OpenFile>()

    /** The files being written right now. */
    @Synchronized
    fun openFiles(): Set<String> = files.keys.toSet()

    @JavascriptInterface
    fun isSupported() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

    /** Returns the new file's id, or '' when it could not be made. */
    @JavascriptInterface
    @Synchronized
    fun open(type: String): String {
        val extension = EXTENSIONS[type]
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || extension == null || files.size >= MAX_OPEN) return ""
        val isPhoto = type.startsWith("image/")
        val volume = MediaStore.VOLUME_EXTERNAL_PRIMARY
        val time = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, "duck_$time.$extension")
            put(MediaStore.MediaColumns.MIME_TYPE, type)
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DCIM + "/" + ALBUM)
            put(MediaStore.MediaColumns.IS_PENDING, 1) // Hidden until it is complete.
        }
        var uri: Uri? = null
        return try {
            uri = resolver.insert(
                if (isPhoto) MediaStore.Images.Media.getContentUri(volume) else MediaStore.Video.Media.getContentUri(volume), values)
                ?: throw IOException("No gallery entry")
            val stream = resolver.openOutputStream(uri) ?: throw IOException("No output stream")
            UUID.randomUUID().toString().also { files[it] = OpenFile(uri, stream, isPhoto) }
        } catch (error: Exception) { // Providers throw many kinds; a failed photo must never end the controller.
            Log.w(TAG, "Could not create a gallery file", error)
            uri?.let(::remove)
            ""
        }
    }

    @JavascriptInterface
    @Synchronized
    fun append(id: String, base64: String): Boolean {
        val file = files[id] ?: return false
        return try {
            file.stream.write(Base64.decode(base64, Base64.DEFAULT))
            file.hasData = true
            true
        } catch (error: Exception) {
            Log.w(TAG, "Could not write a gallery file", error)
            false
        }
    }

    /** Completes the file and shows it in the gallery. */
    @JavascriptInterface
    @Synchronized
    fun finish(id: String): Boolean {
        val file = files.remove(id) ?: return false
        return try {
            file.stream.close()
            resolver.update(file.uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null) == 1
        } catch (error: Exception) {
            Log.w(TAG, "Could not finish a gallery file", error)
            remove(file.uri)
            false
        }
    }

    @JavascriptInterface
    @Synchronized
    fun discard(id: String) {
        val file = files.remove(id) ?: return
        try { file.stream.close() } catch (error: IOException) { Log.w(TAG, "Could not close a gallery file", error) }
        remove(file.uri)
    }

    /** The page is gone: keeps what was recorded of a clip, and drops half photos and empty files. */
    @Synchronized
    fun settle(ids: Set<String>) = ids.forEach { id ->
        val file = files[id] ?: return@forEach
        if (file.hasData && !file.isPhoto) finish(id) else discard(id)
    }

    private fun remove(uri: Uri) {
        try { resolver.delete(uri, null, null) } catch (error: Exception) { Log.w(TAG, "Could not remove a gallery file", error) }
    }

    private companion object {
        const val TAG = "GallerySaver"
        const val ALBUM = "鸭鸭遥控"
        const val MAX_OPEN = 4
        val EXTENSIONS = mapOf("image/jpeg" to "jpg", "video/mp4" to "mp4", "video/webm" to "webm")
    }
}
