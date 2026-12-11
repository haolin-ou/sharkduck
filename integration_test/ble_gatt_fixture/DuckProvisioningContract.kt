package com.sharkduck.sharkduck

import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothProfile
import android.content.Context
import android.os.Build
import android.os.Handler
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

private val SERVICE = UUID.fromString("6f5d2a10-3b47-4c8e-9a1f-2d7e8c4b6019")
private val RPC = UUID.fromString("6f5d2a11-3b47-4c8e-9a1f-2d7e8c4b6019")
private val CCCD = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")
private val OTHER = UUID.fromString("0000180f-0000-1000-8000-00805f9b34fb")
private const val SUCCESS = BluetoothGatt.GATT_SUCCESS

internal object DuckProvisioningContract {
    @JvmStatic
    fun main(args: Array<String>) {
        case("the stock UUID remains detectable without name, address, or manufacturer data") {
            check(DuckAdvertisement.isNative(listOf(SERVICE)))
            check(!DuckAdvertisement.isNative(listOf(OTHER)))
            check(DuckAdvertisement.candidate(null, listOf(SERVICE), null) == null)
            check(DuckAdvertisement.candidate(null, listOf(SERVICE), byteArrayOf(0, 0, 0, 0)) == null)
        }

        case("only a complete advertising local-name field may constrain identity") {
            check(DuckAdvertisement.hasCompleteName(byteArrayOf(2, 1, 6, 4, 9, 65, 66, 67)))
            check(!DuckAdvertisement.hasCompleteName(byteArrayOf(4, 8, 65, 66, 67)))
            check(!DuckAdvertisement.hasCompleteName(byteArrayOf(5, 9, 65)))
            check(!DuckAdvertisement.hasCompleteName(byteArrayOf(3, 1, 9, 65, 0)))
            check(!DuckAdvertisement.hasCompleteName(byteArrayOf()))
        }

        case("stock write, read, and notify properties and a CCCD are required") {
            val installation = Installation()
            val target = Target(properties = 2 or 16)
            val open = installation.start(target)
            installation.discover(target)
            open.error("unsupported")
            check(target.gatt.closed)
        }

        case("wrong version, empty version and extra version bytes cannot subscribe") {
            for (version in listOf(byteArrayOf(39), byteArrayOf(), byteArrayOf(40, 41))) {
                val installation = Installation()
                val target = Target()
                val open = installation.start(target)
                installation.discover(target)
                installation.read(target, version)
                open.error("unsupported")
                check(target.gatt.descriptorWrites.isEmpty())
            }
        }

        case("unsolicited CCCD and early data cannot finish open") {
            val installation = Installation()
            val target = Target()
            val open = installation.start(target)
            installation.discover(target)
            installation.descriptor(target)
            installation.data(target, byteArrayOf(9))
            open.pending()
            check(installation.channel.events.isEmpty())
            installation.write(link = 71, bytes = byteArrayOf(9)).error("disconnected")
            installation.read(target, byteArrayOf(40))
            open.pending()
            installation.descriptor(target)
            open.expectOpened()
            installation.data(target, byteArrayOf(1, 2, 3))
            check(installation.channel.events.single().method == "data")
        }

        case("duplicate discovery cannot repeat an acknowledged version read") {
            val installation = Installation()
            val target = Target()
            val open = installation.start(target)
            installation.discover(target)
            target.device.callback.onServicesDiscovered(target.gatt, SUCCESS)
            installation.handler.drain()
            check(target.gatt.calls.count { it == "read" } == 1)
            installation.read(target, byteArrayOf(40))
            installation.read(target, byteArrayOf(40))
            check(target.gatt.descriptorWrites.size == 1)
            installation.descriptor(target)
            installation.descriptor(target)
            open.expectOpened()
        }

        case("a rejected subscription closes the link and fails open") {
            val installation = Installation()
            val target = Target()
            val open = installation.start(target)
            installation.discover(target)
            installation.read(target, byteArrayOf(40))
            installation.descriptor(target, 4)
            open.error("unavailable")
            check(installation.channel.events.isEmpty())
            check(target.gatt.closed)
        }

        case("normal reads and previously bonded phones do not prove encryption") {
            val installation = Installation()
            val target = Target()
            target.device.bondState = BluetoothDevice.BOND_BONDED
            installation.ready(target).expectOpened()
        }

        case("successful retry after bonding does not prove this link encryption") {
            val installation = Installation()
            val target = Target()
            val open = installation.start(target)
            installation.discover(target)
            installation.read(target, byteArrayOf(), BluetoothGatt.GATT_INSUFFICIENT_ENCRYPTION)
            check(target.device.bondState == BluetoothDevice.BOND_BONDING)
            open.pending()
            target.device.bondState = BluetoothDevice.BOND_BONDED
            installation.handler.advanceBy(550)
            check(target.gatt.calls.count { it == "read" } == 2)
            installation.read(target, byteArrayOf(40))
            installation.descriptor(target)
            open.expectOpened()
        }

        case("chunk writes require an ACK, serialize, and keep the requested bytes") {
            for (api in listOf(32, 36)) {
                Build.VERSION.SDK_INT = api
                val installation = Installation()
                val target = Target()
                installation.ready(target)
                val payload = ByteArray(20) { it.toByte() }
                val write = installation.write(71, payload)
                write.pending()
                installation.write(71, byteArrayOf(42)).error("busy")
                installation.write(17, byteArrayOf(42)).error("disconnected")
                check(target.gatt.writes.single().contentEquals(payload))
                installation.writeAck(target)
                write.expectSuccess(null)
                installation.write(71, ByteArray(21)).error("busy")
                check(target.gatt.writes.size == 1)
                installation.controller.close()
            }
            Build.VERSION.SDK_INT = 36
        }

        case("lost write acknowledgments close the generation and ignore late data") {
            val installation = Installation()
            val target = Target()
            installation.ready(target)
            val write = installation.write(71, byteArrayOf(9))
            installation.handler.advanceBy(5000)
            write.error("timeout")
            check(target.gatt.closed)
            installation.writeAck(target)
            installation.data(target, byteArrayOf(9))
            check(installation.channel.events.map { it.method } == listOf("closed"))
        }

        case("cancelled opens and stale callbacks cannot settle the next target") {
            val installation = Installation()
            val old = Target()
            val first = installation.start(old)
            installation.discover(old)
            installation.read(old, byteArrayOf(40))
            installation.controller.close(71)
            first.error("disconnected")
            check(old.gatt.closed)

            val next = Target()
            val second = installation.start(next, link = 72)
            installation.discover(next)
            installation.read(next, byteArrayOf(40))
            installation.descriptor(old)
            installation.data(old, byteArrayOf(9))
            installation.controller.close(71)
            second.pending()
            check(!next.gatt.closed)
            installation.descriptor(next)
            second.expectOpened()
            installation.data(next, byteArrayOf(10))
            check((installation.channel.events.single().arguments as Map<*, *>)["link"] == 72)
        }

        case("permissions revoked during open or write settle the Android request once") {
            for (phase in listOf("open", "write")) {
                val installation = Installation()
                val target = Target()
                if (phase == "open") {
                    target.device.denyConnectPermission = true
                    installation.start(target).error("permission")
                } else {
                    installation.ready(target)
                    target.gatt.failWritePermission = true
                    installation.write(71, byteArrayOf(9)).error("permission")
                    check(installation.channel.events.single().method == "closed")
                }
                check(!installation.controller.isOpen)
            }
        }

        case("disconnect with a write awaiting ACK permanently retires the handle") {
            val installation = Installation()
            val target = Target()
            installation.ready(target)
            val write = installation.write(71, byteArrayOf(3))
            target.device.callback.onConnectionStateChange(
                target.gatt, SUCCESS, BluetoothProfile.STATE_DISCONNECTED,
            )
            installation.handler.drain()
            write.error("disconnected")
            check(target.gatt.closed)
            installation.writeAck(target)
            installation.write(71, byteArrayOf(4)).error("disconnected")
            check(target.gatt.writes.size == 1)
            check(installation.channel.events.map { it.method } == listOf("closed"))
        }

        case("an old Android notification is copied before the handler runs") {
            val installation = Installation()
            val target = Target()
            installation.ready(target)
            target.rpc.setValue(byteArrayOf(1, 2, 3))
            target.device.callback.onCharacteristicChanged(target.gatt, target.rpc)
            target.rpc.value!![0] = 99
            installation.handler.drain()
            val event = installation.channel.events.single()
            val bytes = (event.arguments as Map<*, *>)["bytes"] as ByteArray
            check(bytes.contentEquals(byteArrayOf(1, 2, 3)))
        }

        case("Android open has a bounded deadline") {
            val installation = Installation()
            val target = Target()
            val open = installation.start(target)
            installation.handler.advanceBy(21000)
            open.error("timeout")
            check(target.gatt.closed)
            check(!installation.controller.isOpen)
        }
    }

