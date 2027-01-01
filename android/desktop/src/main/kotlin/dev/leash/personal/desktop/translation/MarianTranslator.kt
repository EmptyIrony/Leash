package dev.leash.personal.desktop.translation

import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.sqrt
import kotlin.math.cos
import kotlin.math.sin

/**
 * Translates one sentence with a [MarianModel], greedily, as Firefox does: the encoder reads the sentence once, the decoder writes one
 * token at a time. Plain float loops over rows, which the JVM turns into vector instructions. Not for use by two threads at once.
 */
internal class MarianTranslator(private val model: MarianModel, private val shortlist: Shortlist) {
    private val width = model.width
    private val headWidth = width / model.heads
    private val attentionScale = 1f / sqrt(headWidth.toFloat())
    private val embeddingScale = sqrt(width.toFloat())

    /** Keys and values of an attention, per head: keys turned (`[head][column * length + position]`), values by position. */
    private class Memory(val length: Int, val keys: FloatArray, val values: FloatArray)

    /**
     * The tokens for [source] (which ends with [end]), without the closing one. [unknown] is never written. [checkpoint] runs before
     * every token and may throw to give up.
     */
    fun translate(source: IntArray, end: Int, unknown: Int, checkpoint: () -> Unit): List<Int> {
        val encoded = encode(source, checkpoint)
        val memories = model.decoder.map { memory(it.context, encoded, source.size) }
        val candidates = shortlist.candidates(source, model.outputBias.size).filter { it != unknown }.toIntArray()
        val logits = Affine(
            Matrix(width, candidates.size, FloatArray(width * candidates.size).also { out ->
                for (i in 0 until width) for (c in candidates.indices) out[i * candidates.size + c] = model.target.value(candidates[c], i)
            }),
            FloatArray(candidates.size) { model.outputBias[candidates[it]] },
        )
        val scores = FloatArray(candidates.size)
        val cells = model.decoder.map { FloatArray(width) }
        val written = ArrayList<Int>()
        val limit = source.size * MAX_LENGTH_FACTOR
        while (written.size < limit) {
            checkpoint()
            var x = FloatArray(width) // nothing written yet: the first step sees no word, only its position
            written.lastOrNull()?.let { model.target.copyInto(it, x, 0, embeddingScale) }
            addPosition(x, 0, written.size)
            for ((i, layer) in model.decoder.withIndex()) {
                x = ssru(layer, cells[i], x)
                x = attend(layer.context, memories[i], x, 1)
                x = feedForward(layer.ffn, x, 1)
            }
            affine(logits, x, 1, scores)
            var best = 0
            for (c in 1 until scores.size) if (scores[c] > scores[best]) best = c
            if (candidates[best] == end) break
            written += candidates[best]
        }
        return written
    }

    private fun encode(source: IntArray, checkpoint: () -> Unit): FloatArray {
        var x = FloatArray(source.size * width)
        for (i in source.indices) {
            model.source.copyInto(source[i], x, i * width, embeddingScale)
            addPosition(x, i * width, i)
        }
        for (layer in model.encoder) {
            checkpoint()
            x = attend(layer.self, memory(layer.self, x, source.size), x, source.size)
            x = feedForward(layer.ffn, x, source.size)
        }
        return x
    }

    private fun addPosition(x: FloatArray, offset: Int, position: Int) {
        val half = width / 2
        val step = ln(10_000f) / (half - 1f)
        for (i in 0 until half) {
            val angle = position * exp(-i * step)
            x[offset + i] += sin(angle)
            x[offset + half + i] += cos(angle)
        }
    }

    /** Simpler simple recurrent unit: the cell keeps a share of itself and takes the rest from the input. */
    private fun ssru(layer: DecoderLayer, cell: FloatArray, x: FloatArray): FloatArray {
        val input = affine(layer.input, x, 1)
        val forget = affine(layer.forget, x, 1)
        val out = FloatArray(width)
        for (i in 0 until width) {
            val keep = 1f / (1f + exp(-forget[i]))
            cell[i] = keep * cell[i] + (1f - keep) * input[i]
            out[i] = maxOf(0f, cell[i])
        }
        return addAndNormalize(out, x, layer.rnnNorm, 1)
    }

