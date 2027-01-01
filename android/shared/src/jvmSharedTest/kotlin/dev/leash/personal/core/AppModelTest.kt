package dev.leash.personal.core

import dev.leash.personal.core.protocol.MediaChunk
import dev.leash.personal.core.protocol.ShellResult
import dev.leash.personal.core.protocol.BtwAnswer
import dev.leash.personal.core.protocol.FileText
import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.core.protocol.AgentProblem
import dev.leash.personal.core.protocol.AgentProblemKind
import dev.leash.personal.core.protocol.AgentPush
import dev.leash.personal.core.protocol.AgentState
import dev.leash.personal.core.protocol.AgentSummary
import dev.leash.personal.core.protocol.AgentUpdate
import dev.leash.personal.core.protocol.AgentUpdateResult
import dev.leash.personal.core.protocol.AgentUpdateStage
import dev.leash.personal.core.protocol.BoardSnapshot
import dev.leash.personal.core.protocol.BridgeHost
import dev.leash.personal.core.protocol.BridgeInfo
import dev.leash.personal.core.protocol.OrchestratorResult
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectPastSession
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.protocol.ProtocolFixturesTest
import dev.leash.personal.core.protocol.SessionEntry
import dev.leash.personal.core.protocol.SessionProjectRef
import dev.leash.personal.core.protocol.toProtocolJson
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class AppModelTest {
    private class Hooks : AppHooks {
        val haptics = mutableListOf<Haptic>()
        val requests = mutableListOf<Pair<String, Boolean>>()
        val resolved = mutableListOf<String>()
        val turns = mutableListOf<Triple<String, Boolean, String?>>()
        val started = mutableListOf<String>()
        val aborted = mutableListOf<String>()
        var alertRequests = false
        var alertTurnEnds = false
        val turnAlerts = mutableListOf<String>()
        override fun alertRequest(request: PendingRequest, agentLabel: String, conversation: String?) = alertRequests
        override fun requestArrived(request: PendingRequest, alerted: Boolean) { requests += request.key to alerted }
        override fun requestResolved(key: String) { resolved += key }
        override fun alertTurnEnd(sessionId: String, agent: String, agentLabel: String, conversation: String?, stopReason: String?, beganMs: Long?): Boolean {
            turnAlerts += sessionId; return alertTurnEnds
        }
        override fun turnChanged(sessionId: String, running: Boolean, stopReason: String?, startedAtMs: Long?) { turns += Triple(sessionId, running, stopReason) }
        override fun turnStarted(sessionId: String) { started += sessionId }
        override fun turnAborted(sessionId: String) { aborted += sessionId }
        override fun haptic(kind: Haptic) { haptics += kind }
        val reconciled = mutableListOf<Set<String>>()
        val seen = mutableListOf<String>()
        var resets = 0
        var asks = 0
        var askDealtWith = false
        override fun requestsReconciled(pendingKeys: Set<String>) { reconciled += pendingKeys }
        override fun conversationSeen(sessionId: String) { seen += sessionId }
        override fun reset() { resets++ }
        override fun askNotificationPermission(): Boolean { asks++; return askDealtWith }
    }

    private class Rig(scope: TestScope, val settings: InMemorySettingsStore = InMemorySettingsStore(Settings(host = "bridge.ts.net", token = "tok")), demo: FakeLink? = null) {
        val link = FakeLink()
        val hooks = Hooks()
        val model = AppModel(scope.backgroundScope, settings, link, demo?.let { d -> { d } }, hooks)
        val state get() = model.state.value
        /** A conversation as after its attach. */
        fun opened(id: String) = model.store(id).also { it.attached = true }
        init {
            link.on("session/list") { jsonObj("sessions" to emptyList<JsonElement>(), "failed" to emptyList<String>()) }
            link.on("bridge/quota") { jsonObj("quota" to null) }
        }
    }

    @Before fun pinClock() { Clock.now = { 1_000_000L } }
    @After fun unpinClock() { Clock.now = { System.currentTimeMillis() } }

    /** A push as the bridge sends it: `{op, ...the protocol struct's fields}` (plus hand-read extras such as `ready`'s pending). */
    private fun push(op: String, body: JsonElement, vararg extra: Pair<String, Any?>): JsonElement =
        JsonObject(mapOf<String, JsonElement>("op" to JsonPrimitive(op)) + body.jsonObject + jsonObj(*extra))

    private fun agent(
        id: String, label: String, home: String = "/Users/me", state: AgentState = AgentState.Ready, turbo: Boolean = false, steering: Boolean = false,
        btw: Boolean = false, name: String? = null, imageInput: Boolean = false, quota: QuotaInfo? = null, orchestrator: Boolean? = null,
        canUpdate: Boolean = false, error: AgentProblem? = null,
    ) = AgentSummary(
        id = id, label = label, state = state, error = error, name = name, imageInput = imageInput, home = home, steering = steering, turbo = turbo,
        btw = btw, phoneUse = false, fork = false, canUpdate = canUpdate, quota = quota, orchestrator = orchestrator,
    )

    private val defaultAgents = listOf(
        agent("agy", "Antigravity", turbo = true, name = "Antigravity CLI", imageInput = true, quota = QuotaInfo(
            pools = listOf(QuotaPool(id = "gemini", label = "Gemini", buckets = listOf(QuotaBucket(id = "b", window = "5h", remainingFraction = 0.4)), countsInSummary = true)),
            fetchedAt = 1_000_000L,
        )),
        agent("claude", "Claude Code", home = "/home/me", steering = true, btw = true),
    )

    private fun readyFrame(pending: List<JsonElement> = emptyList(), running: List<String> = emptyList(), agents: List<AgentSummary> = defaultAgents) = push(
        "ready",
        BridgeInfo(
            bridge = BridgeHost(version = "1", protocolVersion = 1, hostname = "studio", home = "/Users/me", platform = "darwin", multiAgent = true, team = false, usage = false, boot = "b1"),
            agents = agents, running = running, desk = false,
        ).toProtocolJson(),
        "pending" to pending,
    )

    /** A `turn` push as the bridge sends it; [f] overrides the defaults. */
    private fun turnFrame(vararg f: Pair<String, Any?>) = jsonObj("op" to "turn", "agentId" to "claude", "subagents" to 0, "bytesPerToken" to 4.0, *f)

    private fun permission(key: String, sid: String, subagent: JsonElement? = null) = jsonObj(
        "op" to "request", "agentId" to "claude", "key" to key, "method" to "session/request_permission", "sessionId" to sid, "subagent" to subagent, "createdAt" to 1_000,
        "params" to jsonObj("toolCall" to jsonObj("toolCallId" to "t1", "title" to "Edit README.md"),
            "options" to listOf(jsonObj("optionId" to "allow", "name" to "Allow", "kind" to "allow_once"), jsonObj("optionId" to "deny", "name" to "Deny", "kind" to "reject_once"))))

    private suspend fun TestScope.connect(r: Rig, ready: JsonElement = readyFrame()) {
        r.model.start(); runCurrent()
        r.link.set(LinkState.Connected)
        r.link.emit(ready); runCurrent()
    }

    private fun session(
        id: String, agent: String = "claude", title: String? = "T $id", updatedAt: String = "2026-11-23T01:00:00Z",
        turnEndedAt: Long? = null, seenAt: Long? = null, markedUnread: Boolean = false,
    ) = SessionEntry(
        sessionId = id, agent = agent, cwd = "/Users/me/proj", title = title, updatedAt = updatedAt, running = false, subagents = 0, loaded = false,
        pending = 0, turnEndedAt = turnEndedAt, seenAt = seenAt, markedUnread = markedUnread,
    ).toProtocolJson()

    private fun sessionList(vararg sessions: JsonElement, failed: List<String> = emptyList()) = jsonObj("sessions" to sessions.toList(), "failed" to failed)

    // MARK: settings, links, lifecycle

    @Test fun startLoadsStoredSettingsAndConnectsWhenPaired() = runTest {
        val r = Rig(this)
        r.model.start(); runCurrent()
        assertTrue(r.state.settingsLoaded)
        assertEquals("bridge.ts.net", r.state.host)
        assertEquals(listOf(Triple("bridge.ts.net", 8787, "tok")), r.link.configured)
        assertEquals(1, r.link.connects)
    }

    @Test fun startUnpairedDoesNotConnectAndSaysSo() = runTest {
        val r = Rig(this, InMemorySettingsStore())
        r.model.start(); runCurrent()
        assertEquals(0, r.link.connects)
        assertEquals(LinkState.Idle, r.state.connection)
        assertFalse(r.state.isConfigured)
    }

    @Test fun pairingStoresAndConnects() = runTest {
        val r = Rig(this, InMemorySettingsStore())
        r.model.start(); runCurrent()
        r.model.open(LeashLink.parse("leash://pair?host=h.ts.net&port=9001&token=abc&name=Studio")!!)
        runCurrent()
        assertEquals(listOf(Triple("h.ts.net", 9001, "abc")), r.link.configured)
        assertEquals(1, r.link.connects)
        assertEquals("Studio", r.state.bridgeName)
        assertEquals("abc", r.settings.value.token)
        assertEquals(9001, r.settings.value.port)
        r.model.unpair(); runCurrent()
        assertEquals("", r.settings.value.token)
        assertFalse(r.state.isConfigured)
    }

    @Test fun pairingAnotherBridgeDropsTheOldLiveState() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { sessionList(session("a")) }
        connect(r, readyFrame(pending = listOf(permission("claude:1", "a")), running = listOf("a")))
        r.model.store("a")
        assertEquals(1, r.state.sessions.size)
        r.model.pair(PairingInfo("other.ts.net", 8787, "t2", "Other"))
        assertTrue(r.state.sessions.isEmpty() && r.state.pending.isEmpty() && r.state.running.isEmpty() && r.state.agents.isEmpty())
        assertNull(r.model.existingStore("a"))
    }

    @Test fun sessionLinkCreatesTheStoreAndAnOpenRequest() = runTest {
        val r = Rig(this)
        r.model.start(); runCurrent()
        r.model.open(LeashLink.Session("abc", "claude"))
        val req = r.state.openRequest!!
        assertEquals("abc", req.sessionId)
        assertEquals("claude", r.model.existingStore("abc")!!.agent)
        r.model.openHandled(req)
        assertNull(r.state.openRequest)
    }

    @Test fun presenceFollowsTheScene() = runTest {
        val r = Rig(this)
        r.model.start(); runCurrent()
        r.model.sceneChanged(true)
        assertTrue(r.link.visible)
        assertEquals(1, r.link.checks)
        r.model.sceneChanged(false)
        assertFalse(r.link.visible)
    }

    @Test fun aDesktopReconnectsOnlyWhenTheAppComesForward() = runTest {
        val r = Rig(this)
        r.model.start(); runCurrent()
        r.model.activityChanged(appActive = true, inView = true)
        assertTrue(r.link.visible)
        assertEquals(1, r.link.checks)
        // locked with Leash in front, then unlocked: only what counts as seen changes
        r.model.activityChanged(appActive = true, inView = false)
        assertFalse(r.link.visible)
        r.model.activityChanged(appActive = true, inView = true)
        assertTrue(r.link.visible)
        assertEquals(1, r.link.checks)
        // another app in front, then Leash again
        r.model.activityChanged(appActive = false, inView = false)
        assertFalse(r.link.visible)
        r.model.activityChanged(appActive = true, inView = true)
        assertEquals(2, r.link.checks)
    }

    @Test fun aDesktopChatCountsAsSeenWhenSomeoneIsBackAtThePc() = runTest {
        val r = Rig(this, InMemorySettingsStore(Settings(host = "h", token = "t")))
        r.link.on("session/list") { sessionList(session("a", turnEndedAt = 300_000L, seenAt = 200_000L)) }
        connect(r)
        r.model.visibleSessionId = "a"
        // the turn ended while the PC was locked with the chat in front
        r.model.activityChanged(appActive = true, inView = false); runCurrent()
        assertTrue(r.link.callsOf("bridge/read").isEmpty())
        r.model.activityChanged(appActive = true, inView = true); runCurrent()
        assertEquals(1, r.link.callsOf("bridge/read").size)
        assertFalse(r.model.isUnread(r.state.sessions.single()))
    }

    @Test fun theDeskFollowsTheDesktopAndMovesToANewLink() = runTest {
        val demo = FakeLink()
        val r = Rig(this, demo = demo)
        r.model.start(); runCurrent()
        r.model.deskChanged(false, "locked")
        assertEquals(false to "locked", r.link.desk to r.link.deskWhy)
        r.model.setUseDemo(true); runCurrent()
        assertEquals(false to "locked", demo.desk to demo.deskWhy)
    }

    @Test fun demoSwitchSwapsTheLinkAndResetsLiveState() = runTest {
        val demo = FakeLink()
        demo.on("session/list") { sessionList() }
        val r = Rig(this, demo = demo)
        connect(r, readyFrame(running = listOf("x")))
        assertEquals(setOf("x"), r.state.running)
        r.model.setUseDemo(true); runCurrent()
        assertTrue(r.state.useDemo)
        assertTrue(r.state.running.isEmpty())
        assertTrue(r.link.disconnects >= 1)
        assertEquals(1, demo.connects)
        assertTrue(r.settings.value.useDemo)
        // frames now come from the demo link only
        demo.set(LinkState.Connected)
        demo.emit(readyFrame(running = listOf("y"))); runCurrent()
        assertEquals(setOf("y"), r.state.running)
        r.link.emit(readyFrame(running = listOf("stale"))); runCurrent()
        assertEquals(setOf("y"), r.state.running)
        r.model.setUseDemo(false); runCurrent()
        assertEquals(2, r.link.connects)
    }

    // MARK: ready, sessions, requests, turns

    @Test fun readyBuildsAgentsQuotaPendingAndRunningThenRefreshes() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { sessionList(session("a", updatedAt = "2026-11-22T00:00:00Z"), session("b", agent = "agy", updatedAt = "2026-11-23T00:00:00Z", title = null), session("c", updatedAt = "2026-11-21T00:00:00Z")) }
        connect(r, readyFrame(pending = listOf(permission("claude:1", "a")), running = listOf("c")))
        val s = r.state
        assertEquals("/Users/me", s.bridgeHome)
        assertEquals(listOf("agy", "claude"), s.agents.map { it.id })
        assertEquals("Antigravity CLI", s.agents[0].name)
        assertTrue(s.agents[0].imageInput && s.agents[0].turbo)
        assertTrue(s.steers("claude") && s.asksSideQuestions("claude"))
        assertEquals(0.4, s.quotas["agy"]!!.pools[0].buckets[0].fraction!!, 0.0)
        assertTrue(s.agentReady)
        assertEquals(listOf("b", "a", "c"), s.sessions.map { it.id })   // newest first
        assertNull(s.sessions[0].displayTitle)   // no title yet: the UI says "Conversation b"
        assertEquals("b", s.sessions[0].shortId)
        assertEquals(1, s.sessions.first { it.id == "a" }.pendingCount)
        assertTrue(s.sessions.first { it.id == "c" }.running)
        assertEquals("proj", s.sessions[0].folderName)
        assertEquals(setOf("agy", "claude"), r.link.callsOf("bridge/quota").map { it["agent"].string }.toSet())
        assertEquals("~/proj", s.shortPath("/Users/me/proj"))
        assertEquals(listOf("/Users/me/proj"), s.recentFolders("claude"))
    }

    @Test fun aListThatDoesNotMatchTheProtocolIsReportedNotReadWithDefaults() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { jsonObj("sessions" to listOf(jsonObj("sessionId" to "a")), "failed" to emptyList<String>()) }
        connect(r)
        assertEquals(Issue.ProtocolMismatch, r.state.sessionsError?.issue)
        assertTrue(r.state.sessions.isEmpty())
    }

    @Test fun aPushedListReplacesTheRowsButKeepsThoseOfAnAgentThatFailed() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { sessionList(session("a"), session("g", agent = "agy")) }
        connect(r)
        r.link.emit(jsonObj("op" to "sessions", "sessions" to listOf(session("b")), "failed" to listOf("agy"))); runCurrent()
        assertEquals(setOf("b", "g"), r.state.sessions.map { it.id }.toSet())
        r.link.emit(jsonObj("op" to "sessions", "sessions" to listOf(session("b")), "failed" to emptyList<String>())); runCurrent()
        assertEquals(listOf("b"), r.state.sessions.map { it.id })
    }

    @Test fun aThreadsConversationHasItsAgentBeforeTheListDoes() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { sessionList() }
        connect(r)
        val early = r.model.store("s-codex-2")
        assertEquals("agy", early.agent)
        early.attached = true
        val board = ProtocolFixturesTest.fixture<BoardSnapshot>("BoardSnapshot")
        r.link.emit(jsonObj("op" to "team", "board" to board.toProtocolJson())); runCurrent()
        assertEquals("codex", early.agent)
        assertTrue(early.attached)
        assertEquals("the one before a fresh start", "codex", r.model.store("s-codex-1").agent)
        assertEquals("claude", r.model.store("s-claude-1").agent)
    }

    @Test fun theListCorrectsAnAttachedStoresAgent() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { sessionList() }
        connect(r)
        val st = r.model.store("a")
        st.attached = true
        r.link.emit(jsonObj("op" to "sessions", "sessions" to listOf(session("a")), "failed" to emptyList<String>())); runCurrent()
        assertEquals("claude", st.agent)
    }

    @Test fun aListFailureIsRecordedNotThrown() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { throw BridgeError(-32603, "boom") }
        connect(r)
        assertEquals(Problem("boom"), r.state.sessionsError)
        assertFalse(r.state.sessionsLoading)
    }

    @Test fun requestsAreTrackedCountedAndResolved() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { sessionList(session("a")) }
        connect(r)
        r.model.sceneChanged(true); runCurrent()
        r.link.emit(permission("claude:7", "a", jsonObj("sessionId" to "child", "title" to "Explore", "description" to "Explore")))
        val p = r.state.pending["claude:7"]!!
        assertTrue(p.isPermission)
        assertEquals("Edit README.md", p.toolTitle)
        assertEquals("claude", p.agentId)
        assertEquals("Explore", p.subagent!!.label)
        assertEquals(1, r.state.sessions[0].pendingCount)
        assertEquals(listOf("claude:7" to false), r.hooks.requests)
        r.link.emit(jsonObj("op" to "resolved", "key" to "claude:7", "sessionId" to "a", "reason" to "answered"))
        assertTrue(r.state.pending.isEmpty())
        assertEquals(0, r.state.sessions[0].pendingCount)
        assertEquals(listOf("claude:7"), r.hooks.resolved)
    }

    @Test fun aQuestionRequestIsReadAndOneWithoutItsAgentIsReported() = runTest {
        val r = Rig(this)
        connect(r)
        r.link.emit(jsonObj("op" to "request", "agentId" to "agy", "key" to "agy:3", "method" to "elicitation/create", "sessionId" to "z", "createdAt" to 1_000,
            "params" to jsonObj("message" to "Which?")))
        val p = r.state.pending["agy:3"]!!
        assertEquals("agy", p.agentId)
        assertFalse(p.isPermission)
        assertEquals("Which?", p.toolTitle)
        assertNull(r.state.sessionsError)
        // strict: a request the bridge sent without its agent is a protocol error, not a guess from the key
        r.link.emit(jsonObj("op" to "request", "key" to "agy:4", "method" to "elicitation/create", "sessionId" to "z", "createdAt" to 1_000, "params" to jsonObj()))
        assertFalse("agy:4" in r.state.pending)
        assertNotNull(r.state.sessionsError)
    }

    @Test fun anOffScreenRequestAlertsAndTellsTheBridgeSoBarkStaysQuiet() = runTest {
        val r = Rig(this)
        r.hooks.alertRequests = true
        connect(r)
        r.link.emit(permission("claude:9", "a")); runCurrent()
        assertEquals(listOf("claude:9" to true), r.hooks.requests)
        val n = r.link.callsOf("bridge/noticed").single()
        assertEquals("claude:9", n["key"].string)
        assertEquals("a", n["sessionId"].string)
        assertEquals("claude", n["agent"].string)
        assertTrue(Haptic.Warning in r.hooks.haptics)
    }

    @Test fun anOnScreenRequestIsNotAlertedAndTheConversationOnScreenIsQuiet() = runTest {
        val r = Rig(this)
        r.hooks.alertRequests = true
        connect(r)
        r.model.sceneChanged(true); runCurrent()
        r.model.visibleSessionId = "a"
        r.link.emit(permission("claude:9", "a")); runCurrent()
        assertEquals(listOf("claude:9" to false), r.hooks.requests)
        assertTrue(r.link.callsOf("bridge/noticed").isEmpty())
        assertFalse(Haptic.Warning in r.hooks.haptics)
    }

    @Test fun turnFramesMoveRunningStateAndTheListRow() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { sessionList(session("a")) }
        connect(r)
        val st = r.model.store("a")
        r.link.emit(turnFrame("sessionId" to "a", "running" to true, "subagents" to 0, "startedAt" to 5000, "bytesPerToken" to 3.25))
        assertTrue("a" in r.state.running && st.running)
        assertEquals(5000L, st.turnStartedAtMs)
        // the bridge's learned bytes-per-token survives the new turn's telemetry reset and drives the live estimate
        assertEquals(3.25, st.liveBytesPerToken, 1e-9)
        assertTrue(r.state.sessions[0].running)
        // idle but a background subagent still works: the turn is not over for the list, the conversation takes input
        r.link.emit(turnFrame("sessionId" to "a", "running" to false, "subagents" to 1))
        assertTrue("a" in r.state.running)
        assertFalse(st.running)
        r.link.emit(turnFrame("sessionId" to "a", "running" to false, "subagents" to 0, "stopReason" to "end_turn"))
        assertFalse("a" in r.state.running)
        assertEquals(LiveTurnTelemetry.DEFAULT_BYTES_PER_TOKEN, st.liveBytesPerToken, 1e-9)
        assertEquals("end_turn", st.lastStopReason)
        assertEquals("end_turn", r.state.sessions[0].lastStopReason)
        assertEquals(1_000_000L, r.state.sessions[0].turnEndedAtMs)
        assertEquals(listOf(true, true, false), r.hooks.turns.map { it.second })
    }

    @Test fun aTurnEndingOffScreenAlertsAndNoticesTheBridge() = runTest {
        val r = Rig(this)
        r.hooks.alertTurnEnds = true
        connect(r)
        r.link.emit(turnFrame("sessionId" to "a", "running" to true))
        r.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn", "agentId" to "claude")); runCurrent()
        assertEquals(listOf("a"), r.hooks.turnAlerts)
        val n = r.link.callsOf("bridge/noticed").single()
        assertEquals(true, n["turnEnd"].bool)
        assertEquals("claude", n["agent"].string)
        // on screen: no alert
        r.model.sceneChanged(true)
        r.link.emit(turnFrame("sessionId" to "a", "running" to true))
        r.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn")); runCurrent()
        assertEquals(1, r.hooks.turnAlerts.size)
    }

    @Test fun queueShellFlagsTitleAndLockFramesReachTheStoreAndList() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { sessionList(session("a")) }
        connect(r)
        val st = r.model.store("a")
        st.attached = true
        r.link.emit(jsonObj("op" to "queue", "agentId" to "claude", "sessionId" to "a", "items" to listOf(jsonObj("id" to "claude:q1", "text" to "next", "imageCount" to 0, "fileCount" to 0, "at" to 1_000))))
        assertEquals(listOf(QueuedMessage("claude:q1", "next", 0)), st.queued)
        r.link.emit(jsonObj("op" to "shell", "agentId" to "claude", "sessionId" to "a", "running" to true))
        assertTrue(st.shellRunning)
        r.link.emit(jsonObj("op" to "session_flags", "agentId" to "claude", "sessionId" to "a", "autoApprove" to true))
        assertTrue(st.autoApprove)
        r.link.emit(jsonObj("op" to "session_info", "agentId" to "claude", "sessionId" to "a", "title" to "Renamed"))
        assertEquals("Renamed", st.title)
        assertEquals("Renamed", r.state.sessions[0].title)
        r.link.emit(jsonObj("op" to "session_locked", "agentId" to "claude", "sessionId" to "a", "lockedBy" to "cli"))
        assertEquals("cli", st.lockedBy)
        assertFalse(st.attached)
        assertEquals("cli", r.state.sessions[0].lockedBy)
        // unlocked while on screen: reloads
        r.link.on("bridge/attach") { attachResult() }
        r.model.visibleSessionId = "a"
        r.link.emit(jsonObj("op" to "session_unlocked", "agentId" to "claude", "sessionId" to "a")); runCurrent()
        assertNull(st.lockedBy)
        assertNull(r.state.sessions[0].lockedBy)
        assertEquals(1, r.link.callsOf("bridge/attach").size)
    }

    @Test fun quotaFramesAndAgentFramesUpdateState() = runTest {
        val r = Rig(this)
        connect(r)
        r.link.emit(jsonObj("op" to "quota", "agentId" to "claude", "quota" to jsonObj("pools" to listOf(jsonObj("id" to "3p", "label" to "3p", "buckets" to listOf(jsonObj("id" to "x", "window" to "weekly", "remainingFraction" to 0.1)), "countsInSummary" to true)), "fetchedAt" to 1_000_000L)))
        assertEquals("3p", r.state.tightestPool!!.id)
        assertEquals(null, r.state.quotaErrors["claude"])
        // a push the app cannot read is shown as that agent's quota error, not read with defaults
        r.link.emit(jsonObj("op" to "quota", "agentId" to "claude", "quota" to jsonObj("pools" to listOf(jsonObj("id" to "3p")))))
        assertEquals("3p", r.state.tightestPool!!.id)
        assertTrue(r.state.quotaErrors["claude"] != null)
        val down = agent("claude", "Claude Code", state = AgentState.Down, error = AgentProblem(AgentProblemKind.StartFailed, detail = "ssh failed"))
        r.link.emit(push("agent", AgentPush("claude", down).toProtocolJson()))
        assertEquals("down", r.state.agent("claude")!!.state)
        assertEquals(AgentProblemKind.StartFailed, r.state.agent("claude")!!.error?.kind)
        assertEquals("ssh failed", r.state.agent("claude")!!.error?.detail)
        // one that does not match its type is not read with defaults
        r.link.emit(jsonObj("op" to "agent", "agentId" to "agy", "agent" to jsonObj("id" to "agy", "state" to "down")))
        assertEquals(Issue.ProtocolMismatch, r.state.sessionsError?.issue)
        assertFalse(r.state.isReady("claude"))
        assertTrue(r.state.isReady("agy"))
    }

    @Test fun unreadFollowsTheBridgesReadMarksOnEveryDevice() = runTest {
        val r = Rig(this, InMemorySettingsStore(Settings(host = "h", token = "t")))
        r.link.on("session/list") { sessionList(
            session("a", turnEndedAt = 900_000L, seenAt = 800_000L),
            session("b", turnEndedAt = 100_000L, seenAt = 200_000L)) }
        connect(r)
        fun row(id: String) = r.state.sessions.first { it.id == id }
        assertTrue(r.model.isUnread(row("a")))
        assertFalse(r.model.isUnread(row("b")))   // read (on some device) after its turn ended
        r.model.markSeen("a"); runCurrent()
        assertFalse(r.model.isUnread(row("a")))
        assertEquals(listOf("a" to false), r.link.callsOf("bridge/read").map { it["sessionId"].string to it["unread"].bool })
        r.model.markSeen("a"); runCurrent()
        assertEquals(1, r.link.callsOf("bridge/read").size)   // already read: nothing to tell the others
        r.model.setUnread("b", true); runCurrent()
        assertTrue(r.model.isUnread(row("b")))
        assertEquals("b" to true, r.link.callsOf("bridge/read").last().let { it["sessionId"].string to it["unread"].bool })
        // what another device did reaches this one
        r.link.emit(jsonObj("op" to "read", "sessionId" to "b", "seenAt" to 950_000L, "markedUnread" to false))
        assertFalse(r.model.isUnread(row("b")))
        r.link.emit(jsonObj("op" to "read", "sessionId" to "a", "seenAt" to 950_000L, "markedUnread" to true))
        assertTrue(r.model.isUnread(row("a")))
        // a turn's end is stamped with the bridge's clock, the one read marks use
        r.link.emit(turnFrame("sessionId" to "b", "running" to true))
        r.link.emit(turnFrame("sessionId" to "b", "running" to false, "stopReason" to "end_turn", "turnEndedAt" to 990_000L))
        assertEquals(990_000L, row("b").turnEndedAtMs)
        assertTrue(r.model.isUnread(row("b")))
        r.model.setDraft("hello", "a"); runCurrent()
        assertEquals("hello", r.settings.value.drafts["a"])
        r.model.setDraft("  ", "a"); runCurrent()
        assertTrue(r.settings.value.drafts.isEmpty())
    }

    @Test fun aChatOpenedBeforeTheListKnewItsTurnEndedIsReadOnceTheListArrives() = runTest {
        val r = Rig(this, InMemorySettingsStore(Settings(host = "h", token = "t")))
        r.link.on("session/list") { sessionList(session("a", turnEndedAt = 100_000L, seenAt = 200_000L)) }
        connect(r)
        r.model.visibleSessionId = "a"
        r.model.sceneChanged(true); runCurrent()
        assertTrue(r.link.callsOf("bridge/read").isEmpty())   // nothing unread yet, as far as this device knows
        val newer = session("a", turnEndedAt = 300_000L, seenAt = 200_000L)
        r.link.emit(jsonObj("op" to "sessions", "sessions" to listOf(newer), "failed" to emptyList<String>())); runCurrent()
        assertEquals(1, r.link.callsOf("bridge/read").size)
        assertFalse(r.model.isUnread(r.state.sessions.single()))
        // marked unread by hand on another device: the next push leaves it so
        val marked = session("a", turnEndedAt = 300_000L, seenAt = 300_000L, markedUnread = true)
        r.link.emit(jsonObj("op" to "sessions", "sessions" to listOf(marked), "failed" to emptyList<String>())); runCurrent()
        assertEquals(1, r.link.callsOf("bridge/read").size)
        assertTrue(r.model.isUnread(r.state.sessions.single()))
    }

    // MARK: attach

    private fun attachResult(events: List<JsonElement> = emptyList(), reset: Boolean = true, running: Boolean = false, extra: Map<String, Any?> = emptyMap()) = jsonObj(
        "sessionId" to "a", "cwd" to "/Users/me/proj", "epoch" to "e1", "lastSeq" to events.size, "reset" to reset, "events" to events,
        "running" to running, "subagents" to 0, "lastStopReason" to "end_turn", "bytesPerToken" to 4.0, "title" to "Attached", "autoApprove" to false,
        "phoneUse" to false, "extensions" to emptyList<String>(),
        "queue" to listOf(jsonObj("id" to "claude:q1", "text" to "queued", "imageCount" to 0, "fileCount" to 1, "at" to 1_000)),
        "configOptions" to listOf(jsonObj("id" to "model", "category" to "model", "name" to "Model", "currentValue" to "m1", "options" to listOf(jsonObj("value" to "m1", "name" to "M1")))),
        "modes" to jsonObj("currentModeId" to "default", "availableModes" to listOf(jsonObj("id" to "default", "name" to "Manual"))),
        "availableCommands" to listOf(jsonObj("name" to "review", "description" to "r")),
        "pending" to listOf(permission("claude:5", "a")),
        *extra.toList().toTypedArray())

    @Test fun aConversationInADesktopsFolderKeepsThatFolder() = runTest {
        val r = Rig(this)
        r.link.on("bridge/attach") { attachResult() }
        connect(r)
        val st = r.model.store("a")
        val workspace = dev.leash.personal.core.protocol.SessionWorkspaceRef(peerId = "pc", root = "C:\\Users\\me\\app")
        r.model.applySessions(listOf(SessionSummary("a", "agy", workspace.root, null, 1L, false, 0, workspace = workspace)), emptySet())
        assertEquals(workspace.root, st.cwd)
        r.model.attach(st)
        assertEquals("not the agent's own folder on the bridge", workspace.root, st.cwd)
    }

    @Test fun attachLoadsTheTranscriptAndSessionState() = runTest {
        val r = Rig(this)
        r.link.on("bridge/attach") { attachResult(listOf(
            jsonObj("seq" to 1, "update" to jsonObj("sessionUpdate" to "user_message_chunk", "content" to jsonObj("type" to "text", "text" to "hi"), "messageId" to "u1", "_meta" to jsonObj("leash" to jsonObj("synthetic" to true)))),
            jsonObj("seq" to 2, "update" to jsonObj("sessionUpdate" to "agent_message_chunk", "content" to jsonObj("type" to "text", "text" to "hello"), "messageId" to "m1")))) }
        connect(r)
        val st = r.model.store("a")
        st.cwd = "/Users/me/proj"
        r.model.attach(st)
        assertEquals(2, st.entries.size)
        assertEquals("e1", st.epoch)
        assertEquals(2, st.lastSeq)
        assertEquals("Attached", st.title)
        assertTrue(st.attached)
        assertFalse(st.loading)
        assertEquals("M1", st.modelOption!!.currentName)
        assertEquals("default", st.currentMode)
        assertEquals(listOf("review"), st.commands.map { it.name })
        assertEquals(listOf(QueuedMessage("claude:q1", "queued", 0, 1)), st.queued)
        assertTrue("claude:5" in r.state.pending)
        val sent = r.link.callsOf("bridge/attach").single()
        assertEquals(0, sent["sinceSeq"].int)
        assertEquals("agy", sent["agent"].string)
        assertEquals("/Users/me/proj", sent["cwd"].string)
    }

    @Test fun attachingFetchesNoImageAndCountsForTheRetryOfFailedOnes() = runTest {
        val r = Rig(this)
        connect(r)
        r.link.on("bridge/attach") { attachResult(listOf(jsonObj("seq" to 1, "update" to jsonObj("sessionUpdate" to "user_message_chunk", "messageId" to "u",
            "content" to jsonObj("type" to "image", "mimeType" to "image/png", "ref" to "m_1", "size" to 2))))) }
        val st = r.model.store("a").also { it.agent = "claude" }
        val before = r.model.attachGeneration.value
        r.model.attach(st); runCurrent()
        assertEquals(before + 1, r.model.attachGeneration.value)
        assertTrue(r.link.callsOf("bridge/media").isEmpty())
        r.link.on("bridge/media") { MediaChunk("m_1", "image/png", 0, 4, "AQI=").toProtocolJson() }
        assertEquals(listOf<Byte>(1, 2), r.model.images.load("m_1", "a", "claude").toList())
        val p = r.link.callsOf("bridge/media").single()
        assertEquals(listOf("a", "m_1", "claude"), listOf(p["sessionId"].string, p["ref"].string, p["agent"].string))
        assertEquals(0, p["offset"].int)
    }

    @Test fun reattachAsksOnlyForMissedEventsAndAppliesThemWithoutReset() = runTest {
        val r = Rig(this)
        var n = 0
        r.link.on("bridge/attach") {
            if (n++ == 0) attachResult(listOf(jsonObj("seq" to 1, "update" to jsonObj("sessionUpdate" to "agent_message_chunk", "content" to jsonObj("type" to "text", "text" to "a"), "messageId" to "m"))))
            else attachResult(listOf(jsonObj("seq" to 2, "update" to jsonObj("sessionUpdate" to "agent_message_chunk", "content" to jsonObj("type" to "text", "text" to "b"), "messageId" to "m"))), reset = false, extra = mapOf("lastSeq" to 2))
        }
        connect(r)
        val st = r.model.store("a")
        r.model.attach(st)
        r.model.attach(st)
        assertEquals("ab", (st.entries.single() as ChatEntry.Message).item.text)
        val second = r.link.callsOf("bridge/attach")[1]
        assertEquals(1, second["sinceSeq"].int)
        assertEquals("e1", second["epoch"].string)
    }

    @Test fun anAttachLockedElsewhereRecordsTheHolder() = runTest {
        val r = Rig(this)
        r.link.on("session/list") { sessionList(session("a")) }
        r.link.on("bridge/attach") { throw BridgeError.lockedElsewhere("claude-desktop") }
        connect(r)
        val st = r.model.store("a")
        r.model.attach(st)
        assertEquals("claude-desktop", st.lockedBy)
        assertFalse(st.attached)
        assertNull(st.loadError)
        assertEquals("claude-desktop", r.state.sessions[0].lockedBy)
    }

    @Test fun anAttachFailureSetsLoadError() = runTest {
        val r = Rig(this)
        r.link.on("bridge/attach") { throw BridgeError(-32603, "agent cannot load") }
        connect(r)
        val st = r.model.store("a")
        r.model.attach(st)
        assertEquals(Problem("agent cannot load"), st.loadError)
        assertFalse(st.loading)
        assertFalse(st.attaching)
    }

    @Test fun updatesIngestLiveAndAnEpochChangeTriggersAResync() = runTest {
        val r = Rig(this)
        r.link.on("bridge/attach") { attachResult() }
        connect(r)
        val st = r.model.store("a")
        r.model.attach(st)
        r.link.emit(jsonObj("op" to "update", "agentId" to "claude", "sessionId" to "a", "epoch" to "e1", "seq" to 1, "update" to jsonObj("sessionUpdate" to "agent_message_chunk", "content" to jsonObj("type" to "text", "text" to "live"))))
        assertEquals("live", (st.entries.single() as ChatEntry.Message).item.text)
        r.link.emit(jsonObj("op" to "update", "agentId" to "claude", "sessionId" to "other", "epoch" to "e1", "seq" to 1, "update" to jsonObj()))   // not watched: ignored
        val before = r.link.callsOf("bridge/attach").size
        r.link.emit(jsonObj("op" to "update", "agentId" to "claude", "sessionId" to "a", "epoch" to "e2", "seq" to 9, "update" to jsonObj("sessionUpdate" to "agent_message_chunk", "content" to jsonObj("type" to "text", "text" to "x"))))
        runCurrent()
        assertEquals(before + 1, r.link.callsOf("bridge/attach").size)
        assertEquals("e1", r.link.callsOf("bridge/attach").last()["epoch"].string)   // the bridge decides: a different epoch means reset
    }

    @Test fun readyReattachesWhatWasAttached() = runTest {
        val r = Rig(this)
        r.link.on("bridge/attach") { attachResult() }
        connect(r)
        val st = r.model.store("a")
        r.model.attach(st)
        r.link.emit(readyFrame()); runCurrent()
        assertEquals(2, r.link.callsOf("bridge/attach").size)
    }

    @Test fun anAttachWhileAttachingIsCoalescedIntoOneFollowUp() = runTest {
        val r = Rig(this)
        val gate = CompletableDeferred<Unit>()
        r.link.on("bridge/attach") { gate.await(); attachResult() }
        connect(r)
        val st = r.model.store("a")
        val a = kotlinx.coroutines.CoroutineScope(coroutineContext).launch { r.model.attach(st) }
        runCurrent()
        r.model.attach(st)
        assertTrue(st.reattachNeeded)
        gate.complete(Unit)
        runCurrent()
        a.join()
        assertEquals(2, r.link.callsOf("bridge/attach").size)
    }

    @Test fun watchersKeepTheConversationAttachedUntilTheLastViewLeaves() = runTest {
        val r = Rig(this)
        r.link.on("bridge/attach") { attachResult() }
        r.link.on("bridge/detach") { jsonObj("ok" to true) }
        connect(r)
        val st = r.model.store("a")
        r.model.attach(st)
        r.model.watch(st)
        assertEquals("a", r.model.visibleSessionId)
        r.model.unwatch(st)
        r.model.watch(st)   // a push to a subagent view and back: no detach
        advanceTimeBy(700); runCurrent()
        assertTrue(st.attached)
        r.model.unwatch(st)
        advanceTimeBy(700); runCurrent()
        assertFalse(st.attached)
        assertNull(r.model.visibleSessionId)
        assertEquals("a", r.link.callsOf("bridge/detach").single()["sessionId"].string)
    }

    /** Opens a conversation like the chat view, and leaves it again. */
    private suspend fun TestScope.visit(r: Rig, id: String): ChatStore {
        val st = r.model.store(id)
        if (!st.attached) r.model.attach(st)
        r.model.watch(st)
        r.model.unwatch(st)
        advanceTimeBy(700); runCurrent()
        return st
    }

    private fun leavingRig(scope: TestScope) = Rig(scope).also { r ->
        r.link.on("bridge/attach") { attachResult() }
        r.link.on("bridge/detach") { jsonObj("ok" to true) }
    }

    @Test fun onlyTheConversationsLeftLastKeepTheirTranscripts() = runTest {
        val r = leavingRig(this)
        connect(r)
        val kept = AppModel.KEPT_TRANSCRIPTS
        val visited = (0..<kept * 3).associate { "s$it" to visit(r, "s$it") }
        assertEquals(kept, r.model.stores.size)
        assertEquals((kept * 2..<kept * 3).map { "s$it" }.toSet(), r.model.stores.keys)
        // going back to one of them is instant and makes it the latest
        val first = "s${kept * 2}"
        assertSame(visited[first], visit(r, first))
        visit(r, "new")
        assertSame(visited[first], r.model.existingStore(first))
        assertNull(r.model.existingStore("s${kept * 2 + 1}"))
        // an older one starts afresh and is loaded again
        val again = visit(r, "s0")
        assertNotSame(visited["s0"], again)
        assertEquals(0, r.link.callsOf("bridge/attach").last { it["sessionId"].string == "s0" }["sinceSeq"].int)
    }

    @Test fun aConversationInUseKeepsItsTranscript() = runTest {
        val r = leavingRig(this)
        connect(r)
        val open = r.model.store("open")
        r.model.attach(open)
        r.model.watch(open)
        val asked = visit(r, "asked").also { it.sideQuestions = listOf(SideQuestion(question = "why?")) }
        val lane = r.model.store("lane")   // a lane of a race: attached without a view
        r.model.attach(lane)
        repeat(AppModel.KEPT_TRANSCRIPTS * 2) { visit(r, "s$it") }
        assertSame(open, r.model.existingStore("open"))
        assertSame(asked, r.model.existingStore("asked"))
        assertSame(lane, r.model.existingStore("lane"))
        r.model.detach(lane)
        asked.sideQuestions = emptyList()
        repeat(AppModel.KEPT_TRANSCRIPTS) { visit(r, "t$it") }
        assertNull(r.model.existingStore("lane"))
        assertNull(r.model.existingStore("asked"))
    }

    @Test fun theBootOfTheBridgeReachesTheLink() = runTest {
        val r = Rig(this)
        connect(r)
        assertEquals("b1", r.link.boot)
    }

    // MARK: sending

    private fun promptParams(r: Rig) = r.link.callsOf("session/prompt").single()

    @Test fun sendingWhileIdleDrawsAnEchoAndStartsATurn() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.opened("a")
        st.agent = "claude"
        r.link.on("session/prompt") { jsonObj("stopReason" to "end_turn") }
        r.model.send(st, "hello", listOf(byteArrayOf(1, 2)))
        assertTrue(st.running)
        val bubble = st.outgoing.single()
        assertEquals("hello", bubble.item.text)
        assertEquals(1, bubble.item.images.size)
        assertTrue(bubble.underWay && bubble.opensTurn)
        assertTrue("a" in r.state.running)
        assertEquals(listOf("a"), r.hooks.started)
        runCurrent()
        val p = promptParams(r)
        assertEquals("claude", p["agent"].string)
        assertEquals(listOf("text", "image"), p["prompt"].array!!.map { it["type"].string })
        assertEquals("AQI=", p["prompt"][1]["data"].string)
        assertNull(p["steer"])
        assertEquals(bubble.id, p["id"].string)
        assertNull(p["after"])   // the user just sent it: it goes in any case
    }

    @Test fun aMessageThatTheBridgeQueuedShowsNoBubble() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.opened("a")
        r.link.on("session/prompt") { jsonObj("outcome" to "queued", "id" to "q1") }
        r.model.send(st, "hello")
        runCurrent()
        assertTrue(st.outgoing.isEmpty())
    }

    @Test fun midTurnSendHasNoBubbleAndSteerIsPassedThrough() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.opened("a")
        st.running = true
        r.link.on("session/prompt") { jsonObj("outcome" to "steered") }
        r.model.send(st, "more", steer = true)
        assertTrue(st.outgoing.isEmpty())
        runCurrent()
        assertEquals(true, promptParams(r)["steer"].bool)
        assertTrue(r.hooks.started.isEmpty())
    }

    @Test fun lockedElsewhereReturnsTheDraftAndStopsTheTurn() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.opened("a")
        r.model.watch(st)
        r.link.on("session/prompt") { throw BridgeError.lockedElsewhere("cli") }
        r.model.send(st, "hello", attachments = listOf(jsonObj("type" to "resource_link", "uri" to "file:///x/a.txt", "name" to "a.txt")))
        runCurrent()
        assertTrue(st.outgoing.isEmpty())
        assertFalse(st.running)
        assertFalse("a" in r.state.running)
        assertEquals("cli", st.lockedBy)
        assertEquals("hello\n[@a.txt](file:///x/a.txt)", r.model.takeBack(st)!!.text)
        assertTrue(r.model.outbox.items.isEmpty() && st.outgoing.isEmpty())
        assertEquals(listOf("a"), r.hooks.aborted)
    }

    @Test fun changedElsewhereReloadsThenResendsOnce() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.opened("a")
        var tries = 0
        r.link.on("session/prompt") { if (tries++ == 0) throw BridgeError(BridgeError.CHANGED_ELSEWHERE, "changed") else CompletableDeferred<JsonElement>().await() }
        r.link.on("bridge/attach") { attachResult() }
        r.model.send(st, "hello")
        runCurrent()
        assertEquals(2, r.link.callsOf("session/prompt").size)
        assertEquals(1, r.link.callsOf("session/prompt").map { it["id"].string }.toSet().size)
        assertEquals(1, r.link.callsOf("bridge/attach").size)
        assertTrue(st.attached)
        assertTrue(st.outgoing.single().underWay)
        assertTrue(st.running)
    }

    @Test fun aSecondChangedElsewhereDoesNotLoop() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.opened("a")
        r.model.watch(st)
        r.link.on("session/prompt") { throw BridgeError(BridgeError.CHANGED_ELSEWHERE, "changed") }
        r.link.on("bridge/attach") { attachResult() }
        r.model.send(st, "hello")
        runCurrent()
        assertEquals(2, r.link.callsOf("session/prompt").size)
        assertEquals(Problem("changed"), st.composerError)
        assertEquals("hello", r.model.takeBack(st)!!.text)
    }

    @Test fun aRefusedSendPutsTheDraftBackWithTheError() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.opened("a")
        r.model.watch(st)
        r.link.on("session/prompt") { throw BridgeError(-32000, "agent is down") }
        r.model.send(st, "hello")
        runCurrent()
        assertTrue(st.outgoing.isEmpty())
        assertFalse(st.running)
        assertEquals("hello", r.model.takeBack(st)!!.text)
        assertEquals(Problem("agent is down"), st.composerError)
        assertTrue(Haptic.Error in r.hooks.haptics)
    }

    @Test fun aRefusedSendPutsPicturesAndFilesBackToo() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.opened("a")
        r.model.watch(st)
        r.link.on("bridge/upload") { throw BridgeError(-32000, "disk full") }
        r.model.send(st, "hello", listOf(byteArrayOf(1)), files = listOf(PendingFile("a.txt", byteArrayOf(2))))
        // the file is encoded on another thread
        for (n in 1..500) { runCurrent(); if (st.givenBack.isNotEmpty()) break; Thread.sleep(10) }
        assertTrue(r.link.callsOf("session/prompt").isEmpty())
        val back = r.model.takeBack(st)!!
        assertEquals("hello", back.text)
        assertEquals(1, back.images.size)
        assertEquals(listOf("a.txt"), back.files.map { it.name })
        assertTrue(st.outgoing.isEmpty())
        assertFalse(st.running)
    }

    @Test fun aDroppedConnectionKeepsTheMessageWaiting() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.opened("a")
        r.link.on("session/prompt") { throw BridgeError(BridgeError.CLOSED, "Connection closed") }
        r.model.send(st, "hello")
        runCurrent()
        assertEquals(OutboxItem.State.Waiting, st.outgoing.single().state)
        assertFalse(st.running)
        assertNull(st.composerError)
    }

    @Test fun emptySendsAreIgnored() = runTest {
        val r = Rig(this)
        connect(r)
        r.model.send(r.model.store("a"), "")
        runCurrent()
        assertTrue(r.link.callsOf("session/prompt").isEmpty())
    }

    @Test fun sendQueuedSteersWithAnEmptyPrompt() = runTest {
        val r = Rig(this)
        connect(r, readyFrame())
        val st = r.opened("a")
        st.agent = "claude"; st.attached = true
        st.queued = listOf(QueuedMessage("q1", "x", 0))
        r.model.sendQueued(st)
        runCurrent()
        val p = promptParams(r)
        assertEquals(0, p["prompt"].array!!.size)
        assertEquals(true, p["steer"].bool)
        assertFalse(p["id"].string.isNullOrEmpty())
        assertTrue(st.running)
    }

    // MARK: queue, undo

    @Test fun unqueueReturnsTheTextImagesAndFileLinksToTheComposer() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.model.store("a")
        r.model.watch(st)
        st.queued = listOf(QueuedMessage("q1", "x", 1))
        r.link.on("bridge/unqueue") { jsonObj("id" to "q1", "prompt" to listOf(jsonObj("type" to "text", "text" to "later"),
            jsonObj("type" to "image", "data" to "AQI="), jsonObj("type" to "resource_link", "uri" to "file:///x/a.txt", "name" to "a.txt"))) }
        r.model.unqueue(st, st.queued[0])
        assertTrue(st.queued.isEmpty())
        runCurrent()
        val back = r.model.takeBack(st)!!
        assertEquals("later\n[@a.txt](file:///x/a.txt)", back.text)
        assertEquals(1, back.images.size)
    }

    @Test fun anUnqueueOfAMessageThatAlreadyWentOutIsQuiet() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.model.store("a")
        st.queued = listOf(QueuedMessage("q1", "x", 0))
        r.link.on("bridge/unqueue") { throw BridgeError(BridgeError.ALREADY_SENT, "sent") }
        r.model.unqueue(st, st.queued[0]); runCurrent()
        assertNull(st.composerError)
        assertTrue(st.givenBack.isEmpty() && r.model.outbox.items.isEmpty())
    }

    @Test fun removeThenUndoPutsTheMessageBackWhereItWas() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.model.store("a")
        val q = listOf(QueuedMessage("q1", "one", 0), QueuedMessage("q2", "two", 0), QueuedMessage("q3", "three", 0))
        st.queued = q
        val blocks = listOf(jsonObj("type" to "text", "text" to "two"))
        r.link.on("bridge/unqueue") { jsonObj("id" to "q2", "prompt" to blocks) }
        r.link.on("bridge/requeue") { jsonObj("id" to "q2", "index" to 1) }
        r.model.removeQueued(st, q[1])
        assertEquals(listOf("q1", "q3"), st.queued.map { it.id })
        assertEquals(q[1], st.removedQueued!!.message)
        r.model.undoRemoveQueued(st)   // before the removal's answer even arrived
        assertEquals(listOf("q1", "q2", "q3"), st.queued.map { it.id })
        assertNull(st.removedQueued)
        runCurrent()
        val rq = r.link.callsOf("bridge/requeue").single()
        assertEquals("q2", rq["id"].string)
        assertEquals(1, rq["index"].int)
        assertEquals(blocks, rq["prompt"].array)
        assertEquals(listOf("q1", "q2", "q3"), st.queued.map { it.id })
    }

    @Test fun undoOfAMessageThatAlreadyWentOutDropsTheRow() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.model.store("a")
        val q = listOf(QueuedMessage("q1", "one", 0))
        st.queued = q
        r.link.on("bridge/unqueue") { throw BridgeError(BridgeError.ALREADY_SENT, "sent") }
        r.model.removeQueued(st, q[0]); runCurrent()
        assertNull(st.removedQueued)   // nothing to undo
        r.model.undoRemoveQueued(st)
        assertTrue(st.queued.isEmpty())
    }

    @Test fun theUndoWindowEnds() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.model.store("a")
        st.queued = listOf(QueuedMessage("q1", "one", 0))
        r.link.on("bridge/unqueue") { jsonObj("id" to "q1", "prompt" to listOf(jsonObj("type" to "text", "text" to "one"))) }
        r.model.removeQueued(st, st.queued[0]); runCurrent()
        assertNotNull(st.removedQueued)
        advanceTimeBy(4_100); runCurrent()
        assertNull(st.removedQueued)
    }

    // MARK: answering, config, misc calls

    @Test fun permissionAndElicitationAnswersUseTheBridgeShapes() = runTest {
        val r = Rig(this)
        connect(r, readyFrame(pending = listOf(permission("claude:1", "a"), permission("claude:2", "a"))))
        val p1 = r.state.pending["claude:1"]!!
        r.model.answerPermission(p1, "allow", "allow_once")
        assertEquals("selected", r.link.replies[0].second["outcome"]["outcome"].string)
        assertEquals("allow", r.link.replies[0].second["outcome"]["optionId"].string)
        assertFalse("claude:1" in r.state.pending)
        r.model.answerPermission(r.state.pending["claude:2"]!!, null)
        assertEquals("cancelled", r.link.replies[1].second["outcome"]["outcome"].string)
        r.link.emit(jsonObj("op" to "request", "agentId" to "claude", "key" to "claude:3", "method" to "elicitation/create", "sessionId" to "a", "createdAt" to 1_000, "params" to jsonObj("message" to "Which?")))
        r.model.answerElicitation(r.state.pending["claude:3"]!!, "accept", mapOf("answer" to j("A")))
        assertEquals("accept", r.link.replies[2].second["action"].string)
        assertEquals("A", r.link.replies[2].second["content"]["answer"].string)
        assertTrue(r.state.pending.isEmpty())
    }

    @Test fun aReplyThatCannotBeSentKeepsTheRequest() = runTest {
        val r = Rig(this)
        connect(r, readyFrame(pending = listOf(permission("claude:1", "a"))))
        r.link.replyFails = true
        r.model.answerPermission(r.state.pending["claude:1"]!!, "allow")
        assertTrue("claude:1" in r.state.pending)
        assertTrue(Haptic.Error in r.hooks.haptics)
    }

    @Test fun confirmedAnswersMapTheirOutcomes() = runTest {
        val r = Rig(this)
        connect(r, readyFrame(pending = listOf(permission("claude:1", "a"), permission("claude:2", "a"), permission("claude:3", "a"))))
        assertEquals(RemoteOutcome.Done, r.model.answer("claude:1", "allow"))
        assertEquals(RemoteOutcome.AlreadyAnswered, r.model.answer("claude:404", "allow"))
        r.link.on("reply!") { throw BridgeError(BridgeError.ALREADY_RESOLVED, "resolved") }
        assertEquals(RemoteOutcome.AlreadyAnswered, r.model.answer("claude:2", "allow"))
        assertFalse("claude:2" in r.state.pending)
        r.link.on("reply!") { throw BridgeError(BridgeError.TIMEOUT, "timeout") }
        assertEquals(RemoteOutcome.BridgeUnreachable, r.model.answer("claude:3", "allow"))
    }

    @Test fun answerWhileDisconnectedReportsUnreachable() = runTest {
        val r = Rig(this)
        r.model.start(); runCurrent()
        assertEquals(RemoteOutcome.BridgeUnreachable, r.model.answer("k", "x"))
        assertTrue(r.link.ensures > 0)
    }

    @Test fun approveAllConfirmationIsAskedOnceAndRemembered() = runTest {
        val r = Rig(this)
        r.model.start(); runCurrent()
        assertTrue(r.model.needsApproveAllConfirmation("turbo"))
        assertTrue(r.model.needsApproveAllConfirmation("bypassPermissions"))
        assertFalse(r.model.needsApproveAllConfirmation("plan"))
        r.model.confirmApproveAll("turbo"); runCurrent()
        assertFalse(r.model.needsApproveAllConfirmation("turbo"))
        assertTrue(r.model.needsApproveAllConfirmation("bypassPermissions"))
        assertTrue(r.settings.value.turboConfirmed)
        assertFalse(r.settings.value.bypassConfirmed)
    }

    @Test fun isProjectCoordinatorDistinguishesCoordinatorTaskAndOrdinary() {
        val board = ProjectsBoard(
            projects = listOf(
                Project(
                    id = "p1",
                    name = "Leash",
                    tint = ProjectTint.Indigo,
                    agent = "claude",
                    cwd = "/Users/me/Leash",
                    workspace = null,
                    coordinator = ProjectCoordinator(
                        sessionId = "s-coord",
                        since = 100L,
                        running = false,
                        pending = 0L,
                        step = "",
                        contextUsed = null,
                        contextSize = null,
                        crowded = false,
                        earlier = listOf(ProjectPastSession("claude", "s-coord-old", 50L, 100L)),
                        error = null,
                    ),
                    tasks = listOf(
                        ProjectTask(
                            id = "t1",
                            title = "Task 1",
                            agent = "claude",
                            sessionId = "s-task",
                            earlier = emptyList(),
                            status = ProjectTaskStatus.Working,
                            statusAt = 100L,
                            wait = null,
                            running = true,
                            step = "",
                            summary = null,
                            isolation = ProjectIsolation.Shared,
                            worktree = null,
                            handoff = null,
                            outputs = emptyList(),
                            spans = emptyList(),
                            stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
                            createdAt = 100L,
                            updatedAt = 100L,
                        ),
                    ),
                    counts = ProjectCounts(1, 0, 0, 0),
                    stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
                    context = ProjectContextInfo(1, 0, "", null, null),
                    reports = emptyList(),
                    wakes = ProjectWakes(true, 0, 12, false),
                    createdAt = 100L,
                    updatedAt = 100L,
                ),
            ),
            archived = emptyList(),
            waiting = 0L,
            updatedAt = 100L,
        )
        val fromBoard = AppState(projectsBoard = board)
        assertTrue(fromBoard.isProjectCoordinator("s-coord"))
        assertFalse(fromBoard.isProjectCoordinator("s-coord-old"))
        assertFalse(fromBoard.isProjectCoordinator("s-task"))
        assertFalse(fromBoard.isProjectCoordinator("s-ordinary"))
        assertFalse(fromBoard.isProjectCoordinator(""))

        val fromSessions = AppState(
            sessions = listOf(
                SessionSummary("s-coord", "claude", "/p", null, 0L, false, 0, project = SessionProjectRef("p1", "Leash", taskId = null, earlier = false, archived = false)),
                SessionSummary("s-coord-old", "claude", "/p", null, 0L, false, 0, project = SessionProjectRef("p1", "Leash", taskId = null, earlier = true, archived = false)),
                SessionSummary("s-archived", "claude", "/p", null, 0L, false, 0, project = SessionProjectRef("p2", "Old", taskId = null, earlier = false, archived = true)),
                SessionSummary("s-task", "claude", "/p", null, 0L, false, 0, project = SessionProjectRef("p1", "Leash", taskId = "t1", earlier = false, archived = false)),
                SessionSummary("s-ordinary", "claude", "/p", null, 0L, false, 0, project = null),
            ),
        )
        assertTrue(fromSessions.isProjectCoordinator("s-coord"))
        assertFalse(fromSessions.isProjectCoordinator("s-coord-old"))
        assertFalse(fromSessions.isProjectCoordinator("s-archived"))
        assertFalse(fromSessions.isProjectCoordinator("s-task"))
        assertFalse(fromSessions.isProjectCoordinator("s-ordinary"))
    }

    @Test fun configModeAndAutoApproveCalls() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.model.store("a")
        st.agent = "agy"
        st.setConfigOptions(parseJson("""[{"id":"mode","category":"mode","name":"Mode","currentValue":"default","options":[{"value":"default","name":"Default"},{"value":"auto","name":"Auto"}]}]"""))
        r.link.on("session/set_config_option") { jsonObj("configOptions" to listOf(jsonObj("id" to "mode", "category" to "mode", "currentValue" to "auto", "options" to listOf(jsonObj("value" to "auto", "name" to "Auto"))))) }
        r.model.choose("turbo", st)   // agy: auto mode plus bridge-side auto approval
        assertTrue(st.autoApprove)
        runCurrent()
        assertEquals(true, r.link.callsOf("bridge/setAutoApprove").single()["enabled"].bool)
        val c = r.link.callsOf("session/set_config_option").single()
        assertEquals("mode", c["configId"].string)
        assertEquals("auto", c["value"].string)
        assertEquals("auto", st.modeOption!!.current.string)
        assertTrue(Haptic.Heavy in r.hooks.haptics)
        // claude has no turbo: the mode id goes through as it is
        val cl = r.model.store("c")
        cl.agent = "claude"
        cl.setModes(parseJson("""{"currentModeId":"default","availableModes":[{"id":"default","name":"Manual"},{"id":"plan","name":"Plan"}]}"""))
        r.link.on("session/set_mode") { jsonObj() }
        r.model.choose("plan", cl); runCurrent()
        assertEquals("plan", r.link.callsOf("session/set_mode").single()["modeId"].string)
        assertEquals("plan", cl.currentMode)
        assertTrue(AppModel.approvesAll("bypassPermissions"))
    }

    @Test fun aChoiceTheBridgeDidNotTakeIsNotShown() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.model.store("a")
        st.agent = "agy"
        st.setConfigOptions(parseJson("""[{"id":"mode","category":"mode","name":"Mode","currentValue":"default","options":[{"value":"default","name":"Default"},{"value":"auto","name":"Auto"}]}]"""))
        r.link.on("session/set_config_option") { throw BridgeError(-32603, "no") }
        r.link.on("bridge/setAutoApprove") { throw BridgeError(-32603, "no") }
        r.model.choose("turbo", st)
        assertTrue(st.autoApprove)
        runCurrent()
        assertFalse(st.autoApprove)
        assertEquals("default", st.modeOption!!.current.string)
        assertTrue(st.composerError != null)
    }

    @Test fun newSessionRegistersTheStoreAndTheRow() = runTest {
        val r = Rig(this)
        connect(r)
        r.link.on("session/new") { jsonObj("sessionId" to "n1", "epoch" to "e9", "lastSeq" to 0, "configOptions" to emptyList<Any>()) }
        val id = r.model.newSession("/Users/me/proj", "claude")
        assertEquals("n1", id)
        val st = r.model.existingStore("n1")!!
        assertTrue(st.attached)
        assertEquals("claude", st.agent)
        assertEquals("e9", st.epoch)
        assertEquals("n1", r.state.sessions[0].id)
    }

    @Test fun shellRunsOnceAndReportsFailures() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.model.store("a")
        r.link.on("bridge/shell") { ShellResult(2, timedOut = false, truncated = false, prompted = true).toProtocolJson() }
        r.model.runShell(st, "  echo “hi” — x ")
        assertTrue(st.shellRunning)
        r.model.runShell(st, "ls")   // already running
        runCurrent()
        assertEquals(1, r.link.callsOf("bridge/shell").size)
        assertEquals("echo \"hi\" -- x", r.link.callsOf("bridge/shell")[0]["command"].string)
        assertFalse(st.shellRunning)
        assertTrue(Haptic.Warning in r.hooks.haptics)
    }

    @Test fun sideQuestionsAreCappedAndResolve() = runTest {
        val r = Rig(this)
        connect(r)
        val st = r.model.store("a")
        r.link.on("bridge/btw") { p -> BtwAnswer(if (p["question"].string == "q2") "" else " answer ", 10).toProtocolJson() }
        r.model.askSideQuestion(st, "q1")
        r.model.askSideQuestion(st, "q2")
        r.model.askSideQuestion(st, "q3")
        r.model.askSideQuestion(st, "q4")   // over the cap
        assertEquals(3, st.sideQuestions.size)
        assertTrue(st.sideQuestions.all { it.pending })
        runCurrent()
        assertEquals("answer", st.sideQuestions[0].answer)
        assertEquals(Problem("No answer came back.", Issue.NoAnswer), st.sideQuestions[1].error)
        r.model.closeSideQuestion(st, st.sideQuestions[0].id)
        assertEquals(2, st.sideQuestions.size)
    }

    @Test fun browseAndReadFile() = runTest {
        val r = Rig(this)
        connect(r)
        r.link.on("bridge/browse") { BrowseResult("/Users/me", "/Users", true, listOf("a", "b"), listOf("x.md")).toProtocolJson() }
        r.link.on("bridge/readFile") { FileText("/x", 9, truncated = true, binary = false, text = "hello").toProtocolJson() }
        val b = r.model.browse(null, "claude")
        assertEquals(BrowseResult("/Users/me", "/Users", true, listOf("a", "b"), listOf("x.md")), b)
        assertEquals("claude", r.link.callsOf("bridge/browse")[0]["agent"].string)
        assertNull(r.link.callsOf("bridge/browse")[0]["path"])
        assertEquals(Triple("hello", true, false), r.model.readFile("/x"))
    }

    // MARK: phase 3: notifications, background, network

    @Test fun anOffScreenRequestTheNotifierDidNotAlertAboutIsNotReportedAsNoticed() = runTest {
        val r = Rig(this)
        r.hooks.alertRequests = false   // notifications off or the channel blocked: Bark must stay in charge
        connect(r)
        r.link.emit(permission("claude:9", "a")); runCurrent()
        assertEquals(listOf("claude:9" to false), r.hooks.requests)
        assertTrue(r.link.callsOf("bridge/noticed").isEmpty())
        r.link.emit(turnFrame("sessionId" to "a", "running" to true))
        r.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn")); runCurrent()
        assertTrue(r.link.callsOf("bridge/noticed").isEmpty())
    }

    @Test fun attendedDesktopAlertsOffScreenEvenWhenBridgeBroadcastsDeskAttendedAndNotInFront() = runTest {
        val r = Rig(this)
        r.hooks.alertRequests = true
        r.hooks.alertTurnEnds = true
        r.model.deskChanged(true, null)
        connect(r)
        // The bridge broadcasts {op: "desk", attended: true} to every client, including this desktop.
        r.link.emit(jsonObj("op" to "desk", "attended" to true)); runCurrent()
        assertTrue(r.state.deskAttended)
        assertEquals(true, r.state.localDeskAttended)
        assertTrue(r.state.alertsHere)

        // Backgrounded while user is at this PC: one alert per event.
        r.model.activityChanged(appActive = false, inView = false); runCurrent()
        r.link.emit(permission("claude:1", "a")); runCurrent()
        assertEquals(listOf("claude:1" to true), r.hooks.requests)
        r.link.emit(turnFrame("sessionId" to "a", "running" to true))
        r.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn", "agentId" to "claude")); runCurrent()
        assertEquals(listOf("a"), r.hooks.turnAlerts)
        assertEquals(2, r.link.callsOf("bridge/noticed").size)

        // In front at this PC: silent.
        r.model.activityChanged(appActive = true, inView = true); runCurrent()
        r.link.emit(permission("claude:2", "a")); runCurrent()
        r.link.emit(turnFrame("sessionId" to "a", "running" to true))
        r.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn", "agentId" to "claude")); runCurrent()
        assertEquals(listOf("claude:1" to true, "claude:2" to false), r.hooks.requests)
        assertEquals(listOf("a"), r.hooks.turnAlerts)
        assertEquals(2, r.link.callsOf("bridge/noticed").size)
    }

    @Test fun lockedOrAsleepDesktopStaysQuietWhilePhoneFollowsBridgeDeskAttended() = runTest {
        // Desktop locked / display asleep: never alerts locally even when bridge says desk=false.
        val desk = Rig(this)
        desk.hooks.alertRequests = true
        desk.hooks.alertTurnEnds = true
        connect(desk)
        for (why in listOf("locked", "display asleep")) {
            desk.model.deskChanged(false, why)
            desk.model.activityChanged(appActive = true, inView = false); runCurrent()
            assertFalse("$why: desktop must not alert", desk.state.alertsHere)
            desk.link.emit(permission("claude:$why", "a")); runCurrent()
            desk.link.emit(turnFrame("sessionId" to "a", "running" to true))
            desk.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn", "agentId" to "claude")); runCurrent()
        }
        assertTrue(desk.hooks.requests.all { !it.second })
        assertTrue(desk.hooks.turnAlerts.isEmpty())
        assertTrue(desk.link.callsOf("bridge/noticed").isEmpty())

        // Phone (never calls deskChanged): alerts when no desk is attended, stays quiet when one is.
        val phone = Rig(this)
        phone.hooks.alertRequests = true
        phone.hooks.alertTurnEnds = true
        connect(phone)
        assertNull(phone.state.localDeskAttended)
        assertTrue(phone.state.alertsHere)

        phone.link.emit(jsonObj("op" to "desk", "attended" to true)); runCurrent()
        assertFalse(phone.state.alertsHere)
        phone.link.emit(permission("claude:quiet", "a")); runCurrent()
        phone.link.emit(turnFrame("sessionId" to "a", "running" to true))
        phone.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn", "agentId" to "claude")); runCurrent()
        assertEquals(listOf("claude:quiet" to false), phone.hooks.requests)
        assertTrue(phone.hooks.turnAlerts.isEmpty())
        assertTrue(phone.link.callsOf("bridge/noticed").isEmpty())

        phone.link.emit(jsonObj("op" to "desk", "attended" to false)); runCurrent()
        assertTrue(phone.state.alertsHere)
        phone.link.emit(permission("claude:alert", "a")); runCurrent()
        phone.link.emit(turnFrame("sessionId" to "a", "running" to true))
        phone.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn", "agentId" to "claude")); runCurrent()
        assertEquals(listOf("claude:quiet" to false, "claude:alert" to true), phone.hooks.requests)
        assertEquals(listOf("a"), phone.hooks.turnAlerts)
        assertEquals(2, phone.link.callsOf("bridge/noticed").size)
    }

    @Test fun readyTellsTheHooksWhichRequestsStillWait() = runTest {
        val r = Rig(this)
        connect(r, readyFrame(pending = listOf(permission("claude:1", "a"))))
        connect(r, readyFrame())
        assertEquals(listOf(setOf("claude:1"), emptySet<String>()), r.hooks.reconciled)
    }

    @Test fun seeingAConversationAndForgettingTheBridgeReachTheHooks() = runTest {
        val r = Rig(this)
        connect(r)
        r.model.markSeen("a")
        assertEquals(listOf("a"), r.hooks.seen)
        val before = r.hooks.resets
        r.model.unpair(); runCurrent()
        assertEquals(before + 1, r.hooks.resets)
    }

    @Test fun theNotificationPermissionIsAskedAtTheFirstTurnOnlyUntilItWasDealtWith() = runTest {
        val r = Rig(this)
        connect(r)
        r.link.on("session/prompt") { jsonObj("stopReason" to "end_turn") }
        r.hooks.askDealtWith = false
        r.opened("a")
        r.model.send(r.model.store("a"), "one"); runCurrent()
        assertEquals(1, r.hooks.asks)
        assertFalse(r.state.notificationsAsked)
        r.hooks.askDealtWith = true
        r.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn")); runCurrent()
        r.model.send(r.model.store("a"), "two"); runCurrent()
        assertEquals(2, r.hooks.asks)
        assertTrue(r.state.notificationsAsked)
        assertTrue(r.settings.value.notificationsAsked)
        r.link.emit(turnFrame("sessionId" to "a", "running" to false, "stopReason" to "end_turn")); runCurrent()
        r.model.send(r.model.store("a"), "three"); runCurrent()
        assertEquals(2, r.hooks.asks)
    }

    @Test fun keepAliveIsStored() = runTest {
        val r = Rig(this)
        connect(r)
        assertTrue(r.state.keepAlive)
        r.model.setKeepAlive(false); runCurrent()
        assertFalse(r.settings.value.keepAlive)
    }

    @Test fun aNetworkChangeAndComingToTheFrontHaveTheLinkChecked() = runTest {
        val r = Rig(this)
        connect(r)
        r.model.networkChanged()
        assertEquals(1, r.link.networkChanges)
        val checks = r.link.checks
        r.model.foreground()
        assertEquals(checks + 1, r.link.checks)
        val unpaired = Rig(this, InMemorySettingsStore())
        unpaired.model.start(); runCurrent()
        unpaired.model.networkChanged()
        assertEquals(0, unpaired.link.networkChanges)
    }

    @Test fun releasingTheConnectionNeedsAnOffScreenApp() = runTest {
        val r = Rig(this)
        connect(r)
        r.model.sceneChanged(true)
        r.model.releaseConnection()
        assertEquals(LinkState.Connected, r.state.connection)
        r.model.sceneChanged(false)
        r.model.releaseConnection()
        assertEquals(LinkState.Idle, r.state.connection)
        // coming back reconnects
        val checks = r.link.checks
        r.model.sceneChanged(true)
        assertEquals(checks + 1, r.link.checks)
    }

    @Test fun anAnswerFromANotificationOnAColdProcessWaitsForTheSettingsAndTheReadyFrame() = runTest {
        val r = Rig(this)
        var outcome: RemoteOutcome? = null
        launch { r.model.awaitSettings(); outcome = r.model.answer("claude:1", "allow") }
        runCurrent()
        assertNull(outcome)
        r.model.start(); runCurrent()
        assertEquals(1, r.link.connects)
        r.link.set(LinkState.Connected)
        r.link.emit(readyFrame(pending = listOf(permission("claude:1", "a"))))
        advanceTimeBy(300); runCurrent()
        assertEquals(RemoteOutcome.Done, outcome)
        val reply = r.link.callsOf("reply!").single()
        assertEquals("claude:1", reply["key"].string)
        assertEquals("allow", reply["result"]["outcome"]["optionId"].string)
    }

    @Test fun anAnswerForARequestTheNewReadyFrameDoesNotListIsAlreadyAnswered() = runTest {
        val r = Rig(this)
        connect(r)
        assertEquals(RemoteOutcome.AlreadyAnswered, r.model.answer("claude:42", "allow"))
        assertTrue(r.link.callsOf("reply!").isEmpty())
    }

    @Test fun anActionThatStartedTheProcessWaitsForTheStoredSettings() = runTest {
        val r = Rig(this)
        var settled = false
        launch { r.model.awaitSettings(); settled = true }
        runCurrent()
        assertFalse(settled)
        r.model.start(); runCurrent()
        assertTrue(settled)
    }

    @Test fun orchestratorToggleUpdatesStateAndSyncsViaAgentFlags() = runTest {
        val r = Rig(this)
        r.link.on("bridge/setOrchestrator") { p -> OrchestratorResult(p["enabled"].bool ?: true).toProtocolJson() }
        r.model.start(); runCurrent()
        r.link.set(LinkState.Connected)
        r.link.emit(readyFrame(agents = listOf(agent("agy", "Antigravity", turbo = true, orchestrator = true), agent("claude", "Claude Code"))))
        runCurrent()
        assertTrue(r.state.supportsOrchestrator("agy"))
        assertTrue(r.state.orchestratorEnabled("agy"))
        assertFalse(r.state.supportsOrchestrator("claude"))

        r.model.setOrchestrator(false, "agy")
        assertFalse(r.state.orchestratorEnabled("agy"))
        runCurrent()
        val call = r.link.callsOf("bridge/setOrchestrator").single()
        assertEquals(false, call["enabled"].bool)
        assertEquals("agy", call["agent"].string)

        r.link.emit(jsonObj("op" to "agent_flags", "agentId" to "agy", "orchestrator" to true))
        runCurrent()
        assertTrue(r.state.orchestratorEnabled("agy"))
    }

    @Test fun updateAgentTransitionsThroughRpcAndBroadcasts() = runTest {
        val r = Rig(this)
        r.link.on("bridge/updateAgent") { _ ->
            AgentUpdateResult(AgentUpdate(state = AgentUpdateStage.Updating, at = 1000L), alreadyUpdating = false).toProtocolJson()
        }
        r.model.start(); runCurrent()
        r.link.set(LinkState.Connected)
        r.link.emit(readyFrame(agents = listOf(agent("agy", "Antigravity", canUpdate = true), agent("claude", "Claude Code"))))
        runCurrent()
        assertTrue(r.state.agent("agy")!!.canUpdate)
        assertFalse(r.state.agent("claude")!!.canUpdate)

        r.model.updateAgent("agy")
        assertTrue(r.state.agent("agy")!!.isUpdating)
        assertEquals(AgentUpdateStage.Updating, r.state.agent("agy")!!.update?.state)
        runCurrent()
        val call = r.link.callsOf("bridge/updateAgent").single()
        assertEquals("agy", call["agent"].string)

        r.link.emit(jsonObj(
            "op" to "agent_update",
            "agentId" to "agy",
            "update" to jsonObj("state" to "updated", "version" to "1.6.1", "previousVersion" to "1.6.0", "at" to 2000L),
        ))
        runCurrent()
        assertFalse(r.state.agent("agy")!!.isUpdating)
        assertEquals(AgentUpdateStage.Updated, r.state.agent("agy")!!.update?.state)
        assertEquals("1.6.1", r.state.agent("agy")!!.update?.version)
    }

    @Test fun recentFoldersExcludeWorktreesAndFillLimitWithRealFolders() {
        assertTrue(SessionSummary.isTaskWorktreePath("/Users/me/.leash/worktrees/0c5c68b6/f7a947"))
        assertTrue(SessionSummary.isTaskWorktreePath("/Users/me/.leash/worktrees/0c5c68b6/f7a947/android"))
        assertTrue(SessionSummary.isTaskWorktreePath("/Users/me/.leash/worktrees"))
        assertTrue(SessionSummary.isTaskWorktreePath("~/.leash/worktrees/0c5c68b6/2e04e2"))
        assertTrue(SessionSummary.isTaskWorktreePath("C:\\Users\\me\\.leash\\worktrees\\0c5c68b6\\f7a947"))
        assertFalse(SessionSummary.isTaskWorktreePath("/Users/me/workspace/Leash"))
        assertFalse(SessionSummary.isTaskWorktreePath("/Users/me/worktrees/feature"))
        assertFalse(SessionSummary.isTaskWorktreePath("/Users/me/.leash/projects"))
        assertFalse(SessionSummary.isTaskWorktreePath("/Users/me/.leash/worktrees-backup/a"))
        assertFalse(SessionSummary.isTaskWorktreePath("/Users/me/my.leash/worktrees/a"))
        assertFalse(SessionSummary.isTaskWorktreePath(""))

        val rows = buildList {
            for (i in 1..15) {
                add(SessionSummary("wt-$i", "claude", "/Users/me/.leash/worktrees/0c5c68b6/t$i", null, null, false, 0))
            }
            add(SessionSummary("orphan", "claude", "~/.leash/worktrees/deleted/task", null, null, false, 0))
            add(SessionSummary("main", "claude", "/Users/me/workspace/Leash", null, null, false, 0))
            for (i in 1..12) {
                add(SessionSummary("real-$i", "claude", "/Users/me/workspace/repo-$i", null, null, false, 0))
            }
        }
        val recents = AppState(sessions = rows).recentFolders("claude")
        assertEquals(12, recents.size)
        assertEquals("/Users/me/workspace/Leash", recents.first())
        assertEquals("/Users/me/workspace/repo-11", recents.last())
        assertTrue(recents.none { SessionSummary.isTaskWorktreePath(it) })
    }
}
