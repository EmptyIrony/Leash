package dev.leash.personal.desktop.projects

import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.desktop.app.DesktopPrefs
import dev.leash.personal.ui.projects.ProjectThreadStateMachine
import dev.leash.personal.ui.projects.ThreadPoint
import dev.leash.personal.ui.projects.ThreadRect
import dev.leash.personal.ui.projects.ThreadScheduleHandle
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Unit tests for Mac-parity project side pane width rules, drag math, persistence, and flight interruption. */
class ProjectPaneLayoutTest {
    @Test fun defaultWidthIs360WhenWorkspaceHasRoom() {
        assertEquals(360f, ProjectPaneLayout.resolvedPaneWidth(null, available = 820f), 0.001f)
        assertEquals(360f, ProjectPaneLayout.resolvedPaneWidth(null, available = 1000f), 0.001f)
        assertEquals(360f, ProjectPaneLayout.resolvedPaneWidth(null, available = 1600f), 0.001f)
    }

    @Test fun narrowWorkspaceLeavesAtLeast460ForCoordinator() {
        assertEquals(340f, ProjectPaneLayout.clampedPaneWidth(360f, available = 800f), 0.001f)
        assertEquals(320f, ProjectPaneLayout.clampedPaneWidth(360f, available = 780f), 0.001f)
        assertEquals(300f, ProjectPaneLayout.clampedPaneWidth(360f, available = 760f), 0.001f)
    }

    @Test fun veryNarrowWorkspaceBelow760StaysAt300() {
        assertEquals(300f, ProjectPaneLayout.clampedPaneWidth(360f, available = 759f), 0.001f)
        assertEquals(300f, ProjectPaneLayout.clampedPaneWidth(360f, available = 640f), 0.001f)
        assertEquals(300f, ProjectPaneLayout.clampedPaneWidth(500f, available = 400f), 0.001f)
        assertEquals(300f, ProjectPaneLayout.clampedPaneWidth(200f, available = 0f), 0.001f)
    }

    @Test fun wideWorkspaceHonorsTargetUpTo560() {
        assertEquals(480f, ProjectPaneLayout.clampedPaneWidth(480f, available = 1400f), 0.001f)
        assertEquals(560f, ProjectPaneLayout.clampedPaneWidth(560f, available = 1400f), 0.001f)
        assertEquals(361f, ProjectPaneLayout.clampedPaneWidth(360.6f, available = 1200f), 0.001f)
        assertEquals(360f, ProjectPaneLayout.clampedPaneWidth(360.4f, available = 1200f), 0.001f)
    }

    @Test fun draggedPastBothEndsClampsCleanly() {
        // Past max (560) in a wide workspace
        assertEquals(560f, ProjectPaneLayout.clampedPaneWidth(800f, available = 1400f), 0.001f)
        // Past available ceiling (900 - 460 = 440) in a medium workspace
        assertEquals(440f, ProjectPaneLayout.clampedPaneWidth(520f, available = 900f), 0.001f)
        // Past min (300)
        assertEquals(300f, ProjectPaneLayout.clampedPaneWidth(120f, available = 1400f), 0.001f)
    }

    @Test fun dragLeftWidensAndFollowsPointerWhenStoredWidthWasClamped() {
        // Stored 500 dp in a narrow 840 dp workspace -> displayed at 380 dp
        val displayed = ProjectPaneLayout.resolvedPaneWidth(500f, available = 840f)
        assertEquals(380f, displayed, 0.001f)
        // Dragging right (+20 dp) narrows immediately from 380 -> 360 instead of staying stuck at 380
        assertEquals(360f, ProjectPaneLayout.draggedPaneWidth(displayed, dragDeltaDp = +20f, available = 840f), 0.001f)
        // Dragging left (-40 dp) from 360 in a 1100 dp workspace widens to 400
        assertEquals(400f, ProjectPaneLayout.draggedPaneWidth(360f, dragDeltaDp = -40f, available = 1100f), 0.001f)
    }

    @Test fun prefsRoundTripAndResetProjectPaneWidth() {
        val dir = Files.createTempDirectory("project-pane-prefs")
        try {
            val file = dir.resolve("desktop.json")
            val prefs = DesktopPrefs(file)
            assertNull(prefs.double(DesktopPrefs.PROJECT_PANE_WIDTH))

            prefs.set(DesktopPrefs.PROJECT_PANE_WIDTH, 420f)
            assertEquals(420.0, DesktopPrefs(file).double(DesktopPrefs.PROJECT_PANE_WIDTH)!!, 0.001)

            // Double-click reset clears the key so it returns to default (360)
            prefs.set(DesktopPrefs.PROJECT_PANE_WIDTH, null)
            assertNull(DesktopPrefs(file).double(DesktopPrefs.PROJECT_PANE_WIDTH))
        } finally {
            dir.toFile().deleteRecursively()
        }
    }

