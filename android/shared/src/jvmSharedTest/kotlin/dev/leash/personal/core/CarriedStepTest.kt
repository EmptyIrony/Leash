package dev.leash.personal.core

import dev.leash.personal.ui.team.TeamLiveStep
import dev.leash.personal.ui.team.teamLiveStep
import kotlinx.serialization.json.JsonElement
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What a running turn shows between a message sent into it and the agent taking that message up (ios CarriedStepTests). */
class CarriedStepTest {
    private fun chunk(kind: String, t: String, mid: String? = null, meta: JsonElement? = null) =
        jsonObj("sessionUpdate" to kind, "content" to jsonObj("type" to "text", "text" to t), "messageId" to mid, "_meta" to meta)
    private fun user(t: String, vararg leash: Pair<String, Any?>) =
        chunk("user_message_chunk", t, meta = jsonObj("leash" to jsonObj("synthetic" to true, "promptId" to t, *leash)))
    private fun thought(t: String) = chunk("agent_thought_chunk", t)
    private fun tool(id: String, kind: String = "execute", status: String = "in_progress") = jsonObj(
        "sessionUpdate" to "tool_call", "toolCallId" to id, "title" to id, "kind" to kind, "status" to status, "rawInput" to jsonObj("command" to id),
    )
    private fun toolIs(id: String, status: String) = jsonObj("sessionUpdate" to "tool_call_update", "toolCallId" to id, "status" to status)
    private fun subagent(id: String, state: String) =
        jsonObj("sessionUpdate" to "subagent_update", "sessionId" to id, "title" to id, "state" to jsonObj("state" to state))
    private fun ended(reason: String) = jsonObj("sessionUpdate" to "leash_turn_stats", "stopReason" to reason, "durationMs" to 1000)

    private fun ChatStore.feed(vararg updates: JsonElement) = updates.forEach { ingest(lastSeq + 1, it, live = true) }
    private fun running(agent: String = "claude", vararg updates: JsonElement) = ChatStore("s1").also {
        it.agent = agent
        it.running = true
        it.feed(*updates)
    }

    private val ChatStore.groups get() = displayItems().filterIsInstance<DisplayItem.Activity>().map { it.group }
    private val ChatStore.live get() = groups.last { it.live }
    private fun run(command: String) = LiveAction.Running(command)

    private fun assertCarried(s: ChatStore, action: LiveAction, messageNext: Boolean = true) {
        val g = s.live
        assertEquals(action, g.liveAction)
        assertEquals(messageNext, g.carried!!.messageNext)
        val above = s.groups.single { it.id == g.carriedGroup }
        assertTrue(above.working && !above.live)
        // the live status capsule and the Team board say the same
        assertEquals(action, s.carriedStep?.action)
        val t = s.liveTelemetrySnapshot()
        assertEquals(action, t.carried)
        assertEquals(LiveTelemetryPhase.Tools, t.phase)
        assertEquals(TeamLiveStep.Action(action), teamLiveStep(s.displayItems(), translateThoughts = false))
    }

    private fun assertWaits(s: ChatStore) {
        assertNull(s.live.carried)
        assertEquals(LiveAction.Thinking, s.live.liveAction)
        assertTrue(s.groups.none { it.working })
        val t = s.liveTelemetrySnapshot(Clock.now() + 5_000)
        assertNull(t.carried)
        assertEquals(LiveTelemetryPhase.Thinking, t.phase)
    }

    @Test fun theStepAboveTheMessageGoesOnUntilItEnds() {
        val s = running("claude", user("go"), thought("hm"), tool("git clone"))
        assertNull(s.live.carried)
        assertFalse(s.live.working)
        s.feed(user("faster"))
        assertCarried(s, run("git clone"))
        assertNotNull(s.live.carried!!.startedAtMs)
        val waiting = s.live.id
        s.feed(toolIs("git clone", "completed"))
        assertWaits(s)
        assertEquals("the same row goes on waiting", waiting, s.live.id)
        s.feed(thought("faster then"))
        assertNull(s.live.carried)
        assertEquals(1, s.live.steps.size)
    }

