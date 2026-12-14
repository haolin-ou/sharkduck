package com.sharkduck.sharkduck

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.util.UUID

class MainActivity : FlutterActivity() {
    private var gallery: DuckCapture? = null
    private val handler = Handler(Looper.getMainLooper())
    private val results = linkedMapOf<BluetoothDevice, NearbyRobot>()
    private var provisioning: DuckProvisioningGatt? = null
    private var richScan = false

    private data class NearbyRobot(
        val id: String,
        val name: String?,
        val address: String?,
        val native: Boolean,
        val connectable: Boolean,
        val nameComplete: Boolean,
    ) {
        fun payload() = mapOf(
            "id" to id, "name" to name, "address" to address,
            "native" to native, "connectable" to connectable, "nameComplete" to nameComplete,
        )
    }
    private var pending: MethodChannel.Result? = null
    private var scanner: BluetoothLeScanner? = null
    private var callback: ScanCallback? = null
    private var waitingForPermission = false
    private val deadline = Runnable { finishScan() }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        MethodChannel(engine.dartExecutor.binaryMessenger, "sharkduck/discovery")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "scan", "scanRobots" -> requestScan(result, call.method == "scanRobots", call.arguments == true)
                    "openSettings" -> {
                        val intent = if (call.arguments == true) {
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                        } else {
                            Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
                        }
                        try {
                            startActivity(intent)
                            result.success(null)
                        } catch (_: android.content.ActivityNotFoundException) {
                            result.error("unavailable", null, null)
                        } catch (_: SecurityException) {
                            result.error("unavailable", null, null)
                        }
                    }
                    "cancel" -> {
                        finishScan()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        val messenger = engine.dartExecutor.binaryMessenger
        gallery = DuckCapture(this, messenger)
        val provisioningChannel = MethodChannel(messenger, "sharkduck/ble-provisioning")
        val gatt = DuckProvisioningGatt(this, handler, provisioningChannel)
        provisioning = gatt
        provisioningChannel.setMethodCallHandler { call, result ->
            val link = call.argument<Int>("link")
            if (link == null) {
                result.error("unavailable", null, null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "open" -> openCandidate(gatt, call.argument<String>("candidate"), link, result)
                "write" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null) result.error("unavailable", null, null)
                    else gatt.write(link, bytes, result)
                }
                "close" -> {
                    gatt.close(link)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        val settings = getSharedPreferences("settings", Context.MODE_PRIVATE)
        MethodChannel(
            messenger,
            "sharkduck/settings",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "loadLanguage" -> result.success(settings.getString("language", null))
                "saveLanguage" -> {
                    val language = call.arguments as? String
                    if (language != "system" && language != "zh" && language != "en") {
                        result.error("invalid_language", null, null)
                    } else if (settings.edit().putString("language", language).commit()) {
                        result.success(null)
                    } else {
                        result.error("save_failed", null, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
        val recentDevice = getSharedPreferences("recent_device", Context.MODE_PRIVATE)
        MethodChannel(engine.dartExecutor.binaryMessenger, "sharkduck/recent-device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "load" -> {
                        val address = recentDevice.getString("address", null)
                        val nickname = recentDevice.getString("nickname", null)
                        result.success(
                            if (address != null && nickname != null) {
                                mapOf("address" to address, "nickname" to nickname, "serial" to recentDevice.getString("serial", null).orEmpty())
                            } else null
                        )
                    }
                    "save" -> {
                        val address = call.argument<String>("address")
                        val nickname = call.argument<String>("nickname")
                        if (address.isNullOrBlank() || address.length > 21 ||
                            nickname.isNullOrBlank() || nickname.length > 160
                        ) {
                            result.error("invalid_entry", null, null)
                        } else {
                            recentDevice.edit()
                                .putString("address", address)
                                .putString("nickname", nickname)
                                .putString("serial", call.argument<String>("serial"))
                                .apply()
                            result.success(null)
                        }
                    }
                    "clear" -> {
                        recentDevice.edit().remove("address").remove("nickname").remove("serial").apply()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    @SuppressLint("MissingPermission")
    private fun openCandidate(
        gatt: DuckProvisioningGatt, id: String?, link: Int, result: MethodChannel.Result,
    ) {
        if (pending != null || waitingForPermission) {
            result.error("busy", null, null)
            return
        }
        val candidate = results.entries.firstOrNull { it.value.id == id }
        if (candidate == null || !candidate.value.native || !candidate.value.connectable) {
            result.error("unavailable", null, null)
            return
        }
        try {
            val adapter = getSystemService(BluetoothManager::class.java)?.adapter
            if (adapter?.isEnabled != true) result.error("disabled", null, null)
            else gatt.open(candidate.key, link, result)
        } catch (_: SecurityException) {
            result.error("permission", null, null)
        } catch (_: IllegalStateException) {
            result.error("disabled", null, null)
        }
    }

    private fun requestScan(result: MethodChannel.Result, rich: Boolean, automatic: Boolean) {
        if (pending != null || waitingForPermission || provisioning?.isOpen == true) {
            result.error("busy", null, null)
            return
        }
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)) {
            result.error("unavailable", null, null)
            return
        }
        pending = result
        richScan = rich
        results.clear()
        val required = if (Build.VERSION.SDK_INT >= 31) {
            arrayOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT)
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        val missing = required.filter {
            checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            beginScan()
        } else if (automatic) {
            finishScan("permission")
        } else {
            waitingForPermission = true
            requestPermissions(missing.toTypedArray(), PERMISSION_REQUEST)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERMISSION_REQUEST) return
        waitingForPermission = false
        if (pending == null) return
        if (grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }) {
            beginScan()
        } else {
            finishScan("permission")
        }
    }

    @SuppressLint("MissingPermission")
    private fun beginScan() {
        try {
            val bluetooth = getSystemService(BluetoothManager::class.java)?.adapter
            if (bluetooth?.isEnabled != true) {
                finishScan("disabled")
                return
            }
            val activeScanner = bluetooth.bluetoothLeScanner
            if (activeScanner == null) {
                finishScan("unavailable")
                return
            }
            scanner = activeScanner
            val extended = Build.VERSION.SDK_INT >= 26 && bluetooth.isLeExtendedAdvertisingSupported
            handler.postDelayed(deadline, 5000)
            startScan(activeScanner, extended)
        } catch (error: SecurityException) {
            finishScan("permission")
        } catch (error: IllegalStateException) {
            finishScan("scan_failed")
        }
    }

    @SuppressLint("MissingPermission")
    private fun startScan(activeScanner: BluetoothLeScanner, extended: Boolean) {
        val observer = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                record(this, result)
            }

            override fun onBatchScanResults(found: List<ScanResult>) {
                found.forEach { record(this, it) }
            }

            override fun onScanFailed(errorCode: Int) {
                handler.post {
                    if (callback !== this) return@post
                    if (extended && errorCode == ScanCallback.SCAN_FAILED_FEATURE_UNSUPPORTED) {
                        startScan(activeScanner, extended = false)
                    } else {
                        finishScan("scan_failed")
                    }
                }
            }
        }
        callback = observer
        try {
            val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            if (Build.VERSION.SDK_INT >= 26 && extended) {
                settings.setLegacy(false)
            }
            activeScanner.startScan(emptyList(), settings.build(), observer)
        } catch (error: SecurityException) {
            finishScan("permission")
        } catch (error: IllegalStateException) {
            finishScan("scan_failed")
        }
    }

    private fun record(observer: ScanCallback, result: ScanResult) {
        val advertisement = result.scanRecord ?: return
        val uuids = advertisement.serviceUuids.orEmpty().map { it.uuid }
        val ip = DuckAdvertisement.candidate(
            localName = advertisement.deviceName,
            serviceUuids = uuids,
            manufacturerData = advertisement.getManufacturerSpecificData(DuckAdvertisement.MANUFACTURER_ID),
        )
        val native = DuckAdvertisement.isNative(uuids)
        if (ip == null && !native) return
        val name = advertisement.deviceName?.trim()?.takeIf {
            it.isNotEmpty() && it.length <= 160 && it.none(Char::isISOControl)
        }
        val complete = name != null && DuckAdvertisement.hasCompleteName(advertisement.bytes)
        val connectable = Build.VERSION.SDK_INT < 26 || result.isConnectable
        handler.post {
            if (callback !== observer) return@post
            val previous = results[result.device]
            if (previous == null && results.size >= 32) return@post
            results[result.device] = NearbyRobot(
                id = previous?.id ?: UUID.randomUUID().toString(),
                name = if (!complete && previous?.nameComplete == true) previous.name else name ?: previous?.name,
                address = ip,
                native = native,
                connectable = connectable,
                nameComplete = complete || previous?.nameComplete == true,
            )
        }
    }

    @SuppressLint("MissingPermission")
    private fun finishScan(code: String? = null) {
        handler.removeCallbacks(deadline)
        val observer = callback
        callback = null
        if (observer != null) {
            try {
                scanner?.stopScan(observer)
            } catch (ignored: SecurityException) {
                // The user may have revoked the permission while a scan was active.
            } catch (ignored: IllegalStateException) {
                // The adapter may have turned off during the scan.
            }
        }
        scanner = null
        val request = pending
        pending = null
        if (code == null) {
            if (richScan) request?.success(results.values.map(NearbyRobot::payload))
            else request?.success(results.values.mapNotNull { it.address }.distinct())
        } else {
            results.clear()
            request?.error(code, null, null)
        }
    }

    override fun onStop() {
        gallery?.interrupt()
        provisioning?.close()
        if (!waitingForPermission) finishScan()
        super.onStop()
    }

    override fun onDestroy() {
        gallery?.interrupt()
        provisioning?.close()
        results.clear()
        finishScan()
        super.onDestroy()
    }

    companion object {
        private const val PERMISSION_REQUEST = 51
    }
}
