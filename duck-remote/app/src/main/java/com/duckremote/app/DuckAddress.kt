package com.duckremote.app

const val DUCK_PORT = 8091

/** IPv4 helpers. Only private addresses are accepted: a duck always lives on the local network. */
object DuckAddress {
    private val TYPED = Regex("""^(?:http://)?(\d{1,3}(?:\.\d{1,3}){3})(?::$DUCK_PORT)?/?$""")
    private const val SMALLEST_SCANNED_PREFIX = 24

    fun parse(text: String): String? {
        val plain = text.trim().replace('。', '.').replace('：', ':')
        val ip = TYPED.matchEntire(plain)?.groupValues?.get(1) ?: return null
        return toInt(ip)?.takeIf(::isPrivate)?.let(::toText)
    }

    /** Other hosts beside [ip]. Networks wider than /24 are limited to the phone's own /24. */
    fun neighbours(ip: String, prefix: Int): List<String> {
        val own = toInt(ip)?.takeIf(::isPrivate) ?: return emptyList()
        val bits = prefix.coerceIn(SMALLEST_SCANNED_PREFIX, 32)
        val size = 1 shl (32 - bits)
        val base = own and (size - 1).inv()
        return (1 until size - 1).map { base + it }.filter { it != own }.map(::toText)
    }

    private fun toInt(ip: String): Int? {
        val parts = ip.split('.').map { it.toIntOrNull() ?: return null }
        if (parts.size != 4 || parts.any { it !in 0..255 }) return null
        return parts.fold(0) { total, part -> (total shl 8) or part }
    }

    private fun toText(ip: Int) = listOf(24, 16, 8, 0).joinToString(".") { ((ip ushr it) and 255).toString() }

    private fun isPrivate(ip: Int): Boolean {
        val first = ip ushr 24
        val second = (ip ushr 16) and 255
        return first == 10 || (first == 192 && second == 168) || (first == 172 && second in 16..31)
    }
}