    private fun case(title: String, checkBehavior: () -> Unit) {
        checkBehavior()
        println("PASS " + title)
    }
}

private class Target(properties: Int = 2 or 8 or 16) {
    val rpc = BluetoothGattCharacteristic(RPC, properties)
    val cccd = BluetoothGattDescriptor(CCCD, rpc).also { rpc.cccd = it }
    val gatt = BluetoothGatt(BluetoothGattService(SERVICE, rpc))
    val device = BluetoothDevice(gatt)
}

private class Installation {
    val handler = Handler()
    val channel = MethodChannel()
    val controller = DuckProvisioningGatt(Context(), handler, channel)

    fun start(target: Target, link: Int = 71) =
        RecordedResult().also { controller.open(target.device, link, it) }

    fun discover(target: Target) {
        target.device.callback.onConnectionStateChange(target.gatt, SUCCESS, BluetoothProfile.STATE_CONNECTED)
        handler.drain()
        target.device.callback.onServicesDiscovered(target.gatt, SUCCESS)
        handler.drain()
    }

    fun read(target: Target, version: ByteArray, status: Int = SUCCESS) {
        target.device.callback.onCharacteristicRead(target.gatt, target.rpc, version, status)
        handler.drain()
    }

    fun descriptor(target: Target, status: Int = SUCCESS) {
        target.device.callback.onDescriptorWrite(target.gatt, target.cccd, status)
        handler.drain()
    }

