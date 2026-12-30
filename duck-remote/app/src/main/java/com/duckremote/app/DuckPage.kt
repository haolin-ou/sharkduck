package com.duckremote.app

import android.annotation.SuppressLint
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import org.json.JSONObject
import java.io.ByteArrayInputStream

/**
 * Shows this app's landscape controller.
 *
 * The controller files live in this app but are answered under the duck's own address, so
 * the duck sees an ordinary same-origin console page: its session, control and video
 * interfaces work unchanged. Only the live 3D duck needs a small reporter on the duck
 * (duck-side/duck_pose.py); without it everything else still works. The document itself
 * is a real (tiny) reply from the duck that the controller is written into; a document made
 * up by the app would count as a public web page, which browsers bar from local devices.
 */
class DuckPage(
    private val activity: Activity,
    private val holder: ViewGroup,
    private val onReady: (isController: Boolean) -> Unit,
    private val onFailed: () -> Unit,
    /** The controller's menu asks for 'switch' or 'exit', or reports that the driver is 'driving' or the duck is going 'off'. */
    private val onCommand: (String) -> Unit,
) {
    private val looks by lazy { ChosenLanguage.store(activity) }
    private val gallery = GallerySaver(activity)
    private var view: WebView? = null
    private var hasFailed = false

    /** [isDriving] goes straight to the sticks, past the start page. */
    @SuppressLint("SetJavaScriptEnabled") // The duck's console is a JavaScript page.
    fun open(ip: String, isDriving: Boolean) {
        close()
        hasFailed = false
        view = WebView(activity).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.mediaPlaybackRequiresUserGesture = false
            settings.allowFileAccess = false
            settings.allowContentAccess = false
            settings.textZoom = 100
            addJavascriptInterface(gallery, "DuckGallery")
            webChromeClient = WebChromeClient() // Enables the page's own "really shut down?" dialog.
            webViewClient = Client(Uri.parse("http://$ip:$DUCK_PORT/"))
            holder.addView(this, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
            loadUrl("http://$ip:$DUCK_PORT$CONTROLLER_DOCUMENT" + if (isDriving) "#drive" else "")
        }
    }

    /** Opens or closes the controller's own menu. [onMissing] runs when the controller is not up. */
    fun toggleMenu(onMissing: () -> Unit) {
        val web = view ?: return onMissing()
        web.evaluateJavascript(
            "!!document.getElementById('menu-sheet') && (window.dispatchEvent(new Event('duck-menu')), true)") {
            if (it != "true") onMissing()
        }
    }

    /** Keeps the controller's corner buttons [dp] away from the left and right edges, clear of a camera. */
    fun keepSidesClear(dp: Int) {
        view?.evaluateJavascript("document.documentElement.style.setProperty('--cutout', '${dp}px')", null)
    }

    /** Releases the joysticks at once instead of waiting for the duck's own timeout. */
    fun pause() {
        view?.evaluateJavascript("window.dispatchEvent(new Event('pagehide'))", null)
        view?.onPause()
    }

    fun resume() {
        view?.onResume()
        view?.evaluateJavascript("window.dispatchEvent(new Event('online'))", null)
    }

    /** Leaves a picture opened from the console. False when already on the console itself. */
    fun goBack(): Boolean {
        val web = view?.takeIf { it.canGoBack() } ?: return false
        web.goBack()
        return true
    }

    fun close() {
        val old = view ?: return
        view = null
        old.evaluateJavascript("window.dispatchEvent(new Event('pagehide'))") {
            val unfinished = gallery.openFiles()
            if (unfinished.isEmpty()) return@evaluateJavascript old.destroy()
            // The page needs a moment to hand over the end of a clip.
            // Not posted on a view: those drop it once the screen is gone.
            Handler(Looper.getMainLooper()).postDelayed({ old.destroy(); gallery.settle(unfinished) }, CLIP_END_MS)
        }
        holder.removeView(old)
    }

    private inner class Client(private val home: Uri) : WebViewClient() {
        override fun shouldOverrideUrlLoading(web: WebView, request: WebResourceRequest): Boolean {
            val url = request.url
            if (url.scheme == APP_SCHEME) {
                if (web === view && isController(web.url)) url.host?.let(onCommand)
                return true
            }
            if (url.scheme == home.scheme && url.authority == home.authority) return false
            if (request.isForMainFrame && request.hasGesture() && url.scheme in setOf("http", "https")) {
                try {
                    activity.startActivity(Intent(Intent.ACTION_VIEW, url))
                } catch (_: ActivityNotFoundException) {
                    // No browser installed: stay on the console.
                }
            }
            return true
        }

        override fun onReceivedError(web: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (request.isForMainFrame && web === view) fail()
        }

        override fun onReceivedHttpError(web: WebView, request: WebResourceRequest, response: WebResourceResponse) {
            if (request.isForMainFrame && web === view) fail()
        }

        override fun onPageFinished(web: WebView, url: String) {
            if (web !== view || hasFailed) return
            if (!isController(url)) return onReady(false)
            val html = activity.assets.open("pad/index.html").bufferedReader().use { it.readText() }
                .replaceFirst("<body ", "<body data-kept=\"${looks.getString(KEY_LOOKS, "")}\" data-spot=\"${looks.getString(KEY_SPOT, "")}\" data-drain=\"${looks.getString(KEY_DRAIN, "")}\" ")
            web.evaluateJavascript(
                "if(!document.getElementById('left-stick')){document.open();document.write(${JSONObject.quote(html)});document.close()}") {
                if (web === view && !hasFailed) onReady(true)
            }
        }

        // Called on a background thread.
        override fun shouldInterceptRequest(web: WebView, request: WebResourceRequest): WebResourceResponse? {
            val url = request.url
            if (url.scheme != home.scheme || url.authority != home.authority) return null
            val name = url.path?.takeIf { it.startsWith(CONTROLLER_PATH) }?.removePrefix(CONTROLLER_PATH) ?: return null
            if (name.startsWith(KEEP_PATH)) return if (keep(name.removePrefix(KEEP_PATH))) empty(200, "OK") else empty(500, "Not kept")
            val mime = CONTROLLER_FILES[name] ?: return empty(404, "Not Found")
            return WebResourceResponse(mime, "utf-8", 200, "OK", CONTROLLER_HEADERS, activity.assets.open("pad/$name"))
        }

        /** Written out before the page hears back, so the choice survives the app being closed right after. */
        private fun keep(choice: String): Boolean {
            val (key, value) = choice.split('/').takeIf { it.size == 2 } ?: return false
            return KEPT[key]?.matches(value) == true && looks.edit().putString(key, value).commit()
        }

        private fun empty(status: Int, reason: String) =
            WebResourceResponse("text/plain", "utf-8", status, reason, CONTROLLER_HEADERS, ByteArrayInputStream(ByteArray(0)))

        private fun isController(url: String?) = url != null && Uri.parse(url).path == CONTROLLER_DOCUMENT

        override fun onRenderProcessGone(web: WebView, detail: RenderProcessGoneDetail): Boolean {
            holder.removeView(web)
            web.destroy()
            gallery.settle(gallery.openFiles())
            if (web === view) {
                view = null
                fail()
            }
            return true
        }

        private fun fail() {
            if (hasFailed) return
            hasFailed = true
            onFailed()
        }
    }

    private companion object {
        const val APP_SCHEME = "duckremote"
        const val CONTROLLER_DOCUMENT = "/api/mobile/health"
        const val CONTROLLER_PATH = "/duck-remote/"
        const val CLIP_END_MS = 1000L
        const val KEEP_PATH = "keep/"
        const val KEY_LOOKS = ChosenLanguage.KEY
        const val KEY_SPOT = "spot"
        const val KEY_DRAIN = "drain" // Minutes a full battery lasts, learned while driving.
        val KEPT = mapOf(KEY_LOOKS to Regex("[a-z]+(-[a-z]+){4}"), KEY_SPOT to Regex("\\d{1,4}-\\d{1,4}"),
            KEY_DRAIN to Regex("\\d{2,3}"))
        val CONTROLLER_FILES = mapOf(
            "pad.css" to "text/css",
            "app.js" to "text/javascript",
            "remote.js" to "text/javascript",
            "stick.js" to "text/javascript",
            "alerts.js" to "text/javascript",
            "battery.js" to "text/javascript",
            "run-time.js" to "text/javascript",
            "facts.js" to "text/javascript",
            "settings.js" to "text/javascript",
            "autonomy.js" to "text/javascript",
            "capture.js" to "text/javascript",
            "duck.png" to "image/png",
            "pose-link.js" to "text/javascript",
            "mini-box.js" to "text/javascript",
            "words.js" to "text/javascript",
            "english.js" to "text/javascript",
            "pose.js" to "text/javascript",
            "duck3d.js" to "text/javascript",
            "three.module.min.js" to "text/javascript",
            "three.core.min.js" to "text/javascript",
            "duck.bin" to "application/octet-stream",
        )
        val CONTROLLER_HEADERS = mapOf("Cache-Control" to "no-store")
    }
}
