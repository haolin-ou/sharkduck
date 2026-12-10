package com.sharkduck.sharkduck

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothManager
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val handler = Handler(Looper.getMainLooper())
    private val results = linkedSetOf<String>()
    private val namePattern = Regex("^kissqy ([0-9]{1,3}(?:\\.[0-9]{1,3}){3})$", RegexOption.IGNORE_CASE)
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
                    "scan" -> requestScan(result)
                    "cancel" -> {
                        finishScan()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun requestScan(result: MethodChannel.Result) {
        if (pending != null || waitingForPermission) {
            result.error("busy", "正在搜索附近设备", null)
            return
        }
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)) {
            result.error("unavailable", "当前设备不可用蓝牙扫描", null)
            return
        }
        pending = result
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
            finishScan("permission", "附近设备权限未授予，可以手动输入 IP")
        }
    }

    @SuppressLint("MissingPermission")
    private fun beginScan() {
        try {
            val bluetooth = getSystemService(BluetoothManager::class.java)?.adapter
            if (bluetooth?.isEnabled != true) {
                finishScan("disabled", "请开启蓝牙，或手动输入 IP")
                return
            }
            val activeScanner = bluetooth.bluetoothLeScanner
            if (activeScanner == null) {
                finishScan("unavailable", "暂时无法扫描附近设备")
                return
            }
            val observer = object : ScanCallback() {
                override fun onScanResult(callbackType: Int, result: ScanResult) {
                    record(this, result)
                }

                override fun onBatchScanResults(found: List<ScanResult>) {
                    found.forEach { record(this, it) }
                }

                override fun onScanFailed(errorCode: Int) {
                    handler.post {
                        if (callback === this) {
                            finishScan("scan_failed", "扫描暂不可用，可以手动输入 IP")
                        }
                    }
                }
            }
            scanner = activeScanner
            callback = observer
            val settings = ScanSettings.Builder()
                .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
                .build()
            activeScanner.startScan(emptyList(), settings, observer)
            handler.postDelayed(deadline, 5000)
        } catch (error: SecurityException) {
            finishScan("permission", "附近设备权限不可用")
        } catch (error: IllegalStateException) {
            finishScan("scan_failed", "蓝牙扫描不可用")
        }
    }

    @SuppressLint("MissingPermission")
    private fun record(observer: ScanCallback, result: ScanResult) {
        val advertised = result.scanRecord?.deviceName ?: return
        val ip = namePattern.matchEntire(advertised.trim())?.groupValues?.get(1) ?: return
        handler.post {
            if (callback === observer && results.size < 32) results.add(ip)
        }
    }

    @SuppressLint("MissingPermission")
    private fun finishScan(code: String? = null, message: String? = null) {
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
        if (code == null) request?.success(results.toList()) else request?.error(code, message, null)
        results.clear()
    }

    override fun onStop() {
        if (!waitingForPermission) finishScan()
        super.onStop()
    }

    override fun onDestroy() {
        finishScan()
        super.onDestroy()
    }

    companion object {
        private const val PERMISSION_REQUEST = 51
    }
}
