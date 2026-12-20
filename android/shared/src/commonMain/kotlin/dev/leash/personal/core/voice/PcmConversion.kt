package dev.leash.personal.core.voice

/**
 * Turns a microphone's own PCM format (16-bit, any rate and channel count, either byte order) into the 16 kHz mono
 * little-endian PCM16 dictation streams, for inputs that cannot record 16 kHz mono themselves. Channels are averaged; the
 * rate is converted by linear interpolation, carrying the position and last sample across buffers. Not thread-safe: one
 * per capture.
 */
class Pcm16Converter(
    private val sourceRate: Int,
    private val channels: Int,
    private val bigEndian: Boolean,
) {
    init {
        require(sourceRate > 0 && channels > 0) { "invalid source format" }
    }

    private val step = sourceRate.toDouble() / VoiceAudioConstants.PCM_SAMPLE_RATE
    /** Position of the next output sample, in source frames counted from [previous]. */
    private var position = 0.0
    private var previous: Int? = null

    /** Converts [length] bytes of whole source frames; a trailing partial frame is dropped. */
    fun convert(bytes: ByteArray, length: Int): ByteArray {
        val frameBytes = 2 * channels
        val frames = length / frameBytes
        if (frames == 0) return ByteArray(0)
        val mono = IntArray(frames) { f ->
            var sum = 0
            for (ch in 0 until channels) sum += sample(bytes, f * frameBytes + ch * 2)
            sum / channels
        }
        if (sourceRate == VoiceAudioConstants.PCM_SAMPLE_RATE) return encode(mono, mono.size)

        // v[0] is the previous buffer's last frame (this one's first at the start), v[k + 1] is frame k, so the
        // interpolation runs across buffer boundaries
        val first = previous ?: mono[0]
        fun v(i: Int): Int = if (i == 0) first else mono[i - 1]
        val out = IntArray((frames / step).toInt() + 2)
        var n = 0
        var pos = position
        while (pos < frames) {
            val i = pos.toInt()
            val frac = pos - i
            val a = v(i)
            val b = v(i + 1)
            out[n++] = (a + (b - a) * frac).toInt()
            pos += step
        }
        position = pos - frames
        previous = mono[frames - 1]
        return encode(out, n)
    }

    private fun sample(bytes: ByteArray, at: Int): Int {
        val (lo, hi) = if (bigEndian) bytes[at + 1] to bytes[at] else bytes[at] to bytes[at + 1]
        return (hi.toInt() shl 8) or (lo.toInt() and 0xFF)
    }

    private fun encode(samples: IntArray, count: Int): ByteArray {
        val out = ByteArray(count * 2)
        for (k in 0 until count) {
            val s = samples[k].coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
            out[2 * k] = (s and 0xFF).toByte()
            out[2 * k + 1] = (s shr 8).toByte()
        }
        return out
    }
}
