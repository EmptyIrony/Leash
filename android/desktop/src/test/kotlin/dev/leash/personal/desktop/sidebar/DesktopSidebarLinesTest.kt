package dev.leash.personal.desktop.sidebar

import dev.leash.personal.core.AppState
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.ui.list.SidebarItem
import dev.leash.personal.ui.list.SidebarSections
import org.junit.Assert.assertEquals
import org.junit.Test

class DesktopSidebarLinesTest {
    private fun session(id: String, cwd: String, pending: Int = 0, running: Boolean = false) =
        SessionSummary(id, "claude", cwd, id, 0L, running, pending)

    private fun project(id: String, name: String) = Project(
        id = id,
        name = name,
        tint = ProjectTint.Indigo,
        agent = "claude",
        cwd = "/work/$name",
        coordinator = ProjectCoordinator(
            sessionId = "coord-$id",
            since = 0L,
            running = false,
            pending = 0L,
            step = "",
            contextUsed = null,
            contextSize = null,
            crowded = false,
            earlier = emptyList(),
            error = null,
        ),
        tasks = emptyList(),
        counts = ProjectCounts(0, 0, 0, 0),
        stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
        context = ProjectContextInfo(1, 0, "", null, null),
        reports = emptyList(),
        wakes = ProjectWakes(enabled = true, used = 0, limit = 12, held = false),
        createdAt = 0L,
        updatedAt = 0L,
    )

    @Test fun usageSitsBeforeProjectsWhenProjectsExist() {
        val state = AppState(
            sessions = listOf(
                session("wait-1", "/work/a", pending = 1),
                session("run-1", "/work/a", running = true),
                session("chat-1", "/work/a"),
            ),
        )
        val snap = SidebarSections.snapshot(state, emptySet(), null, "")
        val board = ProjectsBoard(
            projects = listOf(project("p1", "LeashWindows"), project("p2", "Other")),
            archived = emptyList(),
            waiting = 0L,
            updatedAt = 0L,
        )

        val lines = sidebarLines(
            snap = snap,
            openThreads = emptyList(),
            projectsBoard = board,
            threadsExpanded = true,
            expanded = setOf("/work/a"),
            searching = false,
            uncapped = emptySet(),
        )

        assertEquals(
            listOf(
                "page:Home",
                "page:Team",
                "page:Usage",
                "page:projects",
                "project:p1",
                "project:p2",
                "status",
                "needs",
                "needs:wait-1",
                "working",
                "working:run-1",
                "conversations",
                "folder:/work/a",
                "row:/work/a:chat-1",
            ),
            lines.map { it.key },
        )
    }

    @Test fun orderWithoutProjectsKeepsHomeTeamUsageThenRest() {
        val state = AppState(sessions = listOf(session("chat-1", "/work/a")))
        val snap = SidebarSections.snapshot(state, emptySet(), null, "")

        val lines = sidebarLines(
            snap = snap,
            openThreads = emptyList(),
            projectsBoard = null,
            threadsExpanded = true,
            expanded = setOf("/work/a"),
            searching = false,
            uncapped = emptySet(),
        )

        assertEquals(
            listOf(
                "page:Home",
                "page:Team",
                "page:Usage",
                "status",
                "conversations",
                "folder:/work/a",
                "row:/work/a:chat-1",
            ),
            lines.map { it.key },
        )
    }

    @Test fun keyboardOrderMatchesDrawnPageOrder() {
        val state = AppState(sessions = listOf(session("chat-1", "/work/a")))
        val snap = SidebarSections.snapshot(state, emptySet(), null, "")
        val board = ProjectsBoard(
            projects = listOf(project("p1", "LeashWindows")),
            archived = emptyList(),
            waiting = 0L,
            updatedAt = 0L,
        )
        val lines = sidebarLines(snap, emptyList(), board, threadsExpanded = true, expanded = setOf("/work/a"), searching = false, uncapped = emptySet())
        val keyboard = SidebarSections.keyboardOrder(snap, emptyList(), threadsExpanded = true, expanded = setOf("/work/a"), searching = false, uncapped = emptySet())

        val pageIndices = listOf(SidebarItem.Home, SidebarItem.Team, SidebarItem.Usage).map { item ->
            lines.indexOfFirst { it == SidebarLine.Page(item) }
        }
        assertEquals(listOf(0, 1, 2), pageIndices)
        assertEquals(listOf(SidebarItem.Home, SidebarItem.Team, SidebarItem.Usage), keyboard.take(3))
    }
}
