package com.duckremote.app

import java.io.IOException
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.util.concurrent.Callable
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors

data class Duck(val ip: String, val version: String)

/** Asks an address whether it is a duck. The health endpoint is read-only and needs no session. */
class DuckProbe(private val port: Int = DUCK_PORT) {
    fun check(ip: String, timeoutMs: Int): Duck? {
        val connection = URL("http://$ip:$port/api/mobile/health").openConnection(Proxy.NO_PROXY) as HttpURLConnection
        return try {
            connection.connectTimeout = timeoutMs
            connection.readTimeout = maxOf(timeoutMs, MIN_READ_TIMEOUT_MS)
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.setRequestProperty("Connection", "close")
            if (connection.responseCode != HttpURLConnection.HTTP_OK) return null
            val body = connection.inputStream.use { input ->
                val buffer = ByteArray(MAX_REPLY_BYTES)
                var size = 0
                while (size < buffer.size) {
                    val count = input.read(buffer, size, buffer.size - size)
                    if (count < 0) break
                    size += count
                }
                String(buffer, 0, size, Charsets.UTF_8)
            }
            val version = VERSION.find(body)?.groupValues?.get(1)
            if (version != null && READY.containsMatchIn(body)) Duck(ip, version) else null
        } catch (_: IOException) {
            null // Nobody there, or not an HTTP service: the normal answer for most addresses.
        } finally {
            connection.disconnect()
        }
    }

    private companion object {
        const val MIN_READ_TIMEOUT_MS = 1500
        const val MAX_REPLY_BYTES = 2048
        val READY = Regex(""""ready"\s*:\s*true""")
        val VERSION = Regex(""""version"\s*:\s*"([^"]{1,40})"""")
    }
}

private const val SCAN_THREADS = 128

fun scanForDucks(hosts: List<String>, check: (String) -> Duck?): List<Duck> {
    if (hosts.isEmpty()) return emptyList()
    val pool = Executors.newFixedThreadPool(minOf(SCAN_THREADS, hosts.size))
    try {
        return pool.invokeAll(hosts.map { host -> Callable { check(host) } }).mapNotNull { result ->
            try { result.get() } catch (_: ExecutionException) { null }
        }
    } finally {
        pool.shutdownNow()
    }
}