    @Test fun severalMessagesWaitForTheSameStep() {
        val s = running("claude", user("go"), tool("make"), user("a"), user("b"), user("c"))
        assertCarried(s, run("make"))
        assertEquals(1, s.groups.count { it.live })
    }

    @Test fun theLatestBegunOfSeveralStepsIsShown() {
        val s = running("claude", user("go"), tool("one"), tool("two"), user("a"))
        assertCarried(s, run("two"))
        s.feed(toolIs("two", "completed"))
        assertCarried(s, run("one"))
        s.feed(toolIs("one", "completed"))
        assertWaits(s)
    }

    @Test fun aFailedOrCancelledStepIsOver() {
        for (end in listOf("failed", "cancelled")) {
            val s = running("claude", user("go"), tool("make"), user("a"), toolIs("make", end))
            assertWaits(s)
        }
    }

    @Test fun aStoppedOrEndedTurnCarriesNothing() {
        for (reason in listOf("cancelled", "end_turn")) {
            val s = running("claude", user("go"), tool("make"), user("a"), ended(reason))
            assertNull(s.carriedStep)
            s.running = false
            assertNull(s.carriedStep)
            assertTrue(s.groups.none { it.working || it.live })
        }
        val s = running("claude", user("go"), tool("make"), user("a"))
        s.running = false
        assertNull(s.carriedStep)
        assertTrue(s.groups.none { it.working || it.live })
    }

    @Test fun aLeftoverOfAnEarlierTurnIsNotCarried() {
        val s = running("claude", user("go"), tool("make"), ended("cancelled"), user("again"))
        assertWaits(s)
        // a replayed history has no turn ends: its messages are not the bridge's echoes
        val r = running("claude", chunk("user_message_chunk", "old", "u1"), tool("make"), chunk("user_message_chunk", "older", "u2"))
        assertWaits(r)
    }

    @Test fun openingTheChatInThisStateShowsItToo() {
        val events = listOf(user("go"), tool("make"), user("a")).mapIndexed { i, u -> jsonObj("seq" to i + 1, "update" to u) }
        val cold = ChatStore("s1").also { it.agent = "claude"; it.reset(events); it.lastSeq = 3; it.running = true }
        assertCarried(cold, run("make"))
        assertNull("nobody here saw it begin", cold.live.carried!!.startedAtMs)
        val s = running("claude", user("go"), tool("make"), user("a"))
        val began = s.live.carried!!.startedAtMs
        s.reset(events)
        assertCarried(s, run("make"))
        assertEquals("a reconnect keeps when it began", began, s.live.carried!!.startedAtMs)
    }

    @Test fun aQueuedMessageChangesNothing() {
        val s = running("claude", user("go"), tool("make"))
        s.queued = listOf(QueuedMessage("q1", "later", 0))
        assertNull(s.carriedStep)
        assertTrue(s.groups.single().live)
        assertFalse(s.groups.single().working)
    }

    @Test fun workLeftInTheBackgroundIsNotCarried() {
        // Claude Code ends the call of a background command at once
        assertWaits(running("claude", user("go"), tool("npm run dev", status = "completed"), user("a")))
        // it has written since, or (where an unfinished command may be a background one) gone on to another step
        assertWaits(running("codex", user("go"), tool("npm run dev"), chunk("agent_message_chunk", "It runs."), user("a")))
        assertWaits(running("agy", user("go"), tool("npm run dev"), thought("next"), user("a")))
        assertWaits(running("codex", user("go"), tool("npm run dev"), tool("ls", status = "completed"), user("a")))
        assertWaits(running("claude", user("go"), subagent("Explore", "running"), tool("ls", status = "completed"), user("a")))
        val s = running("codex", user("go"), tool("npm run dev"), tool("make"), user("a"))
        assertCarried(s, run("make"), messageNext = false)
        s.feed(toolIs("make", "completed"))
        assertWaits(s)
    }

