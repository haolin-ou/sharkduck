package com.duckremote.app

import org.junit.Assert.*
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import kotlin.concurrent.thread

class DuckFinderTest {
    private fun respond(body: String, status: String = "200 OK"): Duck? =
        ServerSocket(0, 5, InetAddress.getByName("127.0.0.1")).use { server ->
            thread(isDaemon = true) {
                runCatching {
                    while (true) server.accept().use { peer ->
                        val input = peer.getInputStream().bufferedReader()
                        while (input.readLine().isNotEmpty()) Unit
                        peer.getOutputStream().write(
                            "HTTP/1.1 $status\r\nContent-Length: ${body.toByteArray().size}\r\nConnection: close\r\n\r\n$body".toByteArray())
                    }
                }
            }
            DuckProbe(server.localPort).check("127.0.0.1", 1000)
        }

    @Test fun `recognises the duck health reply`() =
        assertEquals(Duck("127.0.0.1", "1.0.340"), respond("""{"ready": true, "version": "1.0.340"}"""))

    @Test fun `ignores other devices on the same port`() {
        assertNull(respond("<html>router</html>"))
        assertNull(respond("""{"ready": false, "version": "1.0.340"}"""))
        assertNull(respond("""{"ready": true, "version": "1.0.340"}""", "404 Not Found"))
    }

    @Test fun `closed port is not a duck`() {
        val port = ServerSocket(0).use { it.localPort }
        assertNull(DuckProbe(port).check("127.0.0.1", 300))
    }

    @Test fun `scan returns every duck in address order`() {
        val ducks = setOf("192.168.1.9", "192.168.1.200")
        val found = scanForDucks(DuckAddress.neighbours("192.168.1.2", 24)) { ip -> if (ip in ducks) Duck(ip, "x") else null }
        assertEquals(listOf("192.168.1.9", "192.168.1.200"), found.map { it.ip })
    }

    @Test fun `one failing probe does not stop the scan`() {
        val found = scanForDucks(listOf("a", "b")) { ip -> if (ip == "a") error("boom") else Duck(ip, "x") }
        assertEquals(listOf("b"), found.map { it.ip })
    }
}
