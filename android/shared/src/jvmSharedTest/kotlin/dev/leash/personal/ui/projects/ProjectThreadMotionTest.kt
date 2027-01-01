package dev.leash.personal.ui.projects

import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.jsonObj
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectSpan
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTaskWait
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.core.protocol.ProjectWakes
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Port of `ios/LeashMacTests/MacProjectThreadTests.swift` covering Variant A geometry, triggers, guards, timeouts, interrupts, and Reduce Motion. */
class ProjectThreadMotionTest {
    private class VirtualScheduler {
        var nowSec: Double = 0.0
        private data class Entry(val fireAt: Double, var cancelled: Boolean, val action: () -> Unit)
        private val queue = mutableListOf<Entry>()

        fun schedule(delay: Double, action: () -> Unit): ThreadScheduleHandle {
            val e = Entry(nowSec + max(0.0, delay), false, action)
            queue += e
            return ThreadScheduleHandle { e.cancelled = true }
        }

        fun advanceTo(targetSec: Double) {
            while (true) {
                val next = queue.filter { !it.cancelled && it.fireAt <= targetSec + 1e-9 }.minByOrNull { it.fireAt } ?: break
                queue.remove(next)
                nowSec = max(nowSec, next.fireAt)
                next.action()
            }
            nowSec = max(nowSec, targetSec)
        }
    }

    private val iconOffset = ThreadPoint(21f, 18f)

    private fun makeTask(
        id: String,
        agent: String = "claude",
        status: ProjectTaskStatus = ProjectTaskStatus.Working,
        reason: ProjectWaitReason? = null,
        createdAt: Long = 1_700_000_000_000L,
        statusAt: Long = 1_700_000_000_000L,
    ): ProjectTask = ProjectTask(
        id = id,
        title = "Task $id",
        agent = agent,
        sessionId = "sess-$id",
        earlier = emptyList(),
        status = status,
        statusAt = statusAt,
        wait = if (status == ProjectTaskStatus.WaitingOnYou && reason != null) ProjectTaskWait(reason, statusAt, null, "Needs input") else null,
        running = status == ProjectTaskStatus.Working,
        step = "Working on $id",
        summary = if (status == ProjectTaskStatus.ReadyForReview) "Done summary" else null,
        isolation = ProjectIsolation.Shared,
        worktree = null,
        handoff = null,
        outputs = emptyList(),
        spans = listOf(ProjectSpan(createdAt, if (status == ProjectTaskStatus.Working) null else statusAt)),
        stats = ProjectStats(1, 4, 60_000, 1, 10, 2, 0, 0, 0),
        createdAt = createdAt,
        updatedAt = statusAt,
    )

    private fun makeProject(id: String = "proj-1", coordinatorSession: String = "coord-1", tasks: List<ProjectTask>): Project = Project(
        id = id,
        name = "Leash",
        tint = ProjectTint.Indigo,
        agent = "claude",
        cwd = "/tmp/leash",
        workspace = null,
        coordinator = ProjectCoordinator(coordinatorSession, 1_700_000_000_000L, true, 0, "Thinking", 10_000, 200_000, false, emptyList(), null),
        tasks = tasks,
        counts = ProjectCounts(
            working = tasks.count { it.status == ProjectTaskStatus.Working }.toLong(),
            waiting = tasks.count { it.status == ProjectTaskStatus.WaitingOnYou }.toLong(),
            review = tasks.count { it.status == ProjectTaskStatus.ReadyForReview }.toLong(),
            done = tasks.count { it.status == ProjectTaskStatus.Done }.toLong(),
        ),
        stats = ProjectStats(1, 4, 60_000, 1, 10, 2, 0, 0, 0),
        context = ProjectContextInfo(1, 10, "", null, null),
        reports = emptyList(),
        wakes = ProjectWakes(true, 0, 12, false),
        createdAt = 1_700_000_000_000L,
        updatedAt = 1_700_000_000_000L,
    )

