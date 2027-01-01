package dev.leash.personal.core

import dev.leash.personal.core.protocol.AgentState
import dev.leash.personal.core.protocol.AgentSummary
import dev.leash.personal.core.protocol.BridgeHost
import dev.leash.personal.core.protocol.BridgeInfo
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectReportHead
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTaskWait
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.protocol.ProjectsPush
import dev.leash.personal.core.protocol.toProtocolJson
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class ProjectAlertPolicyTest {
    private class Hooks : AppHooks {
        val turnAlerts = mutableListOf<Triple<String, String?, String?>>()
        val requestAlerts = mutableListOf<String>()
        override fun alertRequest(request: PendingRequest, agentLabel: String, conversation: String?): Boolean {
            requestAlerts += request.key
            return true
        }
        override fun alertTurnEnd(
            sessionId: String,
            agent: String,
            agentLabel: String,
            conversation: String?,
            stopReason: String?,
            beganMs: Long?,
        ): Boolean {
            turnAlerts += Triple(sessionId, conversation, stopReason)
            return true
        }
    }

    private class Rig(scope: TestScope) {
        val link = FakeLink()
        val hooks = Hooks()
        val model = AppModel(scope.backgroundScope, InMemorySettingsStore(Settings(host = "bridge.ts.net", token = "tok")), link, null, hooks)
        init {
            link.on("session/list") { jsonObj("sessions" to emptyList<JsonElement>(), "failed" to emptyList<String>()) }
            link.on("bridge/quota") { jsonObj("quota" to null) }
            link.on("bridge/noticed") { jsonObj("ok" to true) }
            link.on("session/prompt") { jsonObj("ok" to true) }
        }
    }

    @Before fun pinClock() { Clock.now = { 1_000_000L } }
    @After fun unpinClock() { Clock.now = { System.currentTimeMillis() } }

    private fun push(op: String, body: JsonElement, vararg extra: Pair<String, Any?>): JsonElement =
        JsonObject(mapOf<String, JsonElement>("op" to JsonPrimitive(op)) + body.jsonObject + jsonObj(*extra))

    private fun agent(id: String, state: AgentState = AgentState.Ready) = AgentSummary(
        id = id, label = if (id == "claude") "Claude Code" else "Codex", state = state,
        error = null, name = null, home = "/repo", imageInput = false, steering = false,
        turbo = false, btw = false, phoneUse = false, orchestrator = null, undo = null,
        fork = false, canUpdate = false, update = null, quota = null,
    )

    private fun task(
        id: String,
        status: ProjectTaskStatus,
        sessionId: String? = "s-task-1",
        agent: String = "claude",
        statusAt: Long = 1000L,
        wait: ProjectTaskWait? = null,
    ) = ProjectTask(
        id = id, title = "Task $id", agent = agent, sessionId = sessionId, earlier = emptyList(),
        status = status, statusAt = statusAt, wait = wait, running = status == ProjectTaskStatus.Working,
        step = "", summary = null, isolation = ProjectIsolation.Shared, worktree = null, handoff = null,
        outputs = emptyList(), spans = emptyList(),
        stats = ProjectStats(1, 1, 1000, 0, 0, 0, 0, 0, 0), createdAt = 500, updatedAt = statusAt,
    )

    private fun project(
        id: String = "p1",
        agent: String = "claude",
        coordinatorSession: String? = "s-coord",
        tasks: List<ProjectTask>,
        reports: List<ProjectReportHead> = emptyList(),
        wakesEnabled: Boolean = true,
        wakesUsed: Long = 0,
        wakesHeld: Boolean = false,
    ): Project {
        fun count(s: ProjectTaskStatus) = tasks.count { it.status == s }.toLong()
        return Project(
            id = id, name = "Leash", tint = ProjectTint.Indigo, agent = agent, cwd = "/repo",
            coordinator = ProjectCoordinator(
                sessionId = coordinatorSession, since = 100, running = false, pending = 0, step = "",
                contextUsed = null, contextSize = null, crowded = false, earlier = emptyList(), error = null,
            ),
            tasks = tasks,
            counts = ProjectCounts(count(ProjectTaskStatus.Working), count(ProjectTaskStatus.WaitingOnYou), count(ProjectTaskStatus.ReadyForReview), count(ProjectTaskStatus.Done)),
            stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
            context = ProjectContextInfo(1, 0, "", null, null),
            reports = reports,
            wakes = ProjectWakes(wakesEnabled, wakesUsed, 12, wakesHeld),
            createdAt = 100, updatedAt = 1000,
        )
    }

    private fun board(vararg projects: Project) = ProjectsBoard(
        projects = projects.toList(), archived = emptyList(),
        waiting = projects.sumOf { it.counts.waiting }, updatedAt = 1000,
    )

    private fun TestScope.connect(r: Rig, initialBoard: ProjectsBoard, vararg agents: AgentSummary = arrayOf(agent("claude"))) {
        r.model.start(); runCurrent()
        r.link.set(LinkState.Connected)
        val info = BridgeInfo(
            bridge = BridgeHost(version = "1", protocolVersion = 1, hostname = "mac", home = "/Users/me", platform = "darwin", multiAgent = true, team = false, usage = false, boot = "b1"),
            agents = agents.toList(), running = emptyList(), team = null, projects = initialBoard, desk = false,
        )
        r.link.emit(push("ready", info.toProtocolJson(), "pending" to emptyList<JsonElement>()))
    }

    private fun emitProjects(r: Rig, b: ProjectsBoard) {
        r.link.emit(push("projects", ProjectsPush(b).toProtocolJson()))
    }

    private fun emitTurn(r: Rig, sid: String, running: Boolean, agentId: String = "claude", stopReason: String? = null) {
        r.link.emit(jsonObj(
            "op" to "turn", "agentId" to agentId, "sessionId" to sid, "running" to running,
            "subagents" to 0, "stopReason" to stopReason, "bytesPerToken" to 4.0,
        ))
    }

    @Test fun workingCoordinatorSilencesSubTasksAndSignalsOnceForCoordinatorAndRequest() = runTest {
        val r = Rig(this)
        val working = project(tasks = listOf(task("t1", ProjectTaskStatus.Working)))
        connect(r, board(working)); runCurrent()

        // Sub-task starts and finishes -> silent (turn push suppressed, projects push suppressed).
        emitTurn(r, "s-task-1", true); runCurrent()
        emitTurn(r, "s-task-1", false, stopReason = "end_turn"); runCurrent()
        emitProjects(r, board(project(tasks = listOf(task("t1", ProjectTaskStatus.ReadyForReview, statusAt = 2000))))); runCurrent()
        emitProjects(r, board(project(tasks = listOf(task("t1", ProjectTaskStatus.WaitingOnYou, statusAt = 3000, wait = ProjectTaskWait(ProjectWaitReason.Failed, 3000, null, "err")))))); runCurrent()
        emitProjects(r, board(project(tasks = listOf(task("t1", ProjectTaskStatus.WaitingOnYou, statusAt = 4000, wait = ProjectTaskWait(ProjectWaitReason.Decision, 4000, null, "A or B?")))))); runCurrent()
        emitProjects(r, board(project(tasks = listOf(task("t1", ProjectTaskStatus.Done, statusAt = 5000)), reports = listOf(ProjectReportHead("r1", 5000, "Rep", "Done"))))); runCurrent()
        assertTrue("sub-task events must not alert when coordinator is working", r.hooks.turnAlerts.isEmpty())

        // Coordinator turn (even short) alerts once and sends bridge/noticed.
        emitTurn(r, "s-coord", true); runCurrent()
        emitTurn(r, "s-coord", false, stopReason = "end_turn"); runCurrent()
        assertEquals(1, r.hooks.turnAlerts.size)
        assertEquals("s-coord", r.hooks.turnAlerts.single().first)
        assertEquals("Leash", r.hooks.turnAlerts.single().second)
        assertEquals(1, r.link.callsOf("bridge/noticed").count { it["sessionId"].string == "s-coord" && it["turnEnd"].bool == true })

        // Permission request from a sub-task alerts once and sends bridge/noticed.
        r.link.emit(jsonObj(
            "op" to "request", "key" to "claude:r1", "agentId" to "claude", "method" to "session/request_permission",
            "sessionId" to "s-task-1", "createdAt" to 1000, "params" to jsonObj("toolCall" to jsonObj("title" to "bash")),
        )); runCurrent()
        assertEquals(listOf("claude:r1"), r.hooks.requestAlerts)
        assertEquals(1, r.link.callsOf("bridge/noticed").count { it["key"].string == "claude:r1" })
    }

    @Test fun eachFallbackConditionAlertsOnceForFailedTaskAndRoundThrough() = runTest {
        data class Case(val name: String, val make: (List<ProjectTask>) -> Project, val agents: List<AgentSummary>)
        val cases = listOf(
            Case("wakes off", { project(tasks = it, wakesEnabled = false) }, listOf(agent("claude"))),
            Case("wakes held", { project(tasks = it, wakesEnabled = true, wakesUsed = 12, wakesHeld = true) }, listOf(agent("claude"))),
            Case("agent down", { project(tasks = it) }, listOf(agent("claude", AgentState.Down), agent("codex", AgentState.Ready))),
            Case("coordinator session gone", { project(coordinatorSession = null, tasks = it) }, listOf(agent("claude"))),
        )

        for (c in cases) {
            val r = Rig(this)
            connect(r, board(c.make(listOf(task("t1", ProjectTaskStatus.Working)))), *c.agents.toTypedArray()); runCurrent()

            // Failed task alerts once + bridge/noticed.
            emitProjects(r, board(c.make(listOf(task("t1", ProjectTaskStatus.WaitingOnYou, statusAt = 2000, wait = ProjectTaskWait(ProjectWaitReason.Failed, 2000, null, "err")))))); runCurrent()
            assertEquals("${c.name}: failed", 1, r.hooks.turnAlerts.size)
            assertEquals("error", r.hooks.turnAlerts.last().third)

            // Round through alerts once + bridge/noticed.
            emitProjects(r, board(c.make(listOf(task("t1", ProjectTaskStatus.ReadyForReview, statusAt = 3000))))); runCurrent()
            assertEquals("${c.name}: through", 2, r.hooks.turnAlerts.size)
            assertEquals("end_turn", r.hooks.turnAlerts.last().third)

            // Duplicate push does not re-alert.
            emitProjects(r, board(c.make(listOf(task("t1", ProjectTaskStatus.ReadyForReview, statusAt = 3000))))); runCurrent()
            assertEquals("${c.name}: no dup", 2, r.hooks.turnAlerts.size)

            // Decision wait never alerts even in fallback.
            emitProjects(r, board(c.make(listOf(task("t1", ProjectTaskStatus.WaitingOnYou, statusAt = 4000, wait = ProjectTaskWait(ProjectWaitReason.Decision, 4000, null, "choose")))))); runCurrent()
            assertEquals("${c.name}: no decision", 2, r.hooks.turnAlerts.size)
            assertEquals("${c.name}: noticed", 2, r.link.callsOf("bridge/noticed").size)
        }
    }

    @Test fun userPromptedTaskConversationNotifiesLikeOrdinaryConversation() = runTest {
        val r = Rig(this)
        connect(r, board(project(tasks = listOf(task("t1", ProjectTaskStatus.ReadyForReview))))); runCurrent()

        val st = r.model.store("s-task-1").also { it.attached = true; it.agent = "claude" }
        r.model.send(st, "Check the logs"); runCurrent()
        emitTurn(r, "s-task-1", true); runCurrent()
        emitTurn(r, "s-task-1", false, stopReason = "end_turn"); runCurrent()

        assertEquals(1, r.hooks.turnAlerts.size)
        assertEquals("s-task-1", r.hooks.turnAlerts.single().first)
    }

    @Test fun attendedDesktopSignalsOnceFromCoordinatorAndStaysQuietWhenLockedOrInFront() = runTest {
        val r = Rig(this)
        r.model.deskChanged(true, null)
        connect(r, board(project(tasks = listOf(task("t1", ProjectTaskStatus.Working))))); runCurrent()
        r.link.emit(jsonObj("op" to "desk", "attended" to true)); runCurrent()

        // Sub-task turn end stays silent; coordinator turn end alerts once.
        emitTurn(r, "s-task-1", true); runCurrent()
        emitTurn(r, "s-task-1", false, stopReason = "end_turn"); runCurrent()
        assertTrue(r.hooks.turnAlerts.isEmpty())

        emitTurn(r, "s-coord", true); runCurrent()
        emitTurn(r, "s-coord", false, stopReason = "end_turn"); runCurrent()
        assertEquals(1, r.hooks.turnAlerts.size)
        assertEquals("s-coord", r.hooks.turnAlerts.single().first)

        // In front: coordinator turn end and request stay silent.
        r.model.activityChanged(appActive = true, inView = true); runCurrent()
        emitTurn(r, "s-coord", true); runCurrent()
        emitTurn(r, "s-coord", false, stopReason = "end_turn"); runCurrent()
        assertEquals(1, r.hooks.turnAlerts.size)

        // Locked PC: fallback project alert and coordinator turn end both stay silent.
        r.model.activityChanged(appActive = false, inView = false)
        r.model.deskChanged(false, "locked"); runCurrent()
        emitProjects(r, board(project(
            tasks = listOf(task("t1", ProjectTaskStatus.WaitingOnYou, statusAt = 2000, wait = ProjectTaskWait(ProjectWaitReason.Failed, 2000, null, "err"))),
            wakesEnabled = false,
        ))); runCurrent()
        emitTurn(r, "s-coord", true); runCurrent()
        emitTurn(r, "s-coord", false, stopReason = "end_turn"); runCurrent()
        assertEquals(1, r.hooks.turnAlerts.size)
    }

    @Test fun projectsPushRefreshesSessionsOnlyWhenProjectSessionSetChanges() = runTest {
        val r = Rig(this)
        val initial = project(tasks = listOf(task("t1", ProjectTaskStatus.Working)))
        connect(r, board(initial)); runCurrent()
        val baseline = r.link.callsOf("session/list").size

        // Status/step update with the same sessions must not trigger a session/list refresh.
        emitProjects(r, board(project(tasks = listOf(task("t1", ProjectTaskStatus.ReadyForReview, statusAt = 2000))))); runCurrent()
        assertEquals(baseline, r.link.callsOf("session/list").size)

        // A new task conversation joins the project -> refreshes sessions.
        val t2 = task("t2", ProjectTaskStatus.Working, sessionId = "s-task-2")
        emitProjects(r, board(project(tasks = listOf(task("t1", ProjectTaskStatus.ReadyForReview), t2)))); runCurrent()
        assertEquals(baseline + 1, r.link.callsOf("session/list").size)

        // The project is archived (leaves board.projects) -> refreshes sessions so its conversations return to ordinary folders.
        emitProjects(r, board()); runCurrent()
        assertEquals(baseline + 2, r.link.callsOf("session/list").size)
    }
}
