package dev.leash.personal.ui

import dev.leash.personal.core.AppState
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.ui.list.QuickJump
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class QuickJumpTest {
    private fun s(id: String, title: String, pending: Int = 0, running: Boolean = false) = SessionSummary(id, "claude", "/p", title, 0L, running, pending)
    private val actions = (1..8).map { QuickJump.Action("a$it", "Action $it") }

    @Test fun scoresPrefixThenSubstringThenLettersInOrder() {
        assertEquals(300, QuickJump.fuzzyScore("new", "New Conversation"))
        assertEquals(200 - 16, QuickJump.fuzzyScore("conv", "New Conversation"))
        assertEquals(200 - 100, QuickJump.fuzzyScore("x", "a".repeat(150) + "x"))
        // n-c: n starts a run (14), c is a jump (4)
        assertEquals(18, QuickJump.fuzzyScore("nc", "New Conversation"))
        assertNull(QuickJump.fuzzyScore("zz", "New Conversation"))
    }

    @Test fun emptyQueryShowsWaitingThenRunningThenThreadsThenFiveActions() {
        val st = AppState(sessions = listOf(s("a", "A"), s("b", "B", running = true), s("c", "C", pending = 1)))
        val e = QuickJump.entries("", actions, st, listOf(TeamThread(id = "t", title = "T")))
        assertEquals(listOf("ses:c", "ses:b", "thr:t", "ses:a", "act:a1", "act:a2", "act:a3", "act:a4", "act:a5"), e.map { it.id })
    }

    @Test fun typedQueryBoostsActionsAndCapsAtEighteen() {
        val many = (1..30).map { s("s$it", "Fix thing $it") }
        val e = QuickJump.entries("fix", actions + QuickJump.Action("fixer", "Fix the bridge"), AppState(sessions = many), emptyList())
        assertEquals(QuickJump.LIMIT, e.size)
        assertEquals("act:fixer", e.first().id)
        assertTrue(e.drop(1).all { it.score == 300 })
    }

    @Test fun moveWraps() {
        assertEquals(0, QuickJump.move(4, 1, 5))
        assertEquals(4, QuickJump.move(0, -1, 5))
        assertEquals(0, QuickJump.move(3, 1, 0))
    }
}