    fun ready(target: Target): RecordedResult {
        val open = start(target)
        discover(target)
        read(target, byteArrayOf(40))
        descriptor(target)
        return open
    }

    fun write(link: Int, bytes: ByteArray) =
        RecordedResult().also { controller.write(link, bytes, it) }

    fun writeAck(target: Target) {
        target.gatt.pendingCharacteristicWrite = false
        target.device.callback.onCharacteristicWrite(target.gatt, target.rpc, SUCCESS)
        handler.drain()
    }

    fun data(target: Target, bytes: ByteArray) {
        target.device.callback.onCharacteristicChanged(target.gatt, target.rpc, bytes)
        handler.drain()
    }
}

private class RecordedResult : MethodChannel.Result {
    private val success = mutableListOf<Any?>()
    private val errors = mutableListOf<String>()
    override fun success(result: Any?) { success.add(result) }
    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
        errors.add(errorCode)
    }
    override fun notImplemented() = error("not_implemented", null, null)

    fun pending() {
        check(success.isEmpty() && errors.isEmpty()) { "completion before the required callback" }
    }
    fun expectOpened() {
        check(errors.isEmpty() && success.size == 1)
        val metadata = success.single() as Map<*, *>
        check(metadata["apiVersion"] == 40 && metadata["protected"] != true) {
            "version must be verified and pairing must not be reported as encryption: " + metadata
        }
    }
    fun expectSuccess(expected: Any?) {
        check(success == listOf(expected) && errors.isEmpty()) { "expected one success: " + success + errors }
    }
    fun error(expected: String) {
        check(errors == listOf(expected) && success.isEmpty()) { "expected one " + expected + " failure: " + errors + success }
    }
}
