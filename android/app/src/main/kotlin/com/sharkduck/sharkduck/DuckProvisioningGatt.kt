package com.sharkduck.sharkduck

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.content.Context
import android.os.Build
import android.os.Handler
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

@SuppressLint("MissingPermission")
internal class DuckProvisioningGatt(
    private val context: Context,
    private val handler: Handler,
    private val channel: MethodChannel,
) {
    private enum class Stage { CONNECTING, DISCOVERING, READING, BONDING, SUBSCRIBING, READY }

    private var active: Attempt? = null
    val isOpen: Boolean get() = active != null

    fun open(device: BluetoothDevice, link: Int, result: MethodChannel.Result) {
        if (active != null) {
            result.error("busy", null, null)
            return
        }
        val attempt = Attempt(device, link, result)
        active = attempt
        handler.postDelayed(attempt.openDeadline, 20000)
        if (!doGatt(attempt) {
                attempt.gatt = device.connectGatt(context, false, attempt.callback, BluetoothDevice.TRANSPORT_LE)
                attempt.gatt != null
            }) finish(attempt, "unavailable")
    }

    fun write(link: Int, bytes: ByteArray, result: MethodChannel.Result) {
        val attempt = active
        val gatt = attempt?.gatt
        val rpc = attempt?.rpc
        if (attempt == null || attempt.link != link || !attempt.ready || gatt == null || rpc == null) {
            result.error("disconnected", null, null)
            return
        }
        if (attempt.pendingWrite != null || bytes.isEmpty() || bytes.size > 20) {
            result.error("busy", null, null)
            return
        }
        attempt.pendingWrite = result
        handler.postDelayed(attempt.writeDeadline, 4000)
        if (!doGatt(attempt) {
                if (Build.VERSION.SDK_INT >= 33) {
                    gatt.writeCharacteristic(rpc, bytes, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT) ==
                        BluetoothStatusCodes.SUCCESS
                } else {
                    writeLegacy(gatt, rpc, bytes)
                }
            }) finish(attempt, "disconnected")
    }

    @Suppress("DEPRECATION")
    private fun writeLegacy(
        gatt: BluetoothGatt, rpc: BluetoothGattCharacteristic, bytes: ByteArray,
    ): Boolean {
        rpc.writeType = BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        if (!rpc.setValue(bytes)) return false
        return gatt.writeCharacteristic(rpc)
    }

    fun close(link: Int? = null) {
        val attempt = active ?: return
        if (link == null || link == attempt.link) finish(attempt, "disconnected")
    }

    private inner class Attempt(
        val device: BluetoothDevice,
        val link: Int,
        var pendingOpen: MethodChannel.Result?,
    ) {
        var gatt: BluetoothGatt? = null
        var rpc: BluetoothGattCharacteristic? = null
        var pendingWrite: MethodChannel.Result? = null
        var stage = Stage.CONNECTING
        val ready: Boolean get() = stage == Stage.READY
        var version = 0
        var protectedReadRequired = false
        val openDeadline = Runnable { finish(this, "timeout") }
        val writeDeadline = Runnable { finish(this, "timeout") }

        val callback = object : BluetoothGattCallback() {
            override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
                dispatch(this@Attempt, gatt) {
                    if (status != BluetoothGatt.GATT_SUCCESS ||
                        newState == BluetoothProfile.STATE_DISCONNECTED
                    ) {
                        finish(this@Attempt, "disconnected")
                    } else if (newState == BluetoothProfile.STATE_CONNECTED && stage == Stage.CONNECTING) {
                        stage = Stage.DISCOVERING
                        if (!doGatt(this@Attempt) { gatt.discoverServices() }) {
                            finish(this@Attempt, "unavailable")
                        }
                    }
                }
            }

            override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
                dispatch(this@Attempt, gatt) {
                    if (stage != Stage.DISCOVERING) return@dispatch
                    val pipe = gatt.getService(DuckAdvertisement.SERVICE_UUID)?.getCharacteristic(RPC_UUID)
                    val required = BluetoothGattCharacteristic.PROPERTY_READ or
                        BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_NOTIFY
                    if (status != BluetoothGatt.GATT_SUCCESS || pipe == null ||
                        pipe.properties and required != required || pipe.getDescriptor(CCCD_UUID) == null
                    ) {
                        finish(this@Attempt, "unsupported")
                    } else {
                        rpc = pipe
                        readVersion(this@Attempt)
                    }
                }
            }

            override fun onCharacteristicRead(
                gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic,
                value: ByteArray, status: Int,
            ) = versionRead(this@Attempt, gatt, characteristic, value.copyOf(), status)

            @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
            override fun onCharacteristicRead(
                gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int,
            ) = versionRead(this@Attempt, gatt, characteristic, characteristic.value?.copyOf(), status)

            override fun onDescriptorWrite(
                gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int,
            ) {
                dispatch(this@Attempt, gatt) {
                    if (descriptor.uuid != CCCD_UUID || descriptor.characteristic !== rpc || stage != Stage.SUBSCRIBING) {
                        return@dispatch
                    }
                    if (status != BluetoothGatt.GATT_SUCCESS) {
                        finish(this@Attempt, "unavailable")
                        return@dispatch
                    }
                    stage = Stage.READY
                    handler.removeCallbacks(openDeadline)
                    pendingOpen?.success(mapOf("apiVersion" to version))
                    pendingOpen = null
                }
            }

            override fun onCharacteristicWrite(
                gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int,
            ) {
                dispatch(this@Attempt, gatt) {
                    if (characteristic !== rpc || pendingWrite == null) return@dispatch
                    if (status != BluetoothGatt.GATT_SUCCESS) {
                        finish(this@Attempt, "disconnected")
                        return@dispatch
                    }
                    handler.removeCallbacks(writeDeadline)
                    val write = pendingWrite
                    pendingWrite = null
                    write?.success(null)
                }
            }

            override fun onCharacteristicChanged(
                gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray,
            ) = notification(this@Attempt, gatt, characteristic, value.copyOf())

            @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
            override fun onCharacteristicChanged(
                gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic,
            ) = notification(this@Attempt, gatt, characteristic, characteristic.value?.copyOf())
        }
    }

    private fun dispatch(attempt: Attempt, gatt: BluetoothGatt, action: () -> Unit) {
        handler.post {
            if (active === attempt && attempt.gatt === gatt) action()
        }
    }

    private fun readVersion(attempt: Attempt) {
        attempt.stage = Stage.READING
        if (!doGatt(attempt) {
                val gatt = attempt.gatt
                val rpc = attempt.rpc
                gatt != null && rpc != null && gatt.readCharacteristic(rpc)
            }) finish(attempt, "unavailable")
    }

    private fun versionRead(
        attempt: Attempt, gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic,
        value: ByteArray?, status: Int,
    ) {
        dispatch(attempt, gatt) {
            if (characteristic !== attempt.rpc || attempt.stage != Stage.READING) return@dispatch
            if (status == BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION ||
                status == BluetoothGatt.GATT_INSUFFICIENT_ENCRYPTION
            ) {
                if (attempt.protectedReadRequired) {
                    finish(attempt, "unavailable")
                    return@dispatch
                }
                attempt.protectedReadRequired = true
                attempt.stage = Stage.BONDING
                beginBond(attempt)
                return@dispatch
            }
            if (status != BluetoothGatt.GATT_SUCCESS || value?.size != 1 ||
                (value[0].toInt() and 0xff) != 40
            ) {
                finish(attempt, "unsupported")
                return@dispatch
            }
            attempt.version = 40
            attempt.stage = Stage.SUBSCRIBING
            val descriptor = characteristic.getDescriptor(CCCD_UUID)
            if (descriptor == null || !doGatt(attempt) {
                    gatt.setCharacteristicNotification(characteristic, true) &&
                        subscribe(gatt, descriptor)
                }) finish(attempt, "unavailable")
        }
    }

    private fun beginBond(attempt: Attempt) {
        if (!doGatt(attempt) {
                if (attempt.device.bondState == BluetoothDevice.BOND_NONE) {
                    attempt.device.createBond()
                } else true
            }) {
            finish(attempt, "unavailable")
            return
        }
        checkBond(attempt, 0)
    }

    private fun checkBond(attempt: Attempt, polls: Int) {
        if (active !== attempt || attempt.stage != Stage.BONDING) return
        if (polls >= 40) {
            finish(attempt, "timeout")
            return
        }
        if (!doGatt(attempt) {
                if (attempt.device.bondState == BluetoothDevice.BOND_BONDED) {
                    handler.postDelayed({
                        if (active === attempt) readVersion(attempt)
                    }, 300)
                } else {
                    handler.postDelayed({ checkBond(attempt, polls + 1) }, 250)
                }
                true
            }) finish(attempt, "unavailable")
    }

    @Suppress("DEPRECATION")
    private fun subscribe(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor): Boolean {
        val enable = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        return if (Build.VERSION.SDK_INT >= 33) {
            gatt.writeDescriptor(descriptor, enable) == BluetoothStatusCodes.SUCCESS
        } else {
            descriptor.setValue(enable) && gatt.writeDescriptor(descriptor)
        }
    }

    private fun notification(
        attempt: Attempt, gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, bytes: ByteArray?,
    ) {
        dispatch(attempt, gatt) {
            if (characteristic === attempt.rpc && attempt.ready && bytes != null && bytes.size in 1..512) {
                channel.invokeMethod("data", mapOf("link" to attempt.link, "bytes" to bytes))
            }
        }
    }

    private fun doGatt(attempt: Attempt, action: () -> Boolean): Boolean {
        return try {
            action()
        } catch (_: SecurityException) {
            finish(attempt, "permission")
            false
        } catch (_: IllegalStateException) {
            finish(attempt, "disconnected")
            false
        }
    }

    private fun finish(attempt: Attempt, reason: String) {
        if (active !== attempt) return
        active = null
        handler.removeCallbacks(attempt.openDeadline)
        handler.removeCallbacks(attempt.writeDeadline)
        attempt.pendingOpen?.error(reason, null, null)
        attempt.pendingOpen = null
        attempt.pendingWrite?.error(reason, null, null)
        attempt.pendingWrite = null
        if (attempt.ready) channel.invokeMethod("closed", mapOf("link" to attempt.link))
        attempt.gatt?.let { handle ->
            try {
                handle.disconnect()
            } catch (_: SecurityException) {
                // Bluetooth permissions can change while the link is open.
            } finally {
                runCatching { handle.close() }
            }
        }
        attempt.gatt = null
    }

    companion object {
        private val RPC_UUID = UUID.fromString("6f5d2a11-3b47-4c8e-9a1f-2d7e8c4b6019")
        private val CCCD_UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
    }
}
