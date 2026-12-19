package dev.leash.personal.ui.team

import dev.leash.personal.core.team.TeamEntry
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamThread
import org.junit.Assert.assertEquals
import org.junit.Test

class TeamLayoutTest {
    @Test fun theTurnTimerShowsHoursOnlyPastAnHour() {
        assertEquals("0:00", teamElapsedTimer(10_000, 9_000))
        assertEquals("0:07", teamElapsedTimer(0, 7_400))
        assertEquals("4:05", teamElapsedTimer(0, 245_000))
        assertEquals("59:59", teamElapsedTimer(0, 3_599_000))
        assertEquals("1:02:03", teamElapsedTimer(0, 3_723_000))
        assertEquals("27:00:00", teamElapsedTimer(0, 27L * 3_600_000))
    }

    @Test fun theRelayTrailEndsWithTheHolder() {
        assertEquals(listOf("agy", "codex", "claude"), teamRelayTrail(listOf("agy", "claude", "codex"), "claude"))
        assertEquals(listOf("agy", "claude"), teamRelayTrail(listOf("agy", "claude"), null))
        assertEquals(listOf("codex"), teamRelayTrail(emptyList(), "codex"))
    }

    @Test fun theTimelineEndsWithTheNoteBeingWrittenOrTheHolderAtWork() {
        val entry = TeamEntry("e1", 0, TeamEntry.Kind.Event(agent = null, text = "x"))
        val base = TeamThread(id = "t", title = "T", holder = "claude", entries = listOf(entry), heldSinceMs = 0)
        assertEquals(listOf("e1"), teamTimelineRows(base).map { it.key })
        assertEquals(listOf("e1", "timeline.working"), teamTimelineRows(base.copy(running = true)).map { it.key })
        val writing = base.copy(running = true, handoff = TeamHandoff.Writing(from = "agy", question = "q"))
        assertEquals(TeamTimelineRow.Writing("agy"), teamTimelineRows(writing).last())
        assertEquals(emptyList<TeamTimelineRow>(), teamTimelineRows(base.copy(entries = emptyList(), holder = null, running = true)))
    }
}
