package dev.leash.personal.core.voice

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class VoiceAudioHelpersTest {

    @Test
    fun chunkBufferEmitsExactChunksAndDrainsRemainder() {
        val buf = Pcm16ChunkBuffer(chunkBytes = 4)
        assertEquals(0, buf.append(byteArrayOf(1, 2), 2).size)
        val chunks = buf.append(byteArrayOf(3, 4, 5, 6, 7), 5)
        assertEquals(1, chunks.size)
        assertEquals(listOf<Byte>(1, 2, 3, 4), chunks[0].toList())
        assertEquals(listOf<Byte>(5, 6, 7), buf.drainRemainder().toList())
        assertEquals(0, buf.drainRemainder().size)
    }

    @Test
    fun rmsSilenceClampsToFloorAndLoudClampsToOne() {
        val silence = ByteArray(16)
        assertEquals(0.08f, VoiceAudioMath.computePcm16Rms(silence, silence.size), 0.001f)

        val loud = ByteArray(16)
        for (i in 0 until 16 step 2) {
            loud[i] = 0xFF.toByte()
            loud[i + 1] = 0x7F.toByte()
        }
        assertEquals(1.0f, VoiceAudioMath.computePcm16Rms(loud, loud.size), 0.001f)
    }

    @Test
    fun changedIndicesHighlightsOnlyInsertedOrReplacedChars() {
        assertEquals(emptySet<Int>(), VoiceAudioMath.computeChangedIndices("hello", "hello"))
        val changed = VoiceAudioMath.computeChangedIndices("hello wrld", "hello world!")
        assertTrue(7 in changed) // 'o'
        assertTrue(11 in changed) // '!'
        assertTrue(0 !in changed)
    }
}
