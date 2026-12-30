package com.duckremote.app

import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.ConnectivityManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.InputType
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.TextView
import kotlin.math.roundToInt

/** Finds the duck, then hands the screen to the console page it serves. */
class MainActivity : Activity() {
    private val main = Handler(Looper.getMainLooper())
    private val store by lazy { getSharedPreferences("duck", MODE_PRIVATE) }
    private lateinit var network: LocalNetwork
    private lateinit var link: DuckLink
    private lateinit var page: DuckPage
    private var connectedIp: String? = null
    private var isForeground = false
    private var isSwitching = false
    private var isFullScreen = false
    private var isDuckOff = false
    private var drivenIp: String? = null // Past the start page with this duck: a dropped connection returns to the sticks.
    private var dialog: AlertDialog? = null
    private val searchAgain = Runnable { search() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        setContentView(R.layout.activity_main)
        keepClearOfSystemBars()
        network = LocalNetwork(getSystemService(ConnectivityManager::class.java), ::onWifiChanged)
        link = DuckLink(network::hosts)
        page = DuckPage(this, findViewById(R.id.web_holder), ::onPageReady, ::onConnectionLost, ::onCommand)
        findViewById<Button>(R.id.manual_button).setOnClickListener { askForAddress() }
        showSearching()
    }

    override fun onStart() {
        super.onStart()
        network.start()
    }

    override fun onResume() {
        super.onResume()
        isForeground = true
        val ip = connectedIp
        if (ip == null) search() else {
            page.resume()
            link.watch(ip, onLost = ::onConnectionLost)
        }
    }

    override fun onPause() {
        isForeground = false
        page.pause()
        link.cancel()
        main.removeCallbacks(searchAgain)
        super.onPause()
    }

    override fun onStop() {
        network.stop()
        super.onStop()
    }

    override fun onDestroy() {
        dialog?.dismiss()
        page.close()
        link.shutdown()
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (connectedIp == null) return finish()
        if (!page.goBack()) page.toggleMenu(onMissing = ::finish)
    }

    private fun onCommand(command: String) {
        when (command) {
            "driving" -> drivenIp = connectedIp
            "off" -> onShutDown()
            "switch" -> { drivenIp = null; disconnect(); showSearching(); isSwitching = true; search() }
            "exit" -> finish()
        }
    }

    private fun onShutDown() {
        isDuckOff = true // It still answers for a few seconds: do not connect to it again by ourselves.
        drivenIp = null
        disconnect()
        showPanel(R.string.off, R.string.off_hint, isBusy = false, R.string.search_again) {
            isDuckOff = false
            showSearching()
            search()
        }
    }

    // --- Connecting ---

    private fun search() {
        main.removeCallbacks(searchAgain)
        if (!isForeground || isDuckOff || connectedIp != null || dialog?.isShowing == true) return
        val remembered = if (isSwitching) null else store.getString(KEY_IP, null)
        link.search(remembered) { ducks ->
            when {
                ducks.isEmpty() -> onNothingFound()
                ducks.size == 1 && !isSwitching -> open(ducks.single().ip)
                else -> choose(ducks)
            }
        }
    }

    private fun open(ip: String) {
        main.removeCallbacks(searchAgain)
        dialog?.dismiss()
        connectedIp = ip
        isSwitching = false
        showPanel(R.string.opening, R.string.searching_hint, isBusy = true)
        page.open(ip, isDriving = ip == drivenIp)
        link.watch(ip, onLost = ::onConnectionLost)
    }

    private fun onPageReady(isController: Boolean) {
        setFullScreen(isController)
        store.edit().putString(KEY_IP, connectedIp ?: return).apply()
        findViewById<View>(R.id.connect_panel).visibility = View.GONE
    }

    private fun onNothingFound() {
        if (network.hosts().isEmpty()) showNoWifi()
        else showPanel(R.string.not_found, R.string.not_found_hint, isBusy = true, R.string.retry) { showSearching(); search() }
        network.tryOtherRoute()
        main.postDelayed(searchAgain, RETRY_MS)
    }

    private fun onConnectionLost() {
        dialog?.dismiss()
        disconnect()
        showPanel(R.string.lost, R.string.lost_hint, isBusy = true)
        main.postDelayed(searchAgain, LOST_RETRY_MS)
    }

    private fun onWifiChanged(isAvailable: Boolean) {
        if (isAvailable) {
            search()
        } else {
            if (connectedIp != null) dialog?.dismiss()
            isDuckOff = false
            disconnect()
            showNoWifi()
            main.postDelayed(searchAgain, RETRY_MS)
        }
    }

    private fun disconnect() {
        link.cancel()
        page.close()
        connectedIp = null
        setFullScreen(false)
    }

    // --- Screens ---

    private fun words(id: Int) = ChosenLanguage.text(this, id)

    private fun showSearching() = showPanel(R.string.searching, R.string.searching_hint, isBusy = true)

