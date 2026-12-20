package dev.leash.personal.ui.ambient

import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppState
import dev.leash.personal.core.LinkState
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.SubagentRef
import dev.leash.personal.core.parseJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AmbientPillContentTest {
    private val sessions = listOf(
        SessionSummary("s1", "claude", "/Users/me/leash", "Fix the sidebar", updatedAtMs = 10, running = true, pendingCount = 0),
        SessionSummary("s2", "codex", "/Users/me/game", null, updatedAtMs = 20, running = true, pendingCount = 1),
    )
    private val agents = listOf(AgentInfo("claude", "Claude", "ready"), AgentInfo("codex", "Codex", "ready"), AgentInfo("agy", "Antigravity", "down"))

    private fun permission(key: String, session: String, createdAt: Long?) = PendingRequest(
        key = key, agentId = "codex", method = "session/request_permission", sessionId = session, createdAtMs = createdAt,
        params = parseJson(
            """{"toolCall":{"title":"Run","rawInput":{"command":"cargo test"}},"options":[
               {"optionId":"always","kind":"allow_always"},{"optionId":"once","kind":"allow_once"},{"optionId":"no","kind":"reject_once"}]}""",
        ),
    )

    private fun content(state: AppState, nowMs: Long = 100_000) = AmbientPillContent.of(state, store = { null }, turnStartedAtMs = { if (it == "s1") 40_000 else null }, nowMs = nowMs)

    @Test fun theOldestRequestLeadsWithItsQuickAnswers() {
        val state = AppState(
            connection = LinkState.Connected, sessions = sessions, agents = agents, running = setOf("s1"),
            pending = mapOf("b" to permission("b", "s2", 5), "a" to permission("a", "s1", 9)),
        )
        val c = content(state)
        assertEquals(AmbientPillContent.Mode.Pending, c.mode)
        assertEquals("b", c.pending?.key)
        assertEquals("s2", c.targetSessionId)
        assertEquals("codex", c.activeAgent)
        assertEquals(AmbientTitle.ApprovalRequested, c.title)
        assertEquals(AmbientSubtitle.Folder("game"), c.subtitle)
        assertEquals(AmbientBadge.MorePending(1), c.badge)
        assertEquals("cargo test", c.commandPreview)
        assertEquals(AmbientOption("once", "allow_once"), c.allow)
        assertEquals(AmbientOption("no", "reject_once"), c.deny)
    }

    @Test fun aQuestionHasNoQuickAnswers() {
        val q = PendingRequest("q", "claude", "session/elicitation", "s1", parseJson("""{"message":"Which branch?"}"""), subagent = SubagentRef("sub", "Reviewer", null))
        val c = content(AppState(connection = LinkState.Connected, sessions = sessions, pending = mapOf("q" to q)))
        assertEquals(AmbientTitle.Conversation("Fix the sidebar"), c.title)
        assertNull(c.commandPreview)
        assertNull(c.allow)
        assertNull(c.deny)
    }

    @Test fun runningFollowsTheLatestUpdatedConversation() {
        val state = AppState(connection = LinkState.Connected, sessions = sessions, agents = agents, running = setOf("s1", "s2"))
        val c = content(state)
        assertEquals(AmbientPillContent.Mode.Running, c.mode)
        assertEquals("s2", c.targetSessionId)
        assertEquals(listOf("claude", "codex"), c.runningAgents)
        assertEquals(AmbientTitle.ActiveSession, c.title)
        assertEquals(AmbientBadge.Active(2), c.badge)
        assertEquals(AmbientActivity.Working, c.activity)
        assertNull(c.tokensPerSecond)
    }

    @Test fun aTurnWithoutTelemetryShowsHowLongItRan() {
        val c = content(AppState(connection = LinkState.Connected, sessions = sessions.take(1), running = setOf("s1")))
        assertEquals(60.0, c.elapsedSeconds!!, 0.001)
        assertEquals(AmbientTitle.Conversation("Fix the sidebar"), c.title)
        assertNull(c.badge)
    }

    @Test fun idleCountsReadyAgentsAndSaysWhenTheBridgeIsGone() {
        val ready = content(AppState(connection = LinkState.Connected, agents = agents))
        assertEquals(AmbientPillContent.Mode.Idle, ready.mode)
        assertEquals(2, ready.readyAgents)
        assertEquals(AmbientTitle.Leash, ready.title)
        assertNull(ready.subtitle)
        assertNull(ready.targetSessionId)
        val offline = content(AppState(agents = agents))
        assertEquals(AmbientSubtitle.Disconnected, offline.subtitle)
        assertEquals("claude", offline.activeAgent)
    }
}
