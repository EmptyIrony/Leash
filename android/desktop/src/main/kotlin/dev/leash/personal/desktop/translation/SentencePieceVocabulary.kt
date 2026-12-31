package dev.leash.personal.desktop.translation

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.Normalizer

/**
 * A SentencePiece unigram vocabulary (the `.spm` files beside Mozilla's translation models): text to token ids and back. Reads the
 * fields of SentencePiece's ModelProto it needs by hand, so no protobuf and no native library is shipped.
 */
internal class SentencePieceVocabulary private constructor(private val pieces: Array<String>, private val scores: FloatArray, private val kinds: IntArray) {
    private val ids = HashMap<String, Int>(pieces.size * 2)
    private val longest: Int
    private val unknownScore: Float
    val unknown: Int
    val end: Int
    val size: Int get() = pieces.size

    init {
        var max = 1
        var lowest = Float.MAX_VALUE
        for (i in pieces.indices) {
            if (kinds[i] == NORMAL || kinds[i] == USER_DEFINED) {
                ids[pieces[i]] = i
                max = maxOf(max, pieces[i].length)
            }
            if (kinds[i] == NORMAL) lowest = minOf(lowest, scores[i])
        }
        longest = max
        unknownScore = lowest - UNKNOWN_PENALTY
        unknown = kinds.indexOf(UNKNOWN)
        end = pieces.indexOf("</s>")
        require(unknown >= 0 && end >= 0) { "vocabulary without </s> or <unk>" }
    }

    /** The most probable segmentation of [text] (Viterbi over the piece scores), without the closing [end]. */
    fun encode(text: String): IntArray {
        val clean = Normalizer.normalize(text, Normalizer.Form.NFKC).filterNot { it.isISOControl() && !it.isWhitespace() }.trim().replace(SPACES, " ")
        if (clean.isEmpty()) return IntArray(0)
        val s = SPACE + clean.replace(' ', SPACE)
        val best = FloatArray(s.length + 1) { Float.NEGATIVE_INFINITY }
        val from = IntArray(s.length + 1)
        val token = IntArray(s.length + 1)
        best[0] = 0f
        var i = 0
        while (i < s.length) {
            val step = if (s[i].isHighSurrogate() && i + 1 < s.length) 2 else 1
            var single = false
            for (n in 1..minOf(longest, s.length - i)) {
                val id = ids[s.substring(i, i + n)] ?: continue
                if (n == step) single = true
                offer(best, from, token, i, i + n, id, if (kinds[id] == USER_DEFINED) 0f else scores[id])
            }
            if (!single) offer(best, from, token, i, i + step, unknown, unknownScore)
            i += step
        }
        val out = ArrayList<Int>()
        var at = s.length
        while (at > 0) {
            // one <unk> for a run of unknown characters, as SentencePiece does
            if (token[at] != unknown || out.lastOrNull() != unknown) out += token[at]
            at = from[at]
        }
        return IntArray(out.size) { out[out.size - 1 - it] }
    }

    private fun offer(best: FloatArray, from: IntArray, token: IntArray, start: Int, stop: Int, id: Int, score: Float) {
        if (best[start] + score > best[stop]) {
            best[stop] = best[start] + score
            from[stop] = start
            token[stop] = id
        }
    }

    fun startsWord(id: Int): Boolean = pieces[id].startsWith(SPACE)

    fun decode(tokens: List<Int>): String {
        val out = StringBuilder()
        for (id in tokens) if (kinds[id] == NORMAL || kinds[id] == USER_DEFINED) out.append(pieces[id])
        return out.toString().replace(SPACE, ' ').trim()
    }

    companion object {
        private const val SPACE = '\u2581'
        private const val NORMAL = 1
        private const val UNKNOWN = 2
        private const val USER_DEFINED = 4
        private const val UNKNOWN_PENALTY = 10f
        private val SPACES = Regex("""\s+""")

        fun read(bytes: ByteArray): SentencePieceVocabulary {
            val pieces = ArrayList<String>()
            val scores = ArrayList<Float>()
            val kinds = ArrayList<Int>()
            fields(ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)) { field, value ->
                if (field == 1 && value is ByteBuffer) {
                    var piece = ""
                    var score = 0f
                    var kind = NORMAL
                    fields(value) { f, v ->
                        when {
                            f == 1 && v is ByteBuffer -> piece = Charsets.UTF_8.decode(v).toString()
                            f == 2 && v is Float -> score = v
                            f == 3 && v is Long -> kind = v.toInt()
                        }
                    }
                    pieces += piece
                    scores += score
                    kinds += kind
                } else if (field == 2 && value is ByteBuffer) {
                    fields(value) { f, v -> require(f != 3 || v == 1L) { "not a unigram vocabulary" } }
                }
            }
            return SentencePieceVocabulary(pieces.toTypedArray(), scores.toFloatArray(), kinds.toIntArray())
        }

        /** Walks one protobuf message: varints as Long, 32-bit values as Float, nested messages and strings as their own buffer. */
        private fun fields(buf: ByteBuffer, onField: (Int, Any) -> Unit) {
            while (buf.hasRemaining()) {
                val tag = varint(buf).toInt()
                val value: Any = when (tag and 7) {
                    0 -> varint(buf)
                    1 -> buf.long
                    2 -> {
                        val n = varint(buf).toInt()
                        val part = buf.slice(buf.position(), n).order(ByteOrder.LITTLE_ENDIAN)
                        buf.position(buf.position() + n)
                        part
                    }
                    5 -> buf.float
                    else -> error("unexpected protobuf wire type ${tag and 7}")
                }
                onField(tag ushr 3, value)
            }
        }

        private fun varint(buf: ByteBuffer): Long {
            var out = 0L
            var shift = 0
            while (true) {
                val b = buf.get().toInt()
                out = out or ((b and 0x7F).toLong() shl shift)
                if (b >= 0) return out
                shift += 7
            }
        }
    }
}
