package com.sharkduck.sharkduck

import java.util.UUID

/** Runs without Android framework, a handset, or a JUnit dependency. */
internal object DuckAdvertisementContract {
    private val stockService = UUID.fromString("6f5d2a10-3b47-4c8e-9a1f-2d7e8c4b6019")
    private val unrelatedService = UUID.fromString("0000180f-0000-1000-8000-00805f9b34fb")

    @JvmStatic
    fun main(args: Array<String>) {
        check(DuckAdvertisement.SERVICE_UUID == stockService)
        check(DuckAdvertisement.MANUFACTURER_ID == 65535)
        println("PASS official API 40 discriminator")

        match("network order and unsigned bytes", "192.168.137.207",
            payload = bytes(192, 168, 137, 207))
        match("extended twin", "192.168.137.207",
            payload = bytes(192, 168, 137, 207, 1))
        match("anonymous stock advertisement", "10.4.7.9",
            name = null, payload = bytes(10, 4, 7, 9))
        match("stock UUID alongside unrelated services", "172.16.4.170",
            services = listOf(unrelatedService, stockService), payload = bytes(172, 16, 4, 170))
        match("shared manufacturer ID without UUID", null, services = emptyList(),
            payload = bytes(192, 168, 137, 207))
        match("unrelated service with the shared manufacturer ID", null,
            services = listOf(unrelatedService), payload = bytes(192, 168, 137, 207))
        match("service UUID without manufacturer data", null, payload = null)

        match("truncated address", null, payload = bytes(192, 168, 137))
        match("wrong extended marker", null, payload = bytes(192, 168, 137, 207, 2))
        match("unknown additional fields", null, payload = bytes(192, 168, 137, 207, 1, 0))
        match("offline zero address", null, payload = bytes(0, 0, 0, 0))
        match("offline extended advertisement", null, payload = bytes(0, 0, 0, 0, 1))
        match("reversed octets are not the advertised LAN address", null,
            payload = bytes(207, 137, 168, 192))
        match("loopback is not a candidate", null, payload = bytes(127, 0, 0, 1))
        match("multicast is not a candidate", null, payload = bytes(224, 0, 0, 9))
        match("public IPv4 is not a candidate", null, payload = bytes(8, 8, 4, 4))
        match("outside the private 172 range", null, payload = bytes(172, 32, 1, 8))
        match("upper private 172 range", "172.31.1.8", payload = bytes(172, 31, 1, 8))
        match("link-local address", "169.254.1.8", payload = bytes(169, 254, 1, 8))

        match("legacy V340 name", "192.168.2.12", name = "kissqy 192.168.2.12",
            services = emptyList())
        match("legacy name with a nonmatching manufacturer-data collision", "10.4.7.9",
            name = "kissqy 10.4.7.9", services = listOf(unrelatedService),
            payload = bytes(192, 168, 137, 207))
        match("valid stock data takes precedence over a stale legacy name", "192.168.137.207",
            name = "kissqy 10.4.7.9", payload = bytes(192, 168, 137, 207))
        match("malformed stock data does not suppress a valid legacy name", "10.4.7.9",
            name = "kissqy 10.4.7.9", payload = bytes(192, 168, 137, 207, 2))
        match("invalid legacy octet", null, name = "kissqy 192.168.2.256", services = emptyList())
        match("ambiguous legacy octet", null, name = "kissqy 192.168.02.12", services = emptyList())
        match("invalid legacy name suffix", null,
            name = "kissqy 192.168.2.12:8091", services = emptyList())

        val name = "fixture-duck"
        val first = DuckAdvertisement.candidate(name, listOf(stockService), bytes(10, 2, 3, 40))
        val second = DuckAdvertisement.candidate(name, listOf(stockService), bytes(10, 2, 3, 41))
        val twin = DuckAdvertisement.candidate("fixture-duck-extended", listOf(stockService),
            bytes(10, 2, 3, 40, 1))
        check(listOf(first, second, twin) == listOf("10.2.3.40", "10.2.3.41", "10.2.3.40"))
        println("PASS same name can identify distinct candidates, and twins keep the same address")
        println("All advertisement contract cases passed.")
    }

    private fun match(
        description: String,
        expected: String?,
        name: String? = "fixture-duck",
        services: Collection<UUID> = listOf(stockService),
        payload: ByteArray? = null,
    ) {
        val actual = DuckAdvertisement.candidate(name, services, payload)
        check(actual == expected) { "$description: expected $expected, got $actual" }
        println("PASS $description")
    }

    private fun bytes(vararg values: Int): ByteArray =
        ByteArray(values.size) { index -> values[index].toByte() }
}
