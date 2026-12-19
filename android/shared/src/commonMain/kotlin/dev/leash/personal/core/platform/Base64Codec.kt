package dev.leash.personal.core.platform

/**
 * Pure Kotlin standard + MIME Base64 codec.
 * [decodeStrict] decodes directly into the pre-allocated output array without copying the input string into a byte array.
 */
object Base64Codec {
    private const val ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    private val DECODE_TABLE = IntArray(128) { -1 }.apply {
        for (i in ALPHABET.indices) this[ALPHABET[i].code] = i
    }

    fun encode(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""
        val out = CharArray(((bytes.size + 2) / 3) * 4)
        var i = 0
        var o = 0
        while (i + 3 <= bytes.size) {
            val n = ((bytes[i].toInt() and 0xFF) shl 16) or
                ((bytes[i + 1].toInt() and 0xFF) shl 8) or
                (bytes[i + 2].toInt() and 0xFF)
            out[o++] = ALPHABET[(n ushr 18) and 0x3F]
            out[o++] = ALPHABET[(n ushr 12) and 0x3F]
            out[o++] = ALPHABET[(n ushr 6) and 0x3F]
            out[o++] = ALPHABET[n and 0x3F]
            i += 3
        }
        when (bytes.size - i) {
            1 -> {
                val n = (bytes[i].toInt() and 0xFF) shl 16
                out[o++] = ALPHABET[(n ushr 18) and 0x3F]
                out[o++] = ALPHABET[(n ushr 12) and 0x3F]
                out[o++] = '='
                out[o] = '='
            }
            2 -> {
                val n = ((bytes[i].toInt() and 0xFF) shl 16) or ((bytes[i + 1].toInt() and 0xFF) shl 8)
                out[o++] = ALPHABET[(n ushr 18) and 0x3F]
                out[o++] = ALPHABET[(n ushr 12) and 0x3F]
                out[o++] = ALPHABET[(n ushr 6) and 0x3F]
                out[o] = '='
            }
        }
        return out.concatToString()
    }

    /**
     * Strict standard Base64 decoder: standard alphabet, length multiple of 4, padding only at the end, no whitespace.
     * Throws [IllegalArgumentException] on any malformed character or length.
     */
    fun decodeStrict(s: String): ByteArray {
        val len = s.length
        if (len == 0) return ByteArray(0)
        if (len % 4 != 0) throw IllegalArgumentException("base64 of length $len")
        val pad = if (s.endsWith("==")) 2 else if (s.endsWith("=")) 1 else 0
        val eq = s.indexOf('=')
        if (eq >= 0 && eq < len - pad) throw IllegalArgumentException("base64 padding before the end")
        val out = ByteArray(len / 4 * 3 - pad)
        var i = 0
        var o = 0
        val fullEnd = if (pad > 0) len - 4 else len
        while (i < fullEnd) {
            val a = decodeChar(s[i])
            val b = decodeChar(s[i + 1])
            val c = decodeChar(s[i + 2])
            val d = decodeChar(s[i + 3])
            val n = (a shl 18) or (b shl 12) or (c shl 6) or d
            out[o++] = (n ushr 16).toByte()
            out[o++] = (n ushr 8).toByte()
            out[o++] = n.toByte()
            i += 4
        }
        if (pad == 1) {
            val a = decodeChar(s[i])
            val b = decodeChar(s[i + 1])
            val c = decodeChar(s[i + 2])
            val n = (a shl 18) or (b shl 12) or (c shl 6)
            out[o++] = (n ushr 16).toByte()
            out[o] = (n ushr 8).toByte()
        } else if (pad == 2) {
            val a = decodeChar(s[i])
            val b = decodeChar(s[i + 1])
            val n = (a shl 18) or (b shl 12)
            out[o] = (n ushr 16).toByte()
        }
        return out
    }

    /** Standard Base64 decoding (tolerating unpadded tail like `java.util.Base64.getDecoder`), or null if invalid. */
    fun decodeOrNull(s: String): ByteArray? = runCatching {
        val padded = when (s.length % 4) {
            0 -> s
            2 -> "$s=="
            3 -> "$s="
            else -> return null
        }
        decodeStrict(padded)
    }.getOrNull()

    /** MIME Base64 decoder: ignores non-alphabet characters (line breaks, spaces) like `java.util.Base64.getMimeDecoder`. */
    fun decodeMime(s: String): ByteArray {
        val clean = StringBuilder(s.length)
        for (ch in s) {
            val code = ch.code
            if (ch == '=' || (code < 128 && DECODE_TABLE[code] >= 0)) {
                clean.append(ch)
            }
        }
        val raw = clean.toString()
        val padded = when (raw.length % 4) {
            0 -> raw
            2 -> "$raw=="
            3 -> "$raw="
            else -> throw IllegalArgumentException("invalid MIME base64 length ${raw.length}")
        }
        return decodeStrict(padded)
    }

    private fun decodeChar(ch: Char): Int {
        val code = ch.code
        if (code >= 128) throw IllegalArgumentException("not base64")
        val v = DECODE_TABLE[code]
        if (v < 0) throw IllegalArgumentException("not base64")
        return v
    }
}