    private fun showNoWifi() = showPanel(R.string.no_wifi, R.string.no_wifi_hint, isBusy = false, R.string.open_wifi) {
        try {
            startActivity(Intent(Settings.ACTION_WIFI_SETTINGS))
        } catch (_: ActivityNotFoundException) {
            startActivity(Intent(Settings.ACTION_SETTINGS))
        }
    }

    private fun showPanel(title: Int, hint: Int, isBusy: Boolean, button: Int? = null, onClick: () -> Unit = {}) {
        findViewById<View>(R.id.connect_panel).visibility = View.VISIBLE
        findViewById<TextView>(R.id.title).text = words(title)
        findViewById<TextView>(R.id.hint).text = words(hint)
        findViewById<Button>(R.id.manual_button).text = words(R.string.manual)
        findViewById<View>(R.id.progress).visibility = if (isBusy) View.VISIBLE else View.GONE
        findViewById<Button>(R.id.main_button).apply {
            visibility = if (button == null) View.GONE else View.VISIBLE
            button?.let { text = words(it) }
            setOnClickListener { onClick() }
        }
    }

    private fun choose(ducks: List<Duck>) = show(
        AlertDialog.Builder(this).setTitle(words(R.string.choose))
            .setItems(ducks.map { it.ip }.toTypedArray()) { _, index -> open(ducks[index].ip) }
            .setOnCancelListener { isSwitching = false; search() })

    private fun askForAddress() {
        isDuckOff = false
        disconnect()
        showSearching()
        main.removeCallbacks(searchAgain)
        val input = EditText(this).apply {
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            hint = words(R.string.manual_example)
            setSingleLine()
        }
        val margin = (24 * resources.displayMetrics.density).toInt()
        val box = FrameLayout(this).apply { setPadding(margin, margin / 2, margin, 0); addView(input) }
        show(AlertDialog.Builder(this).setTitle(words(R.string.manual)).setView(box)
            .setPositiveButton(words(R.string.connect), null)
            .setNegativeButton(words(R.string.cancel)) { shown, _ -> shown.cancel() }
            .setOnCancelListener { search() })
        // Set here so that a wrong address keeps the dialog open.
        dialog?.getButton(AlertDialog.BUTTON_POSITIVE)?.setOnClickListener {
            val ip = DuckAddress.parse(input.text.toString())
            val reject = { message: Int ->
                input.requestFocus() // The message is only visible while the field has focus.
                input.error = words(message)
            }
            if (ip == null) reject(R.string.manual_invalid)
            else link.verify(ip) { isDuck -> if (isDuck) open(ip) else reject(R.string.manual_no_duck) }
        }
        input.requestFocus()
    }

    private fun show(builder: AlertDialog.Builder) {
        dialog?.dismiss()
        dialog = builder.show()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && isFullScreen) setFullScreen(true) // Dialogs bring the system bars back.
    }

    /** Only the controller hides the system bars; the other screens need the keyboard and back key. */
    private fun setFullScreen(isOn: Boolean) {
        isFullScreen = isOn
        val background = if (isOn) R.color.night else R.color.paper
        findViewById<View>(R.id.root).setBackgroundResource(background)
        window.setBackgroundDrawableResource(background) // Shows wherever the system keeps the content away from an edge.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // The controller also fills the strip beside the camera cutout; see keepClearOfSystemBars.
            window.attributes = WindowManager.LayoutParams().apply {
                copyFrom(window.attributes)
                layoutInDisplayCutoutMode = if (isOn) WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                else WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT
            }
            findViewById<View>(R.id.root).requestApplyInsets()
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.apply {
                systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                if (isOn) hide(WindowInsets.Type.systemBars()) else show(WindowInsets.Type.systemBars())
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = if (isOn) {
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
            } else View.SYSTEM_UI_FLAG_VISIBLE
        }
    }

    /** The app draws edge to edge (Android 15 forces it); keep the console and the keyboard apart from the bars. */
    @Suppress("DEPRECATION") // Android 15 ignores setDecorFitsSystemWindows and always behaves like false.
    private fun keepClearOfSystemBars() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        window.setDecorFitsSystemWindows(false)
        findViewById<View>(R.id.root).setOnApplyWindowInsetsListener { root, insets ->
            if (isFullScreen) {
                root.setPadding(0, 0, 0, 0)
                val cutout = insets.getInsets(WindowInsets.Type.displayCutout())
                // The same on both sides, so nothing moves when the phone is turned around.
                page.keepSidesClear((maxOf(cutout.left, cutout.right) / resources.displayMetrics.density).roundToInt())
                return@setOnApplyWindowInsetsListener WindowInsets.CONSUMED
            }
            val space = insets.getInsets(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
            root.setPadding(space.left, space.top, space.right, space.bottom)
            WindowInsets.CONSUMED
        }
    }

    private companion object {
        const val KEY_IP = "ip"
        const val RETRY_MS = 3000L
        const val LOST_RETRY_MS = 800L
    }
}