    /** An unfinished call of Claude Code's holds it up, whatever it wrote or thought after it. */
    @Test fun aCommandOfClaudesIsCarriedOverWhatCameAfterItBegan() {
        for (later in listOf(thought("Waiting for it."), chunk("agent_message_chunk", "It runs now."))) {
            val s = running("claude", user("go"), tool("make"), later)
            assertEquals("before a message too", LiveTelemetryPhase.Tools, s.liveTelemetrySnapshot(Clock.now() + 5_000).phase)
            val line = s.displayItems().firstNotNullOf { (it as? DisplayItem.Segment)?.segment }.liveLine
            assertEquals("its line does not read as done", run("make"), line)
            s.feed(user("a"))
            assertCarried(s, run("make"))
            s.feed(toolIs("make", "completed"))
            assertWaits(s)
        }
        // what came after an ended one changes nothing
        assertWaits(running("claude", user("go"), tool("make", status = "completed"), thought("next"), user("a")))
        // a subagent may be in the background
        assertWaits(running("claude", user("go"), subagent("Explore", "running"), thought("next"), user("a")))
    }

    /** Until the message is echoed the running turn's own line stands there. */
    @Test fun theLiveLineShowsTheStepThatStillRuns() {
        val s = running("claude", user("go"), tool("one"), tool("two"), toolIs("two", "completed"))
        val line = s.displayItems().firstNotNullOf { (it as? DisplayItem.Segment)?.segment }.liveLine
        assertEquals(run("one"), line)
        s.feed(user("a"))
        assertCarried(s, run("one"))
    }

    /** The row that goes still shows the step while it fades. */
    @Test fun theCarriedStepKeepsItsActionWhenTheStepEnds() {
        val s = running("claude", user("go"), tool("make"), user("a"))
        val shown = s.live.carried!!
        s.feed(toolIs("make", "completed"))
        assertEquals(run("make"), shown.action)
    }

    @Test fun theMessageIsPromisedNextOnlyWhereThatIsCertain() {
        for (agent in listOf("codex", "agy")) {
            assertCarried(running(agent, user("go"), tool("make"), user("a")), run("make"), messageNext = false)
            assertCarried(running(agent, user("go"), tool("find", kind = "search"), user("a")), LiveAction.Searching)
        }
        val s = running("claude", user("go"), subagent("Explore", "running"), user("a"))
        assertCarried(s, LiveAction.Subagent("Explore", LiveAction.Thinking), messageNext = false)
        s.feed(subagent("Explore", "requires_action"))
        assertCarried(s, LiveAction.Subagent("Explore", LiveAction.NeedsApproval), messageNext = false)
        s.feed(subagent("Explore", "idle"))
        assertWaits(s)
    }

    @Test fun onlyTheUsersOwnMessageIsPromisedNext() {
        val shell = running("claude", user("go"), tool("make"), user("<bash-input>ls</bash-input>", "shell" to true))
        assertCarried(shell, run("make"), messageNext = false)
        shell.feed(user("a"))
        assertCarried(shell, run("make"))
        val note = jsonObj("kind" to "message")
        val project = running("claude", user("go"), tool("make"), user("from the coordinator", "project" to note))
        assertCarried(project, run("make"), messageNext = false)
    }

    @Test fun aStepBesideTheOneTheAgentWentOnWithKeepsItsGroupWorking() {
        val s = running("claude", user("go"), tool("one"), user("a"), tool("two"))
        assertNull(s.live.carried)
        assertEquals(listOf(true, false), s.groups.map { it.working })
        assertEquals(LiveTelemetryPhase.Tools, s.liveTelemetrySnapshot(Clock.now() + 5_000).phase)
        s.feed(toolIs("one", "completed"))
        assertTrue(s.groups.none { it.working })
    }

    @Test fun aGroupBrokenByAnAnswerMarksOnlyThePartWithTheStep() {
        val s = running("claude", user("go"), tool("ls", status = "completed"), chunk("agent_message_chunk", "Building."), tool("make"), user("a"))
        assertEquals(listOf(false, true, false), s.groups.map { it.working })
        assertCarried(s, run("make"))
    }
}
