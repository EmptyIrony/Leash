package dev.leash.personal.desktop.translation

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** A weight matrix as rows of inputs: `values[input * outputs + output]`. */
internal class Matrix(val inputs: Int, val outputs: Int, val values: FloatArray)

/** An affine layer: its weights and, where the model has one, its bias. */
internal class Affine(val weights: Matrix, val bias: FloatArray?)

internal class LayerNorm(val scale: FloatArray, val bias: FloatArray)

internal class Attention(val query: Affine, val key: Affine, val value: Affine, val out: Affine, val norm: LayerNorm)

internal class FeedForward(val widen: Affine, val narrow: Affine, val norm: LayerNorm)

internal class EncoderLayer(val self: Attention, val ffn: FeedForward)

/** SSRU cell ([input], [forget]), attention over the source, feed-forward. */
internal class DecoderLayer(val input: Affine, val forget: Affine, val rnnNorm: LayerNorm, val context: Attention, val ffn: FeedForward)

/** One row per token, kept in the model's 8 bits: only the rows a sentence needs are turned into floats. */
internal class Embedding(val width: Int, private val values: ByteArray, private val scale: Float) {
    fun value(token: Int, column: Int): Float = values[token * width + column] * scale

    fun copyInto(token: Int, out: FloatArray, offset: Int, factor: Float) {
        val f = scale * factor
        val base = token * width
        for (i in 0 until width) out[offset + i] = values[base + i] * f
    }
}

/**
 * The weights of one of Mozilla's Firefox Translations models: Marian's binary format (version 1) with 8-bit matrices, a transformer
 * encoder and an SSRU decoder. Matrices are stored turned (one row per output) and divided by a factor that follows their values.
 */
internal class MarianModel(
    val width: Int,
    val heads: Int,
    val source: Embedding,
    val target: Embedding,
    val outputBias: FloatArray,
    val encoder: List<EncoderLayer>,
    val decoder: List<DecoderLayer>,
) {
    companion object {
        fun read(bytes: ByteArray): MarianModel = MarianReader(ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)).model()
    }
}

private class MarianReader(private val buf: ByteBuffer) {
    private class Item(val type: Long, val shape: IntArray, val offset: Int, val length: Int)

    private val items = HashMap<String, Item>()

    init {
        require(buf.long == 1L) { "unknown Marian file version" }
        val count = buf.long.toInt()
        val headers = Array(count) { LongArray(4) { buf.long } } // name length, type, dimensions, data length
        val names = headers.map { h -> text(h[0].toInt()) }
        val shapes = headers.map { h -> IntArray(h[2].toInt()) { buf.int } }
        var at = buf.long.toInt().let { padding -> buf.position() + padding }
        for (i in 0 until count) {
            items[names[i]] = Item(headers[i][1], shapes[i], at, headers[i][3].toInt())
            at += headers[i][3].toInt()
        }
    }

    private fun text(length: Int) = ByteArray(length).also { buf.get(it) }.decodeToString().substringBefore(Char(0))

    private fun item(name: String) = requireNotNull(items[name]) { "the model has no $name" }

    private fun vector(name: String): FloatArray {
        val it = item(name)
        require(it.type == FLOAT32) { "$name is not float32" }
        return FloatArray(it.shape.fold(1, Int::times)) { i -> buf.getFloat(it.offset + i * 4) }
    }

    private fun bytes(name: String): Item = item(name).also { require(it.type == INT8 && it.shape.size == 2) { "$name is not an 8-bit matrix" } }

    private fun matrix(name: String): Matrix {
        val it = bytes(name)
        val (inputs, outputs) = it.shape
        val scale = 1f / buf.getFloat(it.offset + inputs * outputs)
        val out = FloatArray(inputs * outputs)
        for (o in 0 until outputs) {
            val row = it.offset + o * inputs
            for (i in 0 until inputs) out[i * outputs + o] = buf.get(row + i) * scale
        }
        return Matrix(inputs, outputs, out)
    }

    private fun embedding(name: String): Embedding {
        val it = bytes(name)
        val n = it.shape[0] * it.shape[1]
        return Embedding(it.shape[1], ByteArray(n).also { b -> buf.get(it.offset, b) }, 1f / buf.getFloat(it.offset + n))
    }

    private fun affine(weights: String, bias: String?) = Affine(matrix(weights), bias?.let(::vector))

    private fun norm(prefix: String) = LayerNorm(vector(prefix + "_ln_scale"), vector(prefix + "_ln_bias"))

    private fun attention(p: String) =
        Attention(affine(p + "_Wq", p + "_bq"), affine(p + "_Wk", p + "_bk"), affine(p + "_Wv", p + "_bv"), affine(p + "_Wo", p + "_bo"), norm(p + "_Wo"))

    private fun feedForward(p: String) = FeedForward(affine(p + "_W1", p + "_b1"), affine(p + "_W2", p + "_b2"), norm(p + "_ffn"))

    /** The model's own settings: the plain `key: value` lines of the YAML it carries. */
    private fun config(): Map<String, String> {
        val it = item("special:model.yml")
        buf.position(it.offset)
        return text(it.length).lines().filter { line -> ": " in line && !line.startsWith(" ") }
            .associate { line -> line.substringBefore(": ") to line.substringAfter(": ").trim('"', ' ') }
    }

    fun model(): MarianModel {
        val config = config()
        for ((key, wanted) in EXPECTED) require(config[key] == wanted) { "model setting $key is ${config[key]}, not $wanted" }
        val shared = "Wemb" in items
        val source = embedding(if (shared) "Wemb" else "encoder_Wemb")
        return MarianModel(
            width = config.getValue("dim-emb").toInt(),
            heads = config.getValue("transformer-heads").toInt(),
            source = source,
            target = if (shared) source else embedding("decoder_Wemb"),
            outputBias = vector("decoder_ff_logit_out_b"),
            encoder = List(config.getValue("enc-depth").toInt()) { i ->
                val p = "encoder_l${i + 1}"
                EncoderLayer(attention(p + "_self"), feedForward(p + "_ffn"))
            },
            decoder = List(config.getValue("dec-depth").toInt()) { i ->
                val p = "decoder_l${i + 1}"
                DecoderLayer(affine(p + "_rnn_W", null), affine(p + "_rnn_Wf", p + "_rnn_bf"), norm(p + "_rnn_ffn"), attention(p + "_context"), feedForward(p + "_ffn"))
            },
        )
    }

    private companion object {
        const val INT8 = 0x4101L
        const val FLOAT32 = 0x404L

        /** What [MarianTranslator] computes; a model that says otherwise is refused instead of translated wrongly. */
        val EXPECTED = mapOf(
            "type" to "transformer",
            "dec-cell" to "ssru",
            "transformer-decoder-autoreg" to "rnn",
            "transformer-preprocess" to "",
            "transformer-postprocess" to "dan",
            "transformer-postprocess-top" to "",
            "transformer-ffn-activation" to "relu",
            "transformer-ffn-depth" to "2",
            "transformer-train-position-embeddings" to "false",
            "layer-normalization" to "false",
        )
    }
}
