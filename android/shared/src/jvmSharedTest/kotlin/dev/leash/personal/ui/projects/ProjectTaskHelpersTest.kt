package dev.leash.personal.ui.projects

import dev.leash.personal.core.DurationPart
import dev.leash.personal.core.DurationUnit
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectSpan
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTaskWait
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.core.protocol.ProjectWakes
import kotlinx.serialization.json.JsonNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProjectTaskHelpersTest {
    private val zeroStats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0)

    private fun task(
        id: String,
        status: ProjectTaskStatus,
        statusAt: Long = 1_000L,
        running: Boolean = status == ProjectTaskStatus.Working,
        step: String = "",
        summary: String? = null,
        wait: ProjectTaskWait? = null,
        activeMs: Long = 0L,
        spans: List<ProjectSpan> = emptyList(),
    ) = ProjectTask(
        id = id,
        title = "Task $id",
        agent = "claude",
        sessionId = "s-$id",
        earlier = emptyList(),
        status = status,
        statusAt = statusAt,
        wait = wait,
        running = running,
        step = step,
        summary = summary,
        isolation = ProjectIsolation.Shared,
        worktree = null,
        handoff = null,
        outputs = emptyList(),
        spans = spans,
        stats = zeroStats.copy(activeMs = activeMs),
        createdAt = statusAt,
        updatedAt = statusAt,
    )

    private fun project(tasks: List<ProjectTask>, coordPending: Long = 0L): Project {
        fun c(s: ProjectTaskStatus) = tasks.count { it.status == s }.toLong()
        return Project(
            id = "p1",
            name = "Leash",
            tint = ProjectTint.Indigo,
            agent = "claude",
            cwd = "/repo",
            workspace = null,
            coordinator = ProjectCoordinator("coord-1", 100L, false, coordPending, "", null, null, false, emptyList(), null),
            tasks = tasks,
            counts = ProjectCounts(c(ProjectTaskStatus.Working), c(ProjectTaskStatus.WaitingOnYou), c(ProjectTaskStatus.ReadyForReview), c(ProjectTaskStatus.Done)),
            stats = zeroStats,
            context = ProjectContextInfo(1, 0, "", null, null),
            reports = emptyList(),
            wakes = ProjectWakes(true, 0, 12, false),
            createdAt = 100L,
            updatedAt = 200L,
        )
    }

    @Test
    fun headlineFollowsMacPriorityByStatus() {
        val waitingWithDetail = task("w1", ProjectTaskStatus.WaitingOnYou, step = "step", wait = ProjectTaskWait(ProjectWaitReason.Decision, 100L, null, "Choose A or B"))
        assertEquals("Choose A or B", waitingWithDetail.headline("Needs a Decision"))

        val waitingNoDetail = task("w2", ProjectTaskStatus.WaitingOnYou, step = "step", wait = ProjectTaskWait(ProjectWaitReason.Permission, 100L, null, ""))
        assertEquals("Needs Permission", waitingNoDetail.headline("Needs Permission"))

        val review = task("r1", ProjectTaskStatus.ReadyForReview, step = "step", summary = "All tests green")
        assertEquals("All tests green", review.headline())

        val doneEmptySummary = task("d1", ProjectTaskStatus.Done, step = "fallback step", summary = "")
        assertEquals("fallback step", doneEmptySummary.headline())

        val working = task("k1", ProjectTaskStatus.Working, step = "Running tests", summary = "old summary")
        assertEquals("Running tests", working.headline())
    }

    @Test
    fun activeSecondsIncludesInFlightSpanAndActivePartsDropsSecondsAtOneMinute() {
        val t = task("k1", ProjectTaskStatus.Working, running = true, activeMs = 90_000L, spans = listOf(ProjectSpan(1_000_000L, null)))
        assertEquals(125.0, t.activeSeconds(1_035_000L), 0.001)

        assertEquals(listOf(DurationPart(DurationUnit.Second, 45)), ProjectTaskTime.activeParts(45.0))
        assertEquals(listOf(DurationPart(DurationUnit.Minute, 49)), ProjectTaskTime.activeParts(49 * 60 + 28.0))
        assertEquals(
            listOf(DurationPart(DurationUnit.Hour, 1), DurationPart(DurationUnit.Minute, 40)),
            ProjectTaskTime.activeParts((100 * 60 + 55).toDouble()),
        )
    }

    @Test
    fun waitingItemsSortLongestFirstAndIncludeCoordinatorRequest() {
        val wNew = task("w2", ProjectTaskStatus.WaitingOnYou, statusAt = 500L, wait = ProjectTaskWait(ProjectWaitReason.Decision, 500L, null, "A?"))
        val wOld = task("w1", ProjectTaskStatus.WaitingOnYou, statusAt = 300L, wait = ProjectTaskWait(ProjectWaitReason.Permission, 300L, "req-1", "git push"))
        val p = project(listOf(wNew, wOld), coordPending = 1L)
        val req1 = PendingRequest("req-1", "claude", "session/request_permission", "s-w1", JsonNull, createdAtMs = 300L)
        val coordReq = PendingRequest("req-c", "claude", "session/request_permission", "coord-1", JsonNull, createdAtMs = 200L)
        val items = projectWaitingItems(
            p,
            pending = mapOf("req-1" to req1, "req-c" to coordReq),
            pendingFor = { sid -> listOf(req1, coordReq).filter { it.sessionId == sid } },
        )
        assertEquals(listOf("p1.coordinator", "p1.w1", "p1.w2"), items.map { it.id })
        assertNull(items[0].task)
        assertEquals("req-1", items[1].request?.key)
    }

    @Test
    fun listRowsGroupByStatusFoldDoneAndCapAtFive() {
        val doneTasks = (1..7).map { i -> task("d$i", ProjectTaskStatus.Done, statusAt = i * 100L) }
        val w1 = task("w1", ProjectTaskStatus.WaitingOnYou, statusAt = 1000L)
        val work1 = task("k1", ProjectTaskStatus.Working, statusAt = 1200L)
        val work2 = task("k2", ProjectTaskStatus.Working, statusAt = 1500L)
        val rev1 = task("r1", ProjectTaskStatus.ReadyForReview, statusAt = 1100L)
        val p = project(doneTasks + listOf(w1, work1, work2, rev1))
        val waiting = projectWaitingItems(p, emptyMap()) { emptyList() }

        val folded = projectTaskListRows(p, waiting, showsDone = false, showsAllDone = false)
        assertEquals(
            listOf(
                "header.waitingOnYou", "task.w1",
                "header.working", "task.k2", "task.k1",
                "header.readyForReview", "task.r1",
                "header.done",
            ),
            folded.map { it.key },
        )

        val expandedFive = projectTaskListRows(p, waiting, showsDone = true, showsAllDone = false)
        assertEquals(
            listOf("task.d7", "task.d6", "task.d5", "task.d4", "task.d3", "more"),
            expandedFive.dropWhile { it.key != "header.done" }.drop(1).map { it.key },
        )

        val expandedAll = projectTaskListRows(p, waiting, showsDone = true, showsAllDone = true)
        assertEquals(7, expandedAll.dropWhile { it.key != "header.done" }.drop(1).size)
        assertFalse(expandedAll.any { it is ProjectTaskListRow.ShowMoreDone })
    }

    @Test
    fun neighbourIdClampsAtEndsAndStartsAtFirst() {
        val ids = listOf("a", "b", "c")
        assertEquals("a", neighbourId(null, 1, ids))
        assertEquals("b", neighbourId("a", 1, ids))
        assertEquals("c", neighbourId("c", 1, ids))
        assertEquals("a", neighbourId("a", -1, ids))
        assertNull(neighbourId(null, 1, emptyList()))
    }

    @Test
    fun noteFoldingMatchesMacThreshold() {
        assertFalse(projectNoteFolds("short"))
        assertFalse(projectNoteFolds("a\nb\nc\nd\ne"))
        assertTrue(projectNoteFolds("a\nb\nc\nd\ne\nf"))
        assertTrue(projectNoteFolds("x".repeat(281)))
    }
}
