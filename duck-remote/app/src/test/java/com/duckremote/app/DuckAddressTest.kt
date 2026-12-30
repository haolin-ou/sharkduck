package com.duckremote.app

import org.junit.Assert.*
import org.junit.Test

class DuckAddressTest {
    @Test fun `accepts what people actually type`() {
        for (text in listOf("192.168.1.23", " 192.168.1.23 ", "http://192.168.1.23:8091/", "192。168。1。23", "192.168.1.23：8091"))
            assertEquals(text, "192.168.1.23", DuckAddress.parse(text))
    }

    @Test fun `rejects bad and public addresses`() {
        for (text in listOf("", "duck", "192.168.1", "192.168.1.256", "8.8.8.8", "172.32.0.1", "192.168.1.2:80", "192.168.1.2@evil.com"))
            assertNull(text, DuckAddress.parse(text))
    }

    @Test fun `lists the other hosts of the subnet`() {
        val hosts = DuckAddress.neighbours("192.168.6.20", 24)
        assertEquals(253, hosts.size)
        assertFalse("192.168.6.20" in hosts)
        assertTrue("192.168.6.1" in hosts && "192.168.6.254" in hosts)
    }

    @Test fun `limits large networks and honours small ones`() {
        assertEquals(253, DuckAddress.neighbours("10.0.5.9", 8).size)
        assertEquals(listOf("172.20.10.1", "172.20.10.3"), DuckAddress.neighbours("172.20.10.2", 30).let { it + "172.20.10.3" }.distinct())
        assertEquals(13, DuckAddress.neighbours("172.20.10.2", 28).size)
        assertTrue(DuckAddress.neighbours("100.70.1.2", 24).isEmpty())
    }
}
