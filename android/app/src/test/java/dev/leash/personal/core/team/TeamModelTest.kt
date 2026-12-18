package dev.leash.personal.core.team

import dev.leash.personal.core.AppState
import dev.leash.personal.core.LeashLink
import dev.leash.personal.core.protocol.BoardSnapshot
import dev.leash.personal.core.protocol.ProtocolFixturesTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TeamModelTest {

    @Test
    fun parsesThreadDeepLink() {
        val link = LeashLink.parse("leash://thread?id=thr-42")
        assertEquals(LeashLink.Thread("thr-42"), link)
    }

    @Test
    fun theSharedBoardSampleBecomesTheViewsBoard() {
        val snapshot = ProtocolFixturesTest.fixture<BoardSnapshot>("BoardSnapshot")
        val board = TeamModelParsing.parseLiveBoard(snapshot, AppState(), isZh = false)
        assertEquals(listOf("claude", "codex"), board.members.map { it.id })
        assertTrue(board.member("codex")?.isRemote == true)
        assertEquals(TeamPresence.Working, board.presence("claude"))
        assertEquals(TeamPresence.Offline, board.presence("codex"))
        assertEquals(2, board.open.size)
        assertEquals(1, board.done.size)
        assertTrue(board.done.all { it.merged })
        assertEquals(1, board.doneToday)
        assertEquals(6, board.autoLimit)
        assertEquals(setOf("s-claude-1", "s-codex-2", "s-codex-1"), board.activeSessionIds)

        val t = board.thread("a1b2c3")!!
        assertEquals(TeamApproval.Reason.Offline, t.approval?.reason)
        assertEquals(TeamNext.HandOver("claude"), t.next)
        assertEquals(mapOf("codex" to listOf("s-codex-1")), t.earlier)
        assertTrue(t.scheduled)
        assertEquals("Codex: the agent exited", t.error)
        assertEquals(8, t.entries.size)
        val you = t.entries[0].kind as TeamEntry.Kind.You
        assertEquals(listOf("/Users/me/game/save.json"), you.files.map { it.path })
        assertEquals(1, you.imageCount)
        assertEquals("Worked 4m · 6 tool calls", (t.entries[1].kind as TeamEntry.Kind.Agent).work)
        assertEquals(TeamEntry.Kind.Passed("codex", "codex", "Start over"), t.entries[4].kind)
        assertEquals(TeamEntry.Kind.Event("codex", "Stopped"), t.entries[5].kind)
        assertEquals(TeamEntry.Kind.Event(null, "You kept it here instead of handing it to Antigravity"), t.entries[6].kind)
        assertEquals(TeamEntry.Kind.Problem("the agent exited"), t.entries[7].kind)
        assertEquals(TeamEntry.Kind.Event("claude", "Marked it as done: Merged #12"), board.done[0].entries[0].kind)

        val writing = board.thread("g7h8i9")!!
        assertEquals(TeamHandoff.Writing("codex", ""), writing.handoff)
        assertEquals(listOf("g7h8i9"), board.stopped.map { it.id })

        assertEquals(TeamRepeat.Weekdays, board.schedules[0].repeatRule)
        assertEquals(8 to 30, board.schedules[0].hour to board.schedules[0].minute)
        assertEquals("Codex is not running", board.schedules[0].error)
        assertEquals(null, board.schedules[1].days)
        assertTrue(board.schedules[1].starting)
    }

    @Test
    fun sampleBoardPopulatesAndStepsApplyCleanly() {
        val initial = SampleTeam.board()
        assertTrue(initial.members.isNotEmpty())
        assertTrue(initial.open.isNotEmpty())
        assertNotNull(SampleTeam.steps.firstOrNull())
        val stepped = SampleTeam.steps.first().apply(initial, 1_700_000_000_000L)
        assertTrue(stepped.members.isNotEmpty())
    }
}
