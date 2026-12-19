package dev.leash.personal.ui.welcome

import dev.leash.personal.core.Problem
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class RaceBoardTest {
    @Test fun selectionHoldsAtMostThreeReadyAgents() {
        var sel = RaceBoard.defaultSelection(listOf("a", "b", "c", "d"))
        assertEquals(listOf("a", "b", "c"), sel)
        assertEquals(sel, RaceBoard.toggle(sel, "d", ready = true))
        sel = RaceBoard.toggle(sel, "b", ready = true)
        assertEquals(listOf("a", "c"), sel)
        assertEquals(sel, RaceBoard.toggle(sel, "x", ready = false))
        assertTrue(RaceBoard.canSelectAllReady(sel, listOf("a", "b", "c")))
        assertFalse(RaceBoard.canSelectAllReady(listOf("a"), listOf("a")))
        assertFalse(RaceBoard.canStart(" ", sel) { true })
        assertTrue(RaceBoard.canStart("go", sel) { it == "c" })
    }

    @Test fun lanesFinishInRankOrderAndProgressCounts() {
        var lanes = RaceBoard.start(listOf("a", "b", "c"), { it != "c" }, { it.uppercase() }, 0L)
        assertEquals(listOf("A", "B"), lanes.map { it.label })
        assertEquals(RaceProgress.Racing, RaceBoard.progress(lanes, anyRunning = true))
        lanes = RaceBoard.launched(lanes, "a", "s1", 10L)
        lanes = RaceBoard.launched(lanes, "b", "s2", 10L)
        lanes = RaceBoard.finish(lanes, "b", cancelled = false, 50L)
        assertEquals(1, lanes[1].finishRank)
        assertEquals(RaceProgress.Partial(1, 2), RaceBoard.progress(lanes, anyRunning = true))
        // a finished lane does not finish again
        assertEquals(lanes, RaceBoard.finish(lanes, "b", cancelled = false, 60L))
        lanes = RaceBoard.finish(lanes, "a", cancelled = false, 70L)
        assertEquals(2, lanes[0].finishRank)
        assertEquals(RaceProgress.AllFinished(2), RaceBoard.progress(lanes, anyRunning = false))
    }

    @Test fun stoppedAndFailedLanesTakeNoRank() {
        var lanes = RaceBoard.start(listOf("a", "b"), { true }, { it }, 0L)
        lanes = RaceBoard.fail(lanes, "a", RaceFailure.Failed(Problem("boom")), 5L)
        lanes = RaceBoard.launched(lanes, "b", "s", 5L)
        lanes = RaceBoard.finish(lanes, "b", cancelled = true, 9L)
        assertEquals(listOf(RaceStatus.Failed, RaceStatus.Stopped), lanes.map { it.status })
        assertEquals(listOf(null, null), lanes.map { it.finishRank })
        assertEquals(RaceProgress.Ended, RaceBoard.progress(lanes, anyRunning = false))
    }
}