    private fun memory(layer: Attention, x: FloatArray, length: Int): Memory {
        val keys = affine(layer.key, x, length)
        val turned = FloatArray(keys.size)
        for (p in 0 until length) for (c in 0 until width) turned[c * length + p] = keys[p * width + c]
        return Memory(length, turned, affine(layer.value, x, length))
    }

    private fun attend(layer: Attention, memory: Memory, x: FloatArray, count: Int): FloatArray {
        val queries = affine(layer.query, x, count)
        val mixed = FloatArray(count * width)
        val weights = FloatArray(memory.length)
        for (q in 0 until count) {
            for (head in 0 until model.heads) {
                val first = head * headWidth
                weights.fill(0f)
                for (c in first until first + headWidth) addScaled(weights, 0, memory.keys, c * memory.length, queries[q * width + c] * attentionScale, memory.length)
                softmax(weights)
                for (p in weights.indices) addScaled(mixed, q * width + first, memory.values, p * width + first, weights[p], headWidth)
            }
        }
        return addAndNormalize(affine(layer.out, mixed, count), x, layer.norm, count)
    }

    private fun softmax(x: FloatArray) {
        var max = x[0]
        for (v in x) if (v > max) max = v
        var sum = 0f
        for (i in x.indices) {
            x[i] = exp(x[i] - max)
            sum += x[i]
        }
        for (i in x.indices) x[i] /= sum
    }

    private fun feedForward(layer: FeedForward, x: FloatArray, count: Int): FloatArray {
        val wide = affine(layer.widen, x, count)
        for (i in wide.indices) if (wide[i] < 0f) wide[i] = 0f
        return addAndNormalize(affine(layer.narrow, wide, count), x, layer.norm, count)
    }

    private fun addAndNormalize(x: FloatArray, residual: FloatArray, norm: LayerNorm, count: Int): FloatArray {
        for (row in 0 until count) {
            val at = row * width
            var sum = 0f
            for (i in at until at + width) {
                x[i] += residual[i]
                sum += x[i]
            }
            val mean = sum / width
            var squares = 0f
            for (i in at until at + width) squares += (x[i] - mean) * (x[i] - mean)
            val factor = 1f / sqrt(squares / width + EPSILON)
            for (i in 0 until width) x[at + i] = norm.scale[i] * ((x[at + i] - mean) * factor) + norm.bias[i]
        }
        return x
    }

    private fun affine(layer: Affine, x: FloatArray, count: Int, out: FloatArray = FloatArray(count * layer.weights.outputs)): FloatArray {
        val w = layer.weights
        for (row in 0 until count) {
            val to = row * w.outputs
            val from = row * w.inputs
            if (layer.bias != null) layer.bias.copyInto(out, to) else out.fill(0f, to, to + w.outputs)
            var i = 0
            while (i + 4 <= w.inputs) {
                addScaled4(out, to, w.values, i * w.outputs, w.outputs, x[from + i], x[from + i + 1], x[from + i + 2], x[from + i + 3])
                i += 4
            }
            while (i < w.inputs) {
                addScaled(out, to, w.values, i * w.outputs, x[from + i], w.outputs)
                i++
            }
        }
        return out
    }

    private companion object {
        const val EPSILON = 1e-6f
        const val MAX_LENGTH_FACTOR = 2

        // Kept as small methods of their own: that is the shape of loop the JVM's compiler vectorizes.

        @JvmStatic
        fun addScaled(out: FloatArray, to: Int, values: FloatArray, from: Int, factor: Float, count: Int) {
            for (i in 0 until count) out[to + i] += factor * values[from + i]
        }

        /** Four rows at a time, so that the sums are read and written once for four factors. */
        @JvmStatic
        fun addScaled4(out: FloatArray, to: Int, values: FloatArray, from: Int, count: Int, a: Float, b: Float, c: Float, d: Float) {
            if (a == 0f && b == 0f && c == 0f && d == 0f) return // common after the feed-forward layer's cut at zero
            val second = from + count
            val third = second + count
            val fourth = third + count
            for (i in 0 until count) out[to + i] += a * values[from + i] + b * values[second + i] + c * values[third + i] + d * values[fourth + i]
        }
    }
}