    @Test fun flightInterruptedByDividerDragLeavesNoRowHiddenAndLandsAfterResize() {
        var nowSec = 10.0
        val scheduled = mutableListOf<Pair<Double, () -> Unit>>()
        val launched = mutableListOf<ThreadPoint>()
        val machine = ProjectThreadStateMachine(
            clockSec = { nowSec },
            scheduleAfter = { delaySec, action ->
                val item = (nowSec + delaySec) to action
                scheduled += item
                ThreadScheduleHandle { scheduled.remove(item) }
            },
        )
        machine.onFlightLaunched = { flight, _, _ -> launched += flight.curve.p3 }

        val task1 = sampleTask("t1")
        val task2 = sampleTask("t2")
        val proj = sampleProject(listOf(task1, task2))

        machine.updateContext(
            ProjectThreadStateMachine.Context(
                projectId = proj.id,
                coordinatorSessionId = "coord",
                isOpen = true,
                isWindowVisible = true,
                isPortrait = false,
                isSplit = true,
                tabIsTasks = true,
                transcriptPinned = true,
                stageWidth = 1100f,
                stageHeight = 860f,
                isDraggingDivider = false,
            ),
        )
        machine.reportCapsuleFrame("coord", ThreadRect(120f, 700f, 180f, 32f))
        machine.reportPaneViewport(ThreadRect(740f, 36f, 360f, 824f))
        machine.reportRowGeometry("t1", ProjectThreadStateMachine.RowGeometry(ThreadRect(752f, 180f, 336f, 54f), 54f, TaskRowIconCenterOffset))

        // Start a live outgoing flight for t1
        machine.handleLiveBoardTasks(proj.id, listOf("t1"), proj)
        assertTrue(machine.isTaskStaged("t1"))
        assertEquals(1, launched.size)
        // Lands near icon edge at 360 dp pane (left = 752 + 17 - 10 = 759)
        assertEquals(759f, launched[0].x, 0.5f)

        // Divider drag begins mid-flight -> interrupts immediately and reveals t1 (never left hidden)
        machine.updateContext(machine.context.copy(isDraggingDivider = true))
        assertFalse(machine.isTaskStaged("t1"))
        assertFalse(machine.isBusy)

        // Divider drag ends at a wider 480 dp pane (pane left moved from 740 -> 620)
        machine.updateContext(machine.context.copy(isDraggingDivider = false))
        machine.reportPaneViewport(ThreadRect(620f, 36f, 480f, 824f))
        machine.reportRowGeometry("t2", ProjectThreadStateMachine.RowGeometry(ThreadRect(632f, 240f, 456f, 54f), 54f, TaskRowIconCenterOffset))

        // New flight for t2 lands cleanly on the updated row geometry (632 + 17 - 10 = 639)
        machine.handleLiveBoardTasks(proj.id, listOf("t2"), proj)
        assertTrue(machine.isTaskStaged("t2"))
        assertEquals(2, launched.size)
        assertEquals(639f, launched[1].x, 0.5f)
    }

    private fun sampleTask(id: String) = ProjectTask(
        id = id,
        title = "Task $id",
        agent = "claude",
        sessionId = "sess-$id",
        earlier = emptyList(),
        status = ProjectTaskStatus.Working,
        statusAt = 1_000L,
        wait = null,
        running = true,
        step = "Working",
        summary = null,
        isolation = ProjectIsolation.Shared,
        worktree = null,
        handoff = null,
        outputs = emptyList(),
        spans = emptyList(),
        stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
        createdAt = 1_000L,
        updatedAt = 1_000L,
    )

    private fun sampleProject(tasks: List<ProjectTask>) = Project(
        id = "p1",
        name = "LeashWindows",
        tint = ProjectTint.Indigo,
        agent = "claude",
        cwd = "C:\\repo",
        workspace = null,
        coordinator = ProjectCoordinator("coord", 0L, true, 0L, "", 0L, 0L, false, emptyList(), null),
        tasks = tasks,
        counts = ProjectCounts(working = tasks.size.toLong(), waiting = 0, review = 0, done = 0),
        stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
        context = ProjectContextInfo(0, 0, "", 0L, null),
        reports = emptyList(),
        wakes = ProjectWakes(true, 0, 12, false),
        createdAt = 0L,
        updatedAt = 0L,
    )
}
