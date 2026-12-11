package com.sharkduck.sharkduck

import java.util.UUID

/** Extracts a usable address from the advertised Microduck formats. */
internal object DuckAdvertisement {
    // The company ID is shared. The service UUID identifies the address format.
    val SERVICE_UUID: UUID = UUID.fromString("6f5d2a10-3b47-4c8e-9a1f-2d7e8c4b6019")
    const val MANUFACTURER_ID = 0xffff
    private const val EXTENDED_MARK = 0x01
    private const val ADDRESS_SIZE = 4
    private val legacyName = Regex(
        "^kissqy ([0-9]{1,3}(?:\\.[0-9]{1,3}){3})$",
        RegexOption.IGNORE_CASE,
    )

    fun isNative(serviceUuids: Collection<UUID>) = SERVICE_UUID in serviceUuids

    fun hasCompleteName(data: ByteArray): Boolean {
        var index = 0
        while (index < data.size) {
            val length = data[index].toInt() and 0xff
            val end = index + 1 + length
            if (length == 0 || end > data.size) return false
            if ((data[index + 1].toInt() and 0xff) == 0x09) return length > 1
            index = end
        }
        return false
    }

    fun candidate(
        localName: String?,
        serviceUuids: Collection<UUID>,
        manufacturerData: ByteArray?,
    ): String? {
        if (isNative(serviceUuids) && manufacturerData != null) {
            wireAddress(manufacturerData)?.let { return it }
        }
        val name = localName?.trim() ?: return null
        val address = legacyName.matchEntire(name)?.groupValues?.get(1) ?: return null
        val octets = address.split('.').map { octet ->
            val value = octet.toIntOrNull() ?: return null
            if (value !in 0..255 || value.toString() != octet) return null
            value
        }
        return lanAddress(octets)
    }

    private fun wireAddress(data: ByteArray): String? {
        val extended = data.size == ADDRESS_SIZE + 1 && data.last() == EXTENDED_MARK.toByte()
        if (data.size != ADDRESS_SIZE && !extended) return null
        return lanAddress(List(ADDRESS_SIZE) { data[it].toInt() and 0xff })
    }

    private fun lanAddress(octets: List<Int>): String? {
        val first = octets[0]
        val second = octets[1]
        val local = first == 10 ||
            (first == 172 && second in 16..31) ||
            (first == 192 && second == 168) ||
            (first == 169 && second == 254)
        return if (local) octets.joinToString(".") else null
    }
}
