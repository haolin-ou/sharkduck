package android.bluetooth

import android.content.Context
import java.util.UUID

object BluetoothStatusCodes {
    const val SUCCESS = 0
}

object BluetoothProfile {
    const val STATE_CONNECTED = 2
    const val STATE_DISCONNECTED = 0
}

open class BluetoothGattCallback {
    open fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {}
    open fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {}
    open fun onCharacteristicRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray, status: Int) {}
    open fun onCharacteristicRead(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {}
    open fun onDescriptorWrite(gatt: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {}
    open fun onCharacteristicWrite(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {}
    open fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {}
    open fun onCharacteristicChanged(gatt: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {}
}

class BluetoothGattCharacteristic(val uuid: UUID, val properties: Int) {
    var writeType = 0
    private var payload: ByteArray? = null
    val value get() = payload
    var cccd: BluetoothGattDescriptor? = null
    fun getDescriptor(uuid: UUID) = cccd?.takeIf { it.uuid == uuid }
    fun setValue(bytes: ByteArray): Boolean {
        payload = bytes.copyOf()
        return true
    }
    companion object {
        const val PROPERTY_READ = 2
        const val PROPERTY_WRITE = 8
        const val PROPERTY_NOTIFY = 16
        const val WRITE_TYPE_DEFAULT = 2
    }
}

class BluetoothGattDescriptor(val uuid: UUID, val characteristic: BluetoothGattCharacteristic) {
    private var payload: ByteArray? = null
    val value get() = payload
    fun setValue(bytes: ByteArray): Boolean {
        payload = bytes.copyOf()
        return true
    }
    companion object {
        val ENABLE_NOTIFICATION_VALUE = byteArrayOf(1, 0)
    }
}

class BluetoothGattService(val uuid: UUID, val characteristic: BluetoothGattCharacteristic) {
    fun getCharacteristic(uuid: UUID) = characteristic.takeIf { it.uuid == uuid }
}

class BluetoothGatt(var service: BluetoothGattService?) {
    val calls = mutableListOf<String>()
    val writes = mutableListOf<ByteArray>()
    val descriptorWrites = mutableListOf<ByteArray>()
    var pendingCharacteristicWrite = false
    var failWritePermission = false
    var disconnected = false
    var closed = false
    fun discoverServices(): Boolean = calls.add("discover")
    fun getService(uuid: UUID) = service?.takeIf { it.uuid == uuid }
    fun readCharacteristic(characteristic: BluetoothGattCharacteristic): Boolean = calls.add("read")
    fun setCharacteristicNotification(characteristic: BluetoothGattCharacteristic, enabled: Boolean): Boolean =
        calls.add("notify:" + enabled)
    fun writeDescriptor(descriptor: BluetoothGattDescriptor, bytes: ByteArray): Int {
        calls.add("subscribe")
        descriptorWrites.add(bytes.copyOf())
        return BluetoothStatusCodes.SUCCESS
    }
    fun writeDescriptor(descriptor: BluetoothGattDescriptor): Boolean =
        writeDescriptor(descriptor, requireNotNull(descriptor.value)) == BluetoothStatusCodes.SUCCESS
    fun writeCharacteristic(characteristic: BluetoothGattCharacteristic, bytes: ByteArray, type: Int): Int {
        if (failWritePermission) throw SecurityException("fixture permission revocation")
        check(type == BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
        check(!pendingCharacteristicWrite)
        pendingCharacteristicWrite = true
        calls.add("write")
        writes.add(bytes.copyOf())
        return BluetoothStatusCodes.SUCCESS
    }
    fun writeCharacteristic(characteristic: BluetoothGattCharacteristic): Boolean =
        writeCharacteristic(characteristic, requireNotNull(characteristic.value), characteristic.writeType) == BluetoothStatusCodes.SUCCESS
    fun disconnect() { disconnected = true }
    fun close() { closed = true }
    companion object {
        const val GATT_SUCCESS = 0
        const val GATT_INSUFFICIENT_AUTHENTICATION = 5
        const val GATT_INSUFFICIENT_ENCRYPTION = 15
    }
}

class BluetoothDevice(private val gatt: BluetoothGatt) {
    lateinit var callback: BluetoothGattCallback
    var bondState = BOND_NONE
    var denyConnectPermission = false
    fun connectGatt(context: Context, autoConnect: Boolean, callback: BluetoothGattCallback, transport: Int): BluetoothGatt {
        if (denyConnectPermission) throw SecurityException("fixture permission denial")
        check(!autoConnect && transport == TRANSPORT_LE)
        this.callback = callback
        return gatt
    }
    fun createBond(): Boolean {
        bondState = BOND_BONDING
        return true
    }
    companion object {
        const val TRANSPORT_LE = 2
        const val BOND_NONE = 10
        const val BOND_BONDING = 11
        const val BOND_BONDED = 12
    }
}