    private fun makeMachine(
        project: Project,
        clock: VirtualScheduler = VirtualScheduler(),
        isPortrait: Boolean = false,
        isSplit: Boolean = true,
        tabIsTasks: Boolean = true,
        taskId: String? = null,
        isWindowVisible: Boolean = true,
        transcriptPinned: Boolean = true,
        reduceMotion: Boolean = false,
    ): Pair<ProjectThreadStateMachine, VirtualScheduler> {
        val m = ProjectThreadStateMachine(clockSec = { clock.nowSec }, scheduleAfter = clock::schedule)
        m.currentProject = project
        m.updateContext(
            ProjectThreadStateMachine.Context(
                projectId = project.id,
                coordinatorSessionId = project.coordinator.sessionId,
                isOpen = true,
                isWindowVisible = isWindowVisible,
                isPortrait = isPortrait,
                isSplit = isSplit,
                tabIsTasks = tabIsTasks,
                taskId = taskId,
                transcriptPinned = transcriptPinned,
                reduceMotion = reduceMotion,
                stageWidth = 1200f,
                stageHeight = 800f,
                isDraggingDivider = false,
            ),
        )
        m.reportPaneViewport(ThreadRect(840f, 40f, 360f, 760f))
        project.coordinator.sessionId?.let { sid ->
            m.reportCapsuleFrame(sid, ThreadRect(340f, 690f, 200f, 28f))
        }
        return m to clock
    }

    // 1. Path & Geometry Invariants (120 Hz)
    @Test fun pathInvariantsOutgoingAndReturningNoOvershootNoKinksNeverFullSpan() {
        val cases = listOf(
            "out-land-1" to ProjectThreadFlight.outgoing(ThreadPoint(540f, 700f), ThreadPoint(870f, 310f), portrait = false),
            "out-land-b0" to ProjectThreadFlight.outgoing(ThreadPoint(540f, 700f), ThreadPoint(870f, 310f), portrait = false, index = 0, count = 3),
            "out-land-b1" to ProjectThreadFlight.outgoing(ThreadPoint(540f, 700f), ThreadPoint(870f, 380f), portrait = false, index = 1, count = 3),
            "out-land-b2" to ProjectThreadFlight.outgoing(ThreadPoint(540f, 700f), ThreadPoint(870f, 450f), portrait = false, index = 2, count = 3),
            "out-port-1" to ProjectThreadFlight.outgoing(ThreadPoint(420f, 1240f), ThreadPoint(510f, 160f), portrait = true),
            "back-land-1" to ProjectThreadFlight.returning(ThreadPoint(870f, 440f), ThreadPoint(760f, 640f), portrait = false),
            "back-port-1" to ProjectThreadFlight.returning(ThreadPoint(510f, 240f), ThreadPoint(110f, 1120f), portrait = true),
        )
        val expectedVertices = 2 * (ProjectThreadSpec.RIBBON_SEGMENTS + 1) + 1

        for ((name, flight) in cases) {
            assertTrue("$name landingTime below min", flight.landingTime >= 0.55)
            assertTrue("$name landingTime above max", flight.landingTime <= 0.75)

            val p0 = flight.curve.p0
            val p3 = flight.curve.p3
            var maxPast = 0f
            var maxSpan = 0.0
            var maxKinkDeg = 0.0
            var maxAlpha = 0.0

            val step = 1.0 / 120.0
            var t = 0.0
            while (t < flight.duration) {
                val s = flight.sample(t)
                assertEquals("$name vertex topology mismatch", expectedVertices, s.outlinePoints.size)
                maxAlpha = max(maxAlpha, s.alpha)
                if (s.alpha > 0.05) maxSpan = max(maxSpan, s.head - s.tail)
                for (pt in s.outlinePoints) {
                    val past = if (flight.portrait) {
                        max(min(p0.y, p3.y) - pt.y, pt.y - max(p0.y, p3.y))
                    } else {
                        max(min(p0.x, p3.x) - pt.x, pt.x - max(p0.x, p3.x))
                    }
                    maxPast = max(maxPast, past)
                }
                if (s.centerline.size >= 3) {
                    val first = s.centerline.first()
                    val last = s.centerline.last()
                    if (hypot((last.x - first.x).toDouble(), (last.y - first.y).toDouble()) > 40.0) {
                        for (k in 1 until s.centerline.size - 1) {
                            val a = atan2((s.centerline[k].y - s.centerline[k - 1].y).toDouble(), (s.centerline[k].x - s.centerline[k - 1].x).toDouble())
                            val b = atan2((s.centerline[k + 1].y - s.centerline[k].y).toDouble(), (s.centerline[k + 1].x - s.centerline[k].x).toDouble())
                            var diff = abs(b - a)
                            if (diff > PI) diff = 2.0 * PI - diff
                            maxKinkDeg = max(maxKinkDeg, diff * 180.0 / PI)
                        }
                    }
                }
                t += step
            }

            assertTrue("$name overshot endpoints by $maxPast", maxPast <= 1.0f)
            assertTrue("$name spanned full path ($maxSpan)", maxSpan < 0.98)
            assertTrue("$name kinked at $maxKinkDeg deg", maxKinkDeg < 20.0)
            val expectedCap = (if (flight.direction == ProjectThreadFlight.Direction.Outgoing) ProjectThreadSpec.Outgoing.PEAK_ALPHA else ProjectThreadSpec.Returning.PEAK_ALPHA) *
                (if (flight.portrait) ProjectThreadSpec.PORTRAIT_ALPHA_SCALE else 1.0)
            assertTrue("$name alpha exceeded cap ($maxAlpha > $expectedCap)", maxAlpha <= expectedCap + 0.001)
        }
    }

