package dev.leash.personal.core.voice

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class Pcm16ConverterTest {
    private fun pcm(vararg samples: Int, bigEndian: Boolean = false): ByteArray {
        val out = ByteArray(samples.size * 2)
        samples.forEachIndexed { i, s ->
            val lo = (s and 0xFF).toByte()
            val hi = (s shr 8).toByte()
            out[2 * i] = if (bigEndian) hi else lo
            out[2 * i + 1] = if (bigEndian) lo else hi
        }
        return out
    }

    private fun samples(bytes: ByteArray): List<Int> = (0 until bytes.size / 2).map { (bytes[2 * it + 1].toInt() shl 8) or (bytes[2 * it].toInt() and 0xFF) }

    @Test fun sixteenKilohertzMonoPassesThrough() {
        val input = pcm(1, -2, 300, -32768, 32767)
        assertArrayEquals(input, Pcm16Converter(16_000, 1, bigEndian = false).convert(input, input.size))
    }

    @Test fun channelsAreAveragedAndBigEndianRead() {
        val input = pcm(100, 300, -50, -150, bigEndian = true)
        assertEquals(listOf(200, -100), samples(Pcm16Converter(16_000, 2, bigEndian = true).convert(input, input.size)))
    }

    @Test fun fortyEightKilohertzStereoBecomesAThirdAsLong() {
        val conv = Pcm16Converter(48_000, 2, bigEndian = false)
        var total = 0
        repeat(10) {
            val frames = IntArray(4800 * 2) { 1234 }
            val out = samples(conv.convert(pcm(*frames), frames.size * 2))
            assertTrue(out.all { it == 1234 })
            total += out.size
        }
        // 10 x 100 ms at 48 kHz is one second: 16 000 samples, give or take the boundary sample
        assertTrue("got $total", total in 15_999..16_001)
    }

    @Test fun aRampStaysARampAcrossBuffers() {
        val conv = Pcm16Converter(44_100, 1, bigEndian = false)
        val ramp = IntArray(4410) { it }
        val out = samples(conv.convert(pcm(*ramp.copyOfRange(0, 2205)), 4410)) + samples(conv.convert(pcm(*ramp.copyOfRange(2205, 4410)), 4410))
        assertTrue(out.zipWithNext().all { (a, b) -> b >= a })
        assertTrue("got ${out.size}", out.size in 1599..1601)
    }
}
