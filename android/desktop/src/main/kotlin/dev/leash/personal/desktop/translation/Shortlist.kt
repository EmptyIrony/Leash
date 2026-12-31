package dev.leash.personal.desktop.translation

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Which target tokens a sentence can need (the model's `lex` file): the most frequent ones and the likely ones of each source token. */
internal class Shortlist private constructor(private val frequent: Int, private val offsets: IntArray, private val tokens: IntArray) {
    /** Sorted, without duplicates. */
    fun candidates(source: IntArray, vocabulary: Int): IntArray {
        val chosen = BooleanArray(vocabulary)
        chosen.fill(true, 0, minOf(frequent, vocabulary))
        for (s in source) for (i in offsets[s] until offsets[s + 1]) chosen[tokens[i]] = true
        return chosen.indices.filter { chosen[it] }.toIntArray()
    }

    companion object {
        private val MAGIC = 0xF11A48D5013417F5uL.toLong()

        fun read(bytes: ByteArray): Shortlist {
            val buf = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
            require(buf.long == MAGIC) { "not a binary shortlist" }
            buf.long // Marian's own checksum; the download was checked by its SHA-256
            val frequent = buf.long.toInt()
            buf.long // the most tokens one source token brings
            val offsets = IntArray(buf.long.toInt())
            val tokens = IntArray(buf.long.toInt())
            for (i in offsets.indices) offsets[i] = buf.long.toInt()
            for (i in tokens.indices) tokens[i] = buf.int
            return Shortlist(frequent, offsets, tokens)
        }
    }
}