    // 2. Multi-task stagger, distinct curves, stacked Y, and trigger-once
    @Test fun liveOutgoingLaunchesMultipleTasksWithStaggerAndDistinctCurves() {
        val e1 = makeTask("e1", agent = "claude", statusAt = 100)
        val b1 = makeTask("b1", agent = "agy", statusAt = 300)
        val b2 = makeTask("b2", agent = "claude", statusAt = 290)
        val b3 = makeTask("b3", agent = "codex", statusAt = 280)
        val project = makeProject(tasks = listOf(b1, b2, b3, e1))
        val (m, clock) = makeMachine(project)

        val geo = ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 260f, 320f, 0f), 68f, iconOffset)
        for (id in listOf("b1", "b2", "b3")) m.reportRowGeometry(id, geo)

        val launched = mutableListOf<Triple<ProjectThreadFlight, ProjectThreadSpec.ThreadColor, Double>>()
        m.onFlightLaunched = { f, c, d -> launched += Triple(f, c, d) }

        m.handleLiveBoardTasks(project.id, listOf("b1", "b2", "b3"), project)
        // Re-sending same ids while staged must not trigger a second time
        m.handleLiveBoardTasks(project.id, listOf("b1", "b2", "b3"), project)

        assertEquals(3, launched.size)
        assertEquals(0.0, launched[0].third, 0.005)
        assertEquals(0.09, launched[1].third, 0.005)
        assertEquals(0.18, launched[2].third, 0.005)
        assertNotEquals(launched[0].first.curve.p1.x, launched[2].first.curve.p1.x)
        assertEquals(68f, launched[1].first.curve.p3.y - launched[0].first.curve.p3.y, 0.5f)
        assertEquals(68f, launched[2].first.curve.p3.y - launched[1].first.curve.p3.y, 0.5f)
        assertNotNull(m.taskEntrance("b1"))
        assertEquals(false, m.taskEntrance("b1")?.landed)

        // Advance past landing + cleanup -> staged rows revealed & cleared
        clock.advanceTo(2.0)
        assertTrue(m.stagedTasks.isEmpty())
    }

    // 3. Precondition guards
    @Test fun guardsBlockTriggerWhenHiddenOtherTabTaskDetailOrUnpinned() {
        val t1 = makeTask("t1")
        val project = makeProject(tasks = listOf(t1))
        val geo = ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 260f, 320f, 68f), 68f, iconOffset)

        val blocked = listOf(
            "windowHidden" to makeMachine(project, isWindowVisible = false).first,
            "notSplit" to makeMachine(project, isPortrait = true, isSplit = false).first,
            "otherTab" to makeMachine(project, tabIsTasks = false).first,
            "taskDetailOpen" to makeMachine(project, taskId = "t1").first,
            "scrolledAway" to makeMachine(project, transcriptPinned = false).first,
        )
        for ((name, m) in blocked) {
            m.reportRowGeometry("t1", geo)
            var count = 0
            m.onFlightLaunched = { _, _, _ -> count++ }
            m.handleLiveBoardTasks(project.id, listOf("t1"), project)
            assertEquals("Guard $name must block flight", 0, count)
            assertTrue("Guard $name must not hide row", m.stagedTasks.isEmpty())
        }
    }

    // 4. Offscreen target reveals immediately without launching flight
    @Test fun offscreenTargetRevealsImmediatelyWithoutLaunchingFlight() {
        val t1 = makeTask("off-1")
        val project = makeProject(tasks = listOf(t1))
        val (m, _) = makeMachine(project)
        // Below paneViewport bottom (40 + 760 = 800)
        m.reportRowGeometry("off-1", ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 1200f, 320f, 68f), 68f, iconOffset))
        var count = 0
        m.onFlightLaunched = { _, _, _ -> count++ }

        m.handleLiveBoardTasks(project.id, listOf("off-1"), project)
        assertEquals(0, count)
        assertNull(m.taskEntrance("off-1"))
    }

    // 5. Hard timeout reveals unresolved staged row within limit
    @Test fun hardTimeoutRevealsUnresolvedStagedRow() {
        val t1 = makeTask("t-slow")
        val project = makeProject(tasks = listOf(t1))
        val (m, clock) = makeMachine(project)
        m.anchorWaitSeconds = 0.50
        m.hardTimeoutSeconds = 0.12

        m.handleLiveBoardTasks(project.id, listOf("t-slow"), project)
        assertNotNull(m.taskEntrance("t-slow"))

        clock.advanceTo(0.15)
        assertNull("Hard timeout must reveal staged row even if geometry never arrived", m.taskEntrance("t-slow"))
    }

    // 6. Interrupt on resize, divider drag, window hidden, scroll, project switch
    @Test fun interruptionCleansUpAndRevealsStagedRowsImmediately() {
        val t1 = makeTask("t1")
        val project = makeProject(tasks = listOf(t1))
        val (m, _) = makeMachine(project)
        m.reportRowGeometry("t1", ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 260f, 320f, 68f), 68f, iconOffset))

        fun verifyInterrupt(reason: String, trigger: () -> Unit) {
            m.handleLiveBoardTasks(project.id, listOf("t1"), project)
            assertEquals("$reason: expected active flight", 1, m.activeFlightCount)
            assertNotNull("$reason: expected staged task", m.taskEntrance("t1"))
            trigger()
            assertEquals("$reason: activeFlightCount must be 0", 0, m.activeFlightCount)
            assertTrue("$reason: stagedTasks must be empty", m.stagedTasks.isEmpty())
        }

        val base = m.context
        verifyInterrupt("resize") { m.updateContext(base.copy(stageWidth = 1100f)) }
        m.updateContext(base)
        verifyInterrupt("dividerDrag") { m.updateContext(base.copy(isDraggingDivider = true)) }
        m.updateContext(base)
        verifyInterrupt("windowHidden") { m.updateContext(base.copy(isWindowVisible = false)) }
        m.updateContext(base)
        verifyInterrupt("tabSwitch") { m.updateContext(base.copy(tabIsTasks = false)) }
        m.updateContext(base)
        verifyInterrupt("taskOpen") { m.updateContext(base.copy(taskId = "t1")) }
        m.updateContext(base)
        verifyInterrupt("scroll") { m.interrupt() }
        verifyInterrupt("projectSwitch") { m.updateContext(base.copy(projectId = "proj-2")) }
    }

    // A project stays open for hours: what has run must not be kept, what has not must still be cancelled
    @Test fun scheduledHandlesAreDroppedOnceTheirActionRan() {
        val tasks = List(5) { makeTask("t$it") }
        val project = makeProject(tasks = tasks)
        val (m, clock) = makeMachine(project)
        for (t in tasks) {
            m.reportRowGeometry(t.id, ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 260f, 320f, 68f), 68f, iconOffset))
            m.handleLiveBoardTasks(project.id, listOf(t.id), project)
            assertTrue("something is planned for ${t.id}", m.scheduledCount > 0)
            clock.advanceTo(clock.nowSec + 10.0)
            assertTrue(m.stagedTasks.isEmpty())
            assertEquals("nothing is left of ${t.id}", 0, m.scheduledCount)
        }

        m.handleLiveBoardTasks(project.id, listOf("t0"), project)
        val planned = m.scheduledCount
        clock.advanceTo(clock.nowSec + 0.3)
        assertTrue("some ran, some wait", m.scheduledCount in 1 until planned)
        m.interrupt()
        assertEquals(0, m.scheduledCount)
        var changes = 0
        m.onStateChanged = { changes++ }
        clock.advanceTo(clock.nowSec + 10.0)
        assertEquals("the interrupted ones never run", 0, changes)
    }

    @Test fun aSchedulerThatRunsAtOnceLeavesNoHandle() {
        val project = makeProject(tasks = listOf(makeTask("t1")))
        val m = ProjectThreadStateMachine(clockSec = { 0.0 }, scheduleAfter = { _, action -> action(); ThreadScheduleHandle { } })
        m.currentProject = project
        m.updateContext(ProjectThreadStateMachine.Context(projectId = project.id, isOpen = true, stageWidth = 1200f, stageHeight = 800f, reduceMotion = true))
        m.handleLiveBoardTasks(project.id, listOf("t1"), project)
        assertEquals(0, m.scheduledCount)
    }

    // 7. Reduce Motion launches zero flights, uses tint/fade, and cleans up
    @Test fun reduceMotionLaunchesZeroFlightsAndCleansUp() {
        val t1 = makeTask("rm1", agent = "claude")
        val project = makeProject(tasks = listOf(t1))
        val (m, clock) = makeMachine(project, reduceMotion = true)
        m.reportRowGeometry("rm1", ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 260f, 320f, 68f), 68f, iconOffset))

        var launched = 0
        m.onFlightLaunched = { _, _, _ -> launched++ }

        m.handleLiveBoardTasks(project.id, listOf("rm1"), project)
        assertEquals(0, launched)
        assertNotNull(m.capsuleTint)
        assertEquals(true, m.taskEntrance("rm1")?.reduceMotion)
        assertEquals(false, m.taskEntrance("rm1")?.landed)

        clock.advanceTo(0.05)
        assertEquals(true, m.taskEntrance("rm1")?.landed)

        clock.advanceTo(0.70)
        assertNull(m.capsuleTint)
        assertTrue(m.stagedTasks.isEmpty())
    }

    // 8. Live return flight only fires on live ProjectNoteKind.Events, never history/reset
    @Test fun returnTriggerFiresOnlyOnLiveEventsNotHistoryOrReset() {
        val t1 = makeTask("e2", agent = "agy", status = ProjectTaskStatus.ReadyForReview)
        val project = makeProject(coordinatorSession = "coord-1", tasks = listOf(t1))
        val (m, clock) = makeMachine(project)
        m.reportRowGeometry("e2", ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 420f, 320f, 64f), 64f, iconOffset))

        val store = ChatStore("coord-1")
        store.onLiveProjectEvents = { sid, mid, evs -> m.handleLiveReturn(sid, mid, evs) }

        fun eventUpdate(mid: String) = jsonObj(
            "sessionUpdate" to "user_message_chunk",
            "messageId" to mid,
            "content" to jsonObj("type" to "text", "text" to "Task finished"),
            "_meta" to jsonObj(
                "leash" to jsonObj(
                    "synthetic" to true,
                    "project" to jsonObj(
                        "kind" to "events",
                        "events" to listOf(
                            jsonObj("taskId" to "e2", "title" to "Tailscale status", "status" to "readyForReview"),
                        ),
                    ),
                ),
            ),
        )

        // History / reset / non-live catch-up -> NO
        store.reset(listOf(jsonObj("seq" to 1, "update" to eventUpdate("m1"))))
        assertTrue(m.stagedCards.isEmpty())
        store.prependHistory(listOf(jsonObj("seq" to 0, "update" to eventUpdate("m0"))))
        assertTrue(m.stagedCards.isEmpty())
        store.ingest(2, eventUpdate("m2"), live = false)
        assertTrue(m.stagedCards.isEmpty())

        // Live ingest -> YES, stages card and launches once landing point reports
        var launchedReturn = 0
        m.onFlightLaunched = { f, _, _ ->
            if (f.direction == ProjectThreadFlight.Direction.Returning) launchedReturn++
        }
        store.ingest(3, eventUpdate("m3"), live = true)
        assertEquals(1, m.stagedCards.size)
        val cardId = m.stagedCards.keys.first()
        assertFalse(m.cardEntrance(cardId)!!.landed)

        m.reportCardLandingPoint(cardId, ThreadPoint(760f, 640f))
        assertEquals(1, launchedReturn)

        clock.advanceTo(2.0)
        assertTrue(m.stagedCards.isEmpty())
        assertTrue(m.departingTasks.isEmpty())
    }

    // 9. Return slot stays closed until the first thread arrives, then opens at landing
    @Test fun returnSlotStaysClosedUntilFirstThreadArrivesThenOpens() {
        val t1 = makeTask("r1", agent = "agy", status = ProjectTaskStatus.ReadyForReview)
        val project = makeProject(coordinatorSession = "coord-1", tasks = listOf(t1))
        val (m, clock) = makeMachine(project)
        m.reportRowGeometry("r1", ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 300f, 320f, 64f), 64f, iconOffset))
        m.reportTranscriptContentBottom(560f)

        val launched = mutableListOf<ProjectThreadFlight>()
        m.onFlightLaunched = { f, _, _ -> launched += f }

        val cardId = randomUuid()
        m.handleLiveReturn(
            "coord-1",
            cardId,
            listOf(ProjectEvent("r1", "Return task", ProjectTaskStatus.ReadyForReview)),
        )
        assertEquals(false, m.cardEntrance(cardId)?.gapOpen)
        assertEquals(false, m.cardEntrance(cardId)?.landed)

        m.reportCardGeometry(
            cardId,
            ProjectThreadStateMachine.CardGeometry(ThreadRect(30f, 560f, 780f, 0f), topGap = 24f, cardHeight = 80f),
        )
        assertEquals(1, launched.size)
        val tLand = launched[0].landingTime

        // Just before arrival: still collapsed and hidden
        clock.advanceTo(tLand - 0.01)
        assertEquals(false, m.cardEntrance(cardId)?.gapOpen)
        assertEquals(false, m.cardEntrance(cardId)?.landed)

        // At arrival: opens and becomes visible at once
        clock.advanceTo(tLand + 0.001)
        assertEquals(true, m.cardEntrance(cardId)?.gapOpen)
        assertEquals(true, m.cardEntrance(cardId)?.landed)

        // After cleanup: removed from stagedCards
        clock.advanceTo(tLand + 0.70)
        assertNull(m.cardEntrance(cardId))
    }

    // 10. Landing point corrects for upward growth when pinned and downward growth when short
    @Test fun returnLandingPointAccountsForUpwardPinnedAndDownwardShortGrowth() {
        val t1 = makeTask("r1", agent = "claude", status = ProjectTaskStatus.ReadyForReview)
        val project = makeProject(coordinatorSession = "coord-1", tasks = listOf(t1))

        fun launchCase(slotTop: Float, contentBottom: Float, cardHeight: Float): Pair<ThreadPoint, ProjectThreadStateMachine.CardEntrance> {
            val (m, _) = makeMachine(project)
            m.reportRowGeometry("r1", ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 300f, 320f, 64f), 64f, iconOffset))
            m.reportTranscriptContentBottom(contentBottom)
            var p3: ThreadPoint? = null
            m.onFlightLaunched = { f, _, _ -> p3 = f.curve.p3 }
            val cardId = randomUuid()
            m.handleLiveReturn("coord-1", cardId, listOf(ProjectEvent("r1", "Task", ProjectTaskStatus.ReadyForReview)))
            m.reportCardGeometry(
                cardId,
                ProjectThreadStateMachine.CardGeometry(ThreadRect(30f, slotTop, 780f, 0f), topGap = 24f, cardHeight = cardHeight),
            )
            assertNotNull(p3)
            return p3!! to m.cardEntrance(cardId)!!
        }

        // Pinned full transcript (regular card): grows upward into [480, 560]
        val (pinnedPt, pinnedEnt) = launchCase(slotTop = 560f, contentBottom = 560f, cardHeight = 80f)
        assertEquals(811f, pinnedPt.x, 0.5f)
        assertEquals(560f - ProjectThreadSpec.Entrance.CARD_EDGE_INSET, pinnedPt.y, 0.5f)
        assertEquals(1f, pinnedEnt.upwardFraction, 0.01f)
        assertEquals(80f - ProjectThreadSpec.Entrance.CARD_EDGE_INSET, pinnedEnt.arrivalYInCard, 0.5f)

        // Pinned full transcript (tall 200dp card): still arrives near the bottom edge [360, 560], not on earlier messages
        val (tallPt, tallEnt) = launchCase(slotTop = 560f, contentBottom = 560f, cardHeight = 200f)
        assertEquals(560f - ProjectThreadSpec.Entrance.CARD_EDGE_INSET, tallPt.y, 0.5f)
        assertEquals(1f, tallEnt.upwardFraction, 0.01f)

        // Short transcript: grows downward into [224, 304]
        val (shortPt, shortEnt) = launchCase(slotTop = 200f, contentBottom = 560f, cardHeight = 80f)
        assertEquals(811f, shortPt.x, 0.5f)
        assertEquals(224f + ProjectThreadSpec.Entrance.CARD_EDGE_INSET, shortPt.y, 0.5f)
        assertEquals(0f, shortEnt.upwardFraction, 0.01f)
        assertEquals(ProjectThreadSpec.Entrance.CARD_EDGE_INSET, shortEnt.arrivalYInCard, 0.5f)

        // Borderline transcript: partial downward + upward growth into [480, 560], lands right at seam 520
        val (borderPt, borderEnt) = launchCase(slotTop = 520f, contentBottom = 560f, cardHeight = 80f)
        assertEquals(520f, borderPt.y, 0.5f)
        assertTrue(borderEnt.upwardFraction in 0.5f..0.7f)
    }

    // 11. Card never stays collapsed or invisible after interruption, missing geometry, or hard timeout
    @Test fun returnCardAlwaysOpensAfterInterruptionAnchorTimeoutOrHardTimeout() {
        val t1 = makeTask("r1", agent = "agy", status = ProjectTaskStatus.ReadyForReview)
        val project = makeProject(coordinatorSession = "coord-1", tasks = listOf(t1))

        fun stageCollapsed(): Triple<ProjectThreadStateMachine, VirtualScheduler, dev.leash.personal.core.platform.PlatformUuid> {
            val (m, clock) = makeMachine(project)
            m.reportRowGeometry("r1", ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 300f, 320f, 64f), 64f, iconOffset))
            m.reportTranscriptContentBottom(560f)
            val id = randomUuid()
            m.handleLiveReturn("coord-1", id, listOf(ProjectEvent("r1", "Task", ProjectTaskStatus.ReadyForReview)))
            assertEquals(false, m.cardEntrance(id)?.gapOpen)
            return Triple(m, clock, id)
        }

        // Direct interrupt
        run {
            val (m, _, id) = stageCollapsed()
            m.reportCardGeometry(id, ProjectThreadStateMachine.CardGeometry(ThreadRect(30f, 560f, 780f, 0f), 24f, 80f))
            m.interrupt()
            assertNull("interrupt must clear collapsed card", m.cardEntrance(id))
            assertEquals(0, m.activeFlightCount)
        }

        // Context interruptions (scroll up, hide window, drag divider, switch tab, switch session)
        val triggers: List<Pair<String, (ProjectThreadStateMachine.Context) -> ProjectThreadStateMachine.Context>> = listOf(
            "unpinned" to { it.copy(transcriptPinned = false) },
            "windowHidden" to { it.copy(isWindowVisible = false) },
            "dividerDrag" to { it.copy(isDraggingDivider = true) },
            "tabSwitch" to { it.copy(tabIsTasks = false) },
            "sessionSwitch" to { it.copy(coordinatorSessionId = "coord-2") },
        )
        for ((name, mutate) in triggers) {
            val (m, _, id) = stageCollapsed()
            m.reportCardGeometry(id, ProjectThreadStateMachine.CardGeometry(ThreadRect(30f, 560f, 780f, 0f), 24f, 80f))
            m.updateContext(mutate(m.context))
            assertNull("$name must release collapsed card immediately", m.cardEntrance(id))
        }

        // Anchor wait timeout when geometry never arrives
        run {
            val (m, clock, id) = stageCollapsed()
            m.anchorWaitSeconds = 0.14
            m.hardTimeoutSeconds = 1.0
            clock.advanceTo(0.16)
            assertNull("anchorWait timeout must release card when geometry never reports", m.cardEntrance(id))
        }

        // Hard timeout guard when landing never comes
        run {
            val (m, clock, id) = stageCollapsed()
            m.anchorWaitSeconds = 0.50
            m.hardTimeoutSeconds = 0.12
            clock.advanceTo(0.15)
            assertNull("hardTimeout must release card if landing never comes", m.cardEntrance(id))
        }
    }

    // 12. Multiple tasks reporting in one card open the slot once at first arrival; reduce motion stays open at full height
    @Test fun returnMultipleTasksOpenOnceAndReduceMotionStaysFullHeight() {
        val tasks = listOf(
            makeTask("r1", agent = "claude", status = ProjectTaskStatus.ReadyForReview),
            makeTask("r2", agent = "codex", status = ProjectTaskStatus.ReadyForReview),
            makeTask("r3", agent = "agy", status = ProjectTaskStatus.ReadyForReview),
        )
        val project = makeProject(coordinatorSession = "coord-1", tasks = tasks)
        val (m, clock) = makeMachine(project)
        tasks.forEachIndexed { idx, t ->
            m.reportRowGeometry(t.id, ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 180f + idx * 70f, 320f, 64f), 64f, iconOffset))
        }
        m.reportTranscriptContentBottom(560f)

        val launched = mutableListOf<Pair<ProjectThreadFlight, Double>>()
        m.onFlightLaunched = { f, _, d -> launched += f to d }

        val cardId = randomUuid()
        m.handleLiveReturn(
            "coord-1",
            cardId,
            tasks.map { ProjectEvent(it.id, it.title, ProjectTaskStatus.ReadyForReview) },
        )
        m.reportCardGeometry(cardId, ProjectThreadStateMachine.CardGeometry(ThreadRect(30f, 560f, 780f, 0f), 24f, 120f))
        assertEquals(3, launched.size)

        val firstArrival = launched.minOf { (f, d) -> d + f.landingTime }
        val lastArrival = launched.maxOf { (f, d) -> d + f.landingTime }
        clock.advanceTo(firstArrival - 0.01)
        assertEquals(false, m.cardEntrance(cardId)?.gapOpen)

        clock.advanceTo(firstArrival + 0.001)
        assertEquals(true, m.cardEntrance(cardId)?.gapOpen)
        assertEquals(true, m.cardEntrance(cardId)?.landed)

        // Remains open as later flights land
        clock.advanceTo(lastArrival + 0.01)
        assertTrue(m.cardEntrance(cardId)?.gapOpen != false)

        // Reduce motion: slot is open immediately at full height, zero flights launched
        val (rm, rmClock) = makeMachine(project, reduceMotion = true)
        rm.reportRowGeometry("r1", ProjectThreadStateMachine.RowGeometry(ThreadRect(860f, 180f, 320f, 64f), 64f, iconOffset))
        var rmFlights = 0
        rm.onFlightLaunched = { _, _, _ -> rmFlights++ }
        val rmCardId = randomUuid()
        rm.handleLiveReturn("coord-1", rmCardId, listOf(ProjectEvent("r1", "Task", ProjectTaskStatus.ReadyForReview)))
        assertEquals(0, rmFlights)
        assertEquals(true, rm.cardEntrance(rmCardId)?.gapOpen)
        assertEquals(true, rm.cardEntrance(rmCardId)?.reduceMotion)
        assertEquals(false, rm.cardEntrance(rmCardId)?.landed)
        rmClock.advanceTo(0.05)
        assertEquals(true, rm.cardEntrance(rmCardId)?.landed)
        rmClock.advanceTo(0.70)
        assertNull(rm.cardEntrance(rmCardId))
    }
}
