package dev.leash.personal.desktop.chat

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TranscriptPinControllerTest {

    private fun snap(
        totalItems: Int = 200,
        scrolling: Boolean = false,
        nearEnd: Boolean = false,
        atExactEnd: Boolean = false,
        sig: Any = listOf(totalItems, nearEnd, atExactEnd),
    ) = TranscriptSnapshot(
        totalItems = totalItems,
        isScrollInProgress = scrolling,
        nearEnd = nearEnd,
        atExactEnd = atExactEnd,
        layoutSignature = sig,
    )

    @Test
    fun loadingReplacedByManyRowsStaysPinnedAndFollowsEnd() {
        val c = TranscriptPinController(initialPinned = true)
        // Loading row on frame 0
        val a0 = c.onSnapshot(snap(totalItems = 1, nearEnd = true, atExactEnd = true, sig = "loading"))
        assertTrue(a0.pinned)
        assertFalse(a0.pinnedChanged)
        assertFalse(a0.followEnd)

        // History arrives: 200 rows, viewport still at index 0 -> nearEnd=false, no user scroll
        val a1 = c.onSnapshot(snap(totalItems = 200, nearEnd = false, atExactEnd = false, sig = "200-at-top"))
        assertTrue("rows arriving must never unpin", a1.pinned)
        assertFalse(a1.pinnedChanged)
        assertTrue("must follow to end", a1.followEnd)

        // Programmatic jump to end
        c.beginSelfScroll()
        val aDuring = c.onSnapshot(snap(totalItems = 200, scrolling = true, nearEnd = false, atExactEnd = false, sig = "200-mid"))
        assertTrue("self scroll must never unpin", aDuring.pinned)
        assertFalse(aDuring.followEnd)
        c.endSelfScroll()

        val a2 = c.onSnapshot(snap(totalItems = 200, nearEnd = true, atExactEnd = true, sig = "200-at-end"))
        assertTrue(a2.pinned)
        assertFalse(a2.followEnd)
    }

    @Test
    fun rowGrowthWindowResizeAndComposerGrowthNeverUnpin() {
        val c = TranscriptPinController(initialPinned = true)
        c.onSnapshot(snap(totalItems = 50, nearEnd = true, atExactEnd = true, sig = "base"))

        // Row grows by > REPIN_DISTANCE -> nearEnd becomes false without any user scroll
        val grew = c.onSnapshot(snap(totalItems = 50, nearEnd = false, atExactEnd = false, sig = "row-grew"))
        assertTrue(grew.pinned)
        assertTrue(grew.followEnd)

        // Window shrinks / composer grows
        val resized = c.onSnapshot(snap(totalItems = 50, nearEnd = false, atExactEnd = false, sig = "composer-grew"))
        assertTrue(resized.pinned)
        assertTrue(resized.followEnd)

        // Loader row appears at top
        val loader = c.onSnapshot(snap(totalItems = 51, nearEnd = false, atExactEnd = false, sig = "loader-added"))
        assertTrue(loader.pinned)
        assertTrue(loader.followEnd)
    }

    @Test
    fun instantaneousWheelScrollUnpinsEvenWhenIsScrollInProgressIsFalse() {
        val c = TranscriptPinController(initialPinned = true)
        c.onSnapshot(snap(totalItems = 200, nearEnd = true, atExactEnd = true, sig = "end"))

        // Wheel event moved list up synchronously and isScrollInProgress is already false by snapshot time
        val changed = c.onUserScrollMoved(nearEnd = false)
        assertTrue(changed)
        assertFalse(c.pinned)

        val a = c.onSnapshot(snap(totalItems = 200, scrolling = false, nearEnd = false, atExactEnd = false, sig = "scrolled-up"))
        assertFalse(a.pinned)
        assertFalse("must not snap back after user wheel scroll", a.followEnd)

        // Streaming text arrives -> must stay unpinned and must not follow
        val stream = c.onSnapshot(snap(totalItems = 201, scrolling = false, nearEnd = false, atExactEnd = false, sig = "stream-201"))
        assertFalse(stream.pinned)
        assertFalse(stream.followEnd)
    }

    @Test
    fun smallIncrementalUserScrollUpWithinRepinDistanceDoesNotSnapBack() {
        val c = TranscriptPinController(initialPinned = true)
        c.onSnapshot(snap(totalItems = 200, nearEnd = true, atExactEnd = true, sig = "end"))

        // Small touchpad tick: moved 12px up, still within REPIN_DISTANCE (nearEnd=true, atExactEnd=false)
        val changed1 = c.onUserScrollMoved(nearEnd = true)
        assertFalse(changed1)
        val a1 = c.onSnapshot(snap(totalItems = 200, scrolling = false, nearEnd = true, atExactEnd = false, sig = "up-12px"))
        assertTrue(a1.pinned)
        assertFalse("must not snap back against a small upward touchpad tick", a1.followEnd)

        // Second small tick crosses REPIN_DISTANCE
        val changed2 = c.onUserScrollMoved(nearEnd = false)
        assertTrue(changed2)
        val a2 = c.onSnapshot(snap(totalItems = 200, scrolling = false, nearEnd = false, atExactEnd = false, sig = "up-60px"))
        assertFalse(a2.pinned)
        assertFalse(a2.followEnd)
    }

    @Test
    fun scrollbarDragUnpinsAndDraggingBackWithinRepinDistanceRepins() {
        val c = TranscriptPinController(initialPinned = true)
        c.onSnapshot(snap(totalItems = 200, nearEnd = true, atExactEnd = true, sig = "end"))

        // Drag up
        c.beginScrollbarScroll()
        val during = c.onSnapshot(snap(totalItems = 200, scrolling = false, nearEnd = false, atExactEnd = false, sig = "drag-1"))
        assertFalse(during.pinned)
        assertFalse(during.followEnd)
        c.endScrollbarScroll(nearEnd = false)
        assertFalse(c.pinned)

        // New rows arrive while unpinned -> do not pull down
        val arrived = c.onSnapshot(snap(totalItems = 205, scrolling = false, nearEnd = false, atExactEnd = false, sig = "rows-205"))
        assertFalse(arrived.pinned)
        assertFalse(arrived.followEnd)

        // Drag back within REPIN_DISTANCE
        c.beginScrollbarScroll()
        val repinned = c.endScrollbarScroll(nearEnd = true)
        assertTrue(repinned)
        assertTrue(c.pinned)

        // Snapshot right after drag stops within REPIN_DISTANCE: stays pinned, no jolt until content grows
        val settled = c.onSnapshot(snap(totalItems = 205, scrolling = false, nearEnd = true, atExactEnd = false, sig = "near-end"))
        assertTrue(settled.pinned)
        assertFalse(settled.followEnd)

        // Next row arrives -> follows to exact end
        val next = c.onSnapshot(snap(totalItems = 206, scrolling = false, nearEnd = false, atExactEnd = false, sig = "rows-206"))
        assertTrue(next.pinned)
        assertTrue(next.followEnd)
    }

    @Test
    fun userScrollViaIsScrollInProgressAloneUnpinsAndRepins() {
        val c = TranscriptPinController(initialPinned = true)
        c.onSnapshot(snap(totalItems = 100, nearEnd = true, atExactEnd = true, sig = "end"))

        // Keyboard / focus BringIntoView / touch drag starts scrolling up
        val a1 = c.onSnapshot(snap(totalItems = 100, scrolling = true, nearEnd = false, atExactEnd = false, sig = "kb-up"))
        assertFalse(a1.pinned)
        assertTrue(a1.pinnedChanged)
        assertFalse(a1.followEnd)

        // Stops far from end
        val a2 = c.onSnapshot(snap(totalItems = 100, scrolling = false, nearEnd = false, atExactEnd = false, sig = "kb-stop"))
        assertFalse(a2.pinned)
        assertFalse(a2.followEnd)

        // Scrolls back down and stops within REPIN_DISTANCE
        c.onSnapshot(snap(totalItems = 100, scrolling = true, nearEnd = false, atExactEnd = false, sig = "kb-down"))
        val a3 = c.onSnapshot(snap(totalItems = 100, scrolling = false, nearEnd = true, atExactEnd = false, sig = "kb-near-end"))
        assertTrue(a3.pinned)
        assertTrue(a3.pinnedChanged)
        assertFalse(a3.followEnd)
    }

    @Test
    fun externalPinTriggersFollowEnd() {
        val c = TranscriptPinController(initialPinned = false)
        c.onSnapshot(snap(totalItems = 100, nearEnd = false, atExactEnd = false, sig = "mid"))
        assertFalse(c.pinned)

        c.setExternalPinned(true)
        assertTrue(c.pinned)
        val a = c.onSnapshot(snap(totalItems = 100, nearEnd = false, atExactEnd = false, sig = "mid"))
        assertEquals(true, a.pinned)
        assertTrue("explicit pin must follow to end even if layout signature did not change", a.followEnd)
    }

    @Test
    fun restoringUnpinnedPlaceDoesNotFollowEndOnInitialSnapshot() {
        val c = TranscriptPinController(initialPinned = false)
        val a = c.onSnapshot(snap(totalItems = 200, nearEnd = false, atExactEnd = false, sig = "restored-50"))
        assertFalse(a.pinned)
        assertFalse(a.pinnedChanged)
        assertFalse(a.followEnd)
    }
}
