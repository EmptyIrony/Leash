package dev.leash.personal.core.platform

/**
 * Pure Kotlin UTF-8 URL encoding/decoding (`application/x-www-form-urlencoded` and `file://` percent decoding),
 * free of `java.net.URLEncoder`/`URLDecoder`.
 */
object UrlEncoding {
    private const val HEX = "0123456789ABCDEF"

    /** Matches `URLEncoder.encode(value, "UTF-8")`: unreserved ASCII + `*`, space as `+`, everything else `%XX`. */
    fun encodeFormUtf8(value: String): String {
        val bytes = value.encodeToByteArray()
        val out = StringBuilder(bytes.size)
        for (b in bytes) {
            val v = b.toInt() and 0xFF
            when {
                v in 'a'.code..'z'.code ||
                    v in 'A'.code..'Z'.code ||
                    v in '0'.code..'9'.code ||
                    v == '.'.code || v == '-'.code || v == '*'.code || v == '_'.code -> out.append(v.toChar())
                v == ' '.code -> out.append('+')
                else -> {
                    out.append('%')
                    out.append(HEX[(v ushr 4) and 0x0F])
                    out.append(HEX[v and 0x0F])
                }
            }
        }
        return out.toString()
    }

    /** Matches `URLDecoder.decode(value, "UTF-8")`, returning [value] unchanged on malformed `%` escapes. */
    fun decodeFormUtf8(value: String): String {
        if ('%' !in value && '+' !in value) return value
        val buf = ByteBufferBuilder(value.length)
        var i = 0
        while (i < value.length) {
            when (val c = value[i]) {
                '+' -> {
                    buf.writeByte(' '.code)
                    i++
                }
                '%' -> {
                    if (i + 2 >= value.length) return value
                    val hi = hexVal(value[i + 1])
                    val lo = hexVal(value[i + 2])
                    if (hi < 0 || lo < 0) return value
                    buf.writeByte((hi shl 4) or lo)
                    i += 3
                }
                else -> {
                    buf.writeBytes(c.toString().encodeToByteArray())
                    i++
                }
            }
        }
        return buf.toByteArray().decodeToString()
    }

    /** Percent-decodes UTF-8 sequences without turning `+` into a space (for `file://` URIs). */
    fun percentDecodeUtf8(value: String): String {
        if ('%' !in value) return value
        val buf = ByteBufferBuilder(value.length)
        var i = 0
        while (i < value.length) {
            val c = value[i]
            if (c == '%' && i + 2 < value.length) {
                val hi = hexVal(value[i + 1])
                val lo = hexVal(value[i + 2])
                if (hi >= 0 && lo >= 0) {
                    buf.writeByte((hi shl 4) or lo)
                    i += 3
                    continue
                }
            }
            buf.writeBytes(c.toString().encodeToByteArray())
            i++
        }
        return buf.toByteArray().decodeToString()
    }

    private fun hexVal(c: Char): Int = when (c) {
        in '0'..'9' -> c.code - '0'.code
        in 'a'..'f' -> c.code - 'a'.code + 10
        in 'A'..'F' -> c.code - 'A'.code + 10
        else -> -1
    }
}
