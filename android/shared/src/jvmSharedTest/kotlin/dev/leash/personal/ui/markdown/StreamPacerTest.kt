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
        assertEquals(0f, pacer.tintWeightForChar(59), 1e-4f)
    }

    @Test
    fun pauseWhileLiveSettlesWithinTargetWindowAndStopsTicking() {
        val pacer = StreamPacer(coastCharsPerSec = 100.0, edgeWidth = 10.0)
        pacer.updateTarget(40, live = true, reducedMotion = false)

        var t = 0.0
        val dt = 1.0 / 60.0
        assertTrue(pacer.tick(t, reducedMotion = false))
        var shownAt = -1.0
        var steps = 0
        var keepGoing = true
        while (keepGoing && steps < 120) {
            t += dt
            keepGoing = pacer.tick(t, reducedMotion = false)
            if (shownAt < 0.0 && pacer.shownCount == 40) shownAt = t
            steps++
        }

        assertTrue("expected all 40 chars to appear", shownAt >= 0.0)
        assertFalse("frame loop should stop once paused live text settles", keepGoing)
        assertTrue("pacer should settle while still live", pacer.isSettled)
        assertTrue("soft edge should settle within ~0.35s after last char is shown (took ${t - shownAt}s)", t - shownAt <= 0.35)
        for (i in 0 until 40) {
            assertEquals("char $i alpha", 1f, pacer.alphaForChar(i), 1e-4f)
            assertEquals("char $i tint", 0f, pacer.tintWeightForChar(i), 1e-4f)
        }
        assertFalse("further ticks while idle should stay stopped", pacer.tick(t + dt, reducedMotion = false))
    }

    @Test
    fun resumeAfterPauseRevealsNewSuffixWithoutDimmingSettledPrefix() {
        val pacer = StreamPacer(coastCharsPerSec = 100.0, edgeWidth = 10.0)
        pacer.updateTarget(40, live = true, reducedMotion = false)

        var t = 0.0
        val dt = 1.0 / 60.0
        pacer.tick(t, reducedMotion = false)
        repeat(90) {
            t += dt
            if (!pacer.tick(t, reducedMotion = false)) return@repeat
        }
        assertTrue(pacer.isSettled)
        assertEquals(40, pacer.shownCount)

        // New text arrives after a 2s pause in the same live message.
        t += 2.0
        pacer.updateTarget(75, live = true, reducedMotion = false)
        assertFalse(pacer.isSettled)
        assertEquals("resuming must not jump ahead", 40, pacer.shownCount)

        // Prime first frame after idle, then advance ~5 frames (~83ms).
        assertTrue(pacer.tick(t, reducedMotion = false))
        repeat(5) {
            t += dt
            assertTrue(pacer.tick(t, reducedMotion = false))
            for (i in 0 until 40) {
                assertEquals("settled prefix char $i must not dim again", 1f, pacer.alphaForChar(i), 1e-4f)
                assertEquals("settled prefix char $i must not tint again", 0f, pacer.tintWeightForChar(i), 1e-4f)
            }
        }
        assertTrue("suffix should reveal incrementally (got ${pacer.shownCount})", pacer.shownCount in 41..74)
        val tip = pacer.shownCount - 1
        assertTrue("newly revealed tip should have soft edge", pacer.alphaForChar(tip) < 1f || pacer.tintWeightForChar(tip) > 0f)

        // Advance until the second burst also settles.
        var settled = false
        repeat(90) {
            t += dt
            if (!pacer.tick(t, reducedMotion = false)) {
                settled = true
                return@repeat
            }
        }
        assertTrue(settled)
        assertTrue(pacer.isSettled)
        assertEquals(75, pacer.shownCount)
        assertEquals(1f, pacer.alphaForChar(74), 1e-4f)
        assertEquals(0f, pacer.tintWeightForChar(74), 1e-4f)
    }

    @Test
    fun shortPauseBetweenBurstsDoesNotFlickerOrRegressAlpha() {
        val pacer = StreamPacer(coastCharsPerSec = 100.0, edgeWidth = 10.0)
        pacer.updateTarget(30, live = true, reducedMotion = false)

        var t = 0.0
        val dt = 1.0 / 60.0
        pacer.tick(t, reducedMotion = false)
        while (pacer.shownCount < 30) {
            t += dt
            pacer.tick(t, reducedMotion = false)
        }
        // Short 67ms gap (4 frames): partially settled, not finished yet.
        repeat(4) {
            t += dt
            pacer.tick(t, reducedMotion = false)
        }
        val prevAlpha = FloatArray(30) { pacer.alphaForChar(it) }
        val prevTint = FloatArray(30) { pacer.tintWeightForChar(it) }
        assertTrue("last char should still be mid-fade during short gap", prevAlpha[29] in 0.05f..0.99f)

        // Burst 2 arrives mid-fade.
        pacer.updateTarget(60, live = true, reducedMotion = false)
        assertEquals(30, pacer.shownCount)

        repeat(20) {
            t += dt
            pacer.tick(t, reducedMotion = false)
            for (i in 0 until 30) {
                val a = pacer.alphaForChar(i)
                val w = pacer.tintWeightForChar(i)
                assertTrue("char $i alpha regressed from ${prevAlpha[i]} to $a", a + 1e-5f >= prevAlpha[i])
                assertTrue("char $i tint jumped from ${prevTint[i]} to $w", w - 1e-5f <= prevTint[i])
                prevAlpha[i] = a
                prevTint[i] = w
            }
        }
        assertTrue(pacer.shownCount > 30)
    }

    @Test
    fun reattachSeedSettledWhileLiveIsIdleUntilNewTextArrives() {
        val pacer = StreamPacer(coastCharsPerSec = 100.0, edgeWidth = 10.0)
        pacer.seedSettled(120, live = true)
        assertTrue(pacer.isSettled)
        assertEquals(120, pacer.shownCount)
        assertEquals(1f, pacer.alphaForChar(119), 1e-4f)
        assertEquals(0f, pacer.tintWeightForChar(119), 1e-4f)
        assertFalse(pacer.tick(0.0, reducedMotion = false))

        pacer.updateTarget(150, live = true, reducedMotion = false)
        assertFalse(pacer.isSettled)
        assertEquals(120, pacer.shownCount)
        assertTrue(pacer.tick(1.0, reducedMotion = false))
        assertTrue(pacer.tick(1.05, reducedMotion = false))
        assertTrue(pacer.shownCount in 121..149)
        assertEquals(1f, pacer.alphaForChar(119), 1e-4f)
        assertEquals(0f, pacer.tintWeightForChar(119), 1e-4f)
    }

    @Test
    fun shrinkingTextTrimsEdgeAndResumesCleanly() {
        val pacer = StreamPacer(coastCharsPerSec = 100.0, edgeWidth = 10.0)
        pacer.seedSettled(50, live = true)
        pacer.updateTarget(30, live = true, reducedMotion = false)
        assertEquals(30, pacer.shownCount)
        assertTrue(pacer.isSettled)
        assertEquals(1f, pacer.alphaForChar(29), 1e-4f)

        pacer.updateTarget(45, live = true, reducedMotion = false)
        assertFalse(pacer.isSettled)
        assertEquals(30, pacer.shownCount)
        var t = 0.0
        pacer.tick(t, reducedMotion = false)
        t += 0.05
        pacer.tick(t, reducedMotion = false)
        assertTrue(pacer.shownCount in 31..44)
        assertEquals(1f, pacer.alphaForChar(29), 1e-4f)
    }

    @Test
    fun entranceAnimatesFromZeroAndSettles() {
        val pacer = StreamPacer(coastCharsPerSec = 100.0, edgeWidth = 10.0)
        pacer.startEntrance(40)
        assertEquals(0, pacer.shownCount)
        assertFalse(pacer.isSettled)

        var t = 0.0
        val dt = 1.0 / 60.0
        assertTrue(pacer.tick(t, reducedMotion = false))
        t += dt
        assertTrue(pacer.tick(t, reducedMotion = false))
        assertTrue(pacer.shownCount in 1..39)

        var keepGoing = true
        var steps = 0
        while (keepGoing && steps < 120) {
            t += dt
            keepGoing = pacer.tick(t, reducedMotion = false)
            steps++
        }
        assertFalse(keepGoing)
        assertTrue(pacer.isSettled)
        assertEquals(40, pacer.shownCount)
        assertEquals(1f, pacer.alphaForChar(39), 1e-4f)
        assertEquals(0f, pacer.tintWeightForChar(39), 1e-4f)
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
