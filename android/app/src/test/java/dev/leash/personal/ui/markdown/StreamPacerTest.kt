package dev.leash.personal.ui.markdown

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class StreamPacerTest {
    @Test
    fun pacesSmoothlyAndDrainsWhenStreamEnds() {
        val pacer = StreamPacer(coastCharsPerSec = 100.0, edgeWidth = 10.0)
        pacer.updateTarget(60, live = true, reducedMotion = false)
        assertTrue(pacer.tick(0.0, reducedMotion = false))
        assertTrue(pacer.tick(0.05, reducedMotion = false))
        assertTrue(pacer.shownCount in 1..60)
        assertFalse(pacer.isSettled)

        // End stream and advance until settled
        pacer.updateTarget(60, live = false, reducedMotion = false)
        var t = 0.05
        var steps = 0
        while (!pacer.isSettled && steps < 100) {
            t += 0.05
            pacer.tick(t, reducedMotion = false)
            steps++
        }
        assertTrue(pacer.isSettled)
        assertEquals(60, pacer.shownCount)
        assertEquals(1f, pacer.alphaForChar(59), 1e-4f)
    }

    @Test
    fun reducedMotionSettlesImmediately() {
        val pacer = StreamPacer()
        pacer.updateTarget(120, live = true, reducedMotion = true)
        assertEquals(120, pacer.shownCount)
        pacer.updateTarget(120, live = false, reducedMotion = true)
        assertTrue(pacer.isSettled)
    }

    @Test
    fun streamingParserHoldsIncompleteTableAndEmptyFence() {
        val partialTable = "Intro\n\n| Col A | Col B |"
        val liveBlocks = MarkdownParser.parse(partialTable, streaming = true)
        assertEquals(1, liveBlocks.size)
        assertTrue(liveBlocks[0] is Block.Paragraph)

        val partialFence = "Intro\n\n```kotlin\n"
        val fenceBlocks = MarkdownParser.parse(partialFence, streaming = true)
        assertEquals(1, fenceBlocks.size)
        assertTrue(fenceBlocks[0] is Block.Paragraph)

        val nonEmptyFence = "Intro\n\n```kotlin\nval x = 1"
        val nonEmptyBlocks = MarkdownParser.parse(nonEmptyFence, streaming = true)
        assertEquals(2, nonEmptyBlocks.size)
        assertTrue(nonEmptyBlocks[1] is Block.Code)
    }

    @Test
    fun streamingCachePreservesCompletedPrefixAcrossChunks() {
        val cache = StreamingMarkdownCache()
        val first = cache.parse("First paragraph.\n\nSecond", live = true)
        assertEquals(2, first.size)
        assertEquals(Block.Paragraph("First paragraph."), first[0])

        val second = cache.parse("First paragraph.\n\nSecond paragraph complete.\n\nThird", live = true)
        assertEquals(3, second.size)
        assertEquals(Block.Paragraph("First paragraph."), second[0])
        assertEquals(Block.Paragraph("Second paragraph complete."), second[1])
        assertEquals(Block.Paragraph("Third"), second[2])
    }
}
