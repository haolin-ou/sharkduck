package com.duckremote.app

import android.os.Handler
import android.os.Looper
import java.util.concurrent.Executors

/** Background searching and heartbeat. Every callback arrives on the main thread. */
class DuckLink(private val hosts: () -> List<String>, private val probe: DuckProbe = DuckProbe()) {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var job = 0

    /** Tries [remembered] first, then the whole local network. */
    fun search(remembered: String?, onResult: (List<Duck>) -> Unit) = run(onResult) { current ->
        val known = remembered?.let { probe.check(it, KNOWN_TIMEOUT_MS) }
        if (known != null) listOf(known) else scanForDucks(hosts()) { if (current == job) probe.check(it, SCAN_TIMEOUT_MS) else null }
    }

    /** Checks one typed address. */
    fun verify(ip: String, onResult: (Boolean) -> Unit) = run(onResult) { probe.check(ip, KNOWN_TIMEOUT_MS) != null }

    /** Calls [onLost] after several missed answers in a row; one Wi-Fi hiccup is ignored. */
    fun watch(ip: String, misses: Int = 0, onLost: () -> Unit) {
        val current = ++job
        main.postDelayed({
            if (current == job) run<Boolean>({ alive ->
                val missed = if (alive) 0 else misses + 1
                if (missed >= MAX_MISSES) onLost() else watch(ip, missed, onLost)
            }) { probe.check(ip, KNOWN_TIMEOUT_MS) != null }
        }, HEARTBEAT_MS)
    }

    /** Drops any pending search or heartbeat. */
    fun cancel() { job++ }

    fun shutdown() {
        cancel()
        worker.shutdownNow()
    }

    private fun <T> run(onResult: (T) -> Unit, work: (current: Int) -> T) {
        val current = ++job
        worker.execute {
            if (current != job) return@execute // Replaced while waiting in the queue.
            val result = try { work(current) } catch (_: InterruptedException) { return@execute }
            main.post { if (current == job) onResult(result) }
        }
    }

    private companion object {
        const val KNOWN_TIMEOUT_MS = 1500
        const val SCAN_TIMEOUT_MS = 1400 // Long enough for one lost packet to be sent again.
        const val HEARTBEAT_MS = 3000L
        const val MAX_MISSES = 3
    }
}
