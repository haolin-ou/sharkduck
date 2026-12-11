package android.os

class Handler {
    private data class Item(val whenMs: Long, val action: Runnable)
    private var clock = 0L
    private val queued = mutableListOf<Item>()

    fun post(action: Runnable) = postDelayed(action, 0)
    fun postDelayed(action: Runnable, delayMs: Long): Boolean {
        queued.add(Item(clock + delayMs, action))
        return true
    }
    fun removeCallbacks(action: Runnable) {
        queued.removeAll { it.action === action }
    }
    fun drain() = advanceBy(0)
    fun advanceBy(ms: Long) {
        val end = clock + ms
        while (true) {
            val next = queued.filter { it.whenMs <= end }.minByOrNull { it.whenMs } ?: break
            queued.remove(next)
            clock = next.whenMs
            next.action.run()
        }
        clock = end
    }
}

object Build {
    object VERSION {
        var SDK_INT = 36
    }
}
