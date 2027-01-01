package dev.leash.personal.desktop.translation

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

/** The model's side files, built by hand: SentencePiece vocabularies and shortlists. And the Chinese punctuation. */
class TextPiecesTest {
    private fun field(number: Int, bytes: ByteArray) = byteArrayOf((number shl 3 or 2).toByte(), bytes.size.toByte()) + bytes

    private fun piece(text: String, score: Float, kind: Int): ByteArray {
        val number = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putFloat(score).array()
        return field(1, field(1, text.toByteArray()) + byteArrayOf(0x15) + number + byteArrayOf(0x18, kind.toByte()))
    }

    private val vocabulary = SentencePieceVocabulary.read(
        piece("</s>", 0f, 3) + piece("<unk>", 0f, 2) + piece("▁the", -2f, 1) + piece("▁th", -3f, 1) + piece("e", -3f, 1) +
            piece("▁", -4f, 1) + piece("re", -2.5f, 1) + piece("r", -5f, 1) + piece("中", -5f, 1),
    )

    @Test fun takesTheMostProbablePieces() {
        assertEquals(0, vocabulary.end)
        assertEquals(1, vocabulary.unknown)
        assertArrayEquals(intArrayOf(2), vocabulary.encode("the"))
        assertArrayEquals(intArrayOf(2, 6, 2), vocabulary.encode("  there \n the "))
        assertArrayEquals(intArrayOf(), vocabulary.encode("  "))
    }

    @Test fun unknownCharactersBecomeOneUnknownToken() {
        assertArrayEquals(intArrayOf(2, 5, 1, 4), vocabulary.encode("the 😀xe"))
    }

    @Test fun decodesWithoutControlTokens() {
        assertEquals("the re中", vocabulary.decode(listOf(2, 5, 6, 1, 8, 0)))
    }

    @Test fun shortlistsJoinFrequentAndLikelyTokens() {
        val buf = ByteBuffer.allocate(6 * 8 + 4 * 8 + 4 * 4).order(ByteOrder.LITTLE_ENDIAN)
        buf.putLong(0xF11A48D5013417F5uL.toLong()).putLong(0).putLong(2).putLong(2).putLong(4).putLong(4)
        longArrayOf(0, 2, 2, 4).forEach(buf::putLong)
        intArrayOf(5, 7, 1, 7).forEach(buf::putInt)
        val shortlist = Shortlist.read(buf.array())
        assertArrayEquals(intArrayOf(0, 1, 5, 7), shortlist.candidates(intArrayOf(0, 0), 9))
        assertArrayEquals(intArrayOf(0, 1), shortlist.candidates(intArrayOf(1), 9))
        assertArrayEquals(intArrayOf(0, 1, 7), shortlist.candidates(intArrayOf(2), 9))
        assertThrows(IllegalArgumentException::class.java) { Shortlist.read(ByteArray(64)) }
    }

    @Test fun marksBesideChineseAreWide() {
        assertEquals("当新对话到来时，侧边栏会闪烁；列表会重建。", ChinesePunctuation.widen("当新对话到来时,侧边栏会闪烁; 列表会重建。"))
        assertEquals("由于LEASHCODE0TOKEN提前返回，回调（空的）不会触发！", ChinesePunctuation.widen("由于LEASHCODE0TOKEN提前返回,回调(空的)不会触发!"))
        assertEquals("读取 a.ts，然后运行 f(x, y)，共 1,000 行：3:00", ChinesePunctuation.widen("读取 a.ts,然后运行 f(x, y),共 1,000 行:3:00"))
    }
}
