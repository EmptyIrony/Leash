package dev.leash.personal.desktop.app

import dev.leash.personal.core.ActivityGroup
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.ToolItem
import dev.leash.personal.core.TurnChanges
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectPastSession
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTaskWait
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.protocol.SessionProjectRef
import dev.leash.personal.core.team.TeamApproval
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.desktop.projects.ProjectDrafts
import dev.leash.personal.ui.list.SidebarSections
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The window's navigation without a window: history, split panes, Team and Next Pending (ios MacNavigation's rules). */
class DesktopNavigationTest {
    private val nav = DesktopNavigation()

    @Test fun historyRecordsEachChangeAndBackForwardWalkIt() {
        nav.select("a")
        assertFalse("nothing before the first selection", nav.canGoBack)
        nav.select("b")
        nav.select("c")
        assertTrue(nav.canGoBack)
        nav.goBack()
        assertEquals("b", nav.selection)
        assertTrue(nav.canGoForward)
        nav.goBack()
        assertEquals("a", nav.selection)
        assertFalse(nav.canGoBack)
        nav.goForward()
        nav.goForward()
        assertEquals("c", nav.selection)
        assertFalse(nav.canGoForward)
    }

    @Test fun aNewSelectionClearsForwardAndTheSameOneIsNotRecorded() {
        nav.select("a")
        nav.select("b")
        nav.goBack()
        nav.select("x")
        assertFalse(nav.canGoForward)
        nav.select("x")
        nav.goBack()
        assertEquals("a", nav.selection)
        assertFalse(nav.canGoBack)
    }

    @Test fun historyKeepsTheLatestForty() {
        for (i in 0..50) nav.select("s$i")
        var steps = 0
        while (nav.canGoBack) { nav.goBack(); steps++ }
        assertEquals(DesktopNavigation.HISTORY_CAP, steps)
        assertEquals("s10", nav.selection)
    }

    @Test fun leavingConversationsResetsTheFocusedPane() {
        nav.select("a")
        nav.openSplitView("b")
        assertEquals(SplitPane.Split, nav.focusedPane)
        nav.openTeam()
        assertEquals(SplitPane.Primary, nav.focusedPane)
        assertEquals(DesktopNavigation.TEAM_TAG, nav.selection)
    }

    @Test fun splitPaneClicksOpenIntoTheFocusedPaneAndSwap() {
        nav.select("a")
        nav.openSplitView("b")
        assertTrue(nav.isSplitActive)
        nav.openConversation("c")
        assertEquals("a", nav.selection)
        assertEquals("c", nav.splitSessionId)
        // the primary conversation clicked in the split pane: the two swap
        nav.openConversation("a")
        assertEquals("c", nav.selection)
        assertEquals("a", nav.splitSessionId)
        // primary focused, clicking the split one swaps them back
        nav.focusPane(SplitPane.Primary)
        nav.openConversation("a")
        assertEquals("a", nav.selection)
        assertEquals("c", nav.splitSessionId)
    }

    @Test fun withoutSplitAConversationOpensInThePrimaryPane() {
        nav.openConversation("a")
        assertEquals("a", nav.selection)
        assertEquals(SplitPane.Primary, nav.focusedPane)
        assertFalse(nav.isSplitActive)
    }

    @Test fun threadsLiveInTheTeamArea() {
        nav.openTeam(TeamTab.Schedules)
        nav.openThread("t1")
        assertEquals(TeamTab.Board, nav.teamTab)
        assertEquals("t1", nav.selectedThreadId)
        assertTrue(DesktopNavigation.isTeamArea(nav.selection))
        nav.closeThread()
        assertEquals(DesktopNavigation.TEAM_TAG, nav.selection)
        nav.openTeamNew(TeamNewRequest.Schedule)
        assertEquals(TeamTab.Schedules, nav.teamTab)
        assertEquals(TeamNewRequest.Schedule, nav.teamNew)
    }

    @Test fun nextPendingPrefersTheOldestRequestThenAThreadAwaitingApproval() {
        val req = { key: String, sid: String -> PendingRequest(key = key, method = "session/request_permission", sessionId = sid, params = JsonObject(emptyMap())) }
        val state = AppState(pending = mapOf("k2" to req("k2", "s2"), "k1" to req("k1", "s1")))
        val board = TeamBoard(threads = listOf(TeamThread(id = "t1", title = "T", approval = TeamApproval("a", "b", "", "", TeamApproval.Reason.Limit))))
        assertEquals(PendingJump.Conversation, nav.jumpToNextPending(state, board))
        assertEquals("s1", nav.selection)
        assertEquals(PendingJump.Thread, nav.jumpToNextPending(AppState(), board))
        assertEquals("t1", nav.selectedThreadId)
        assertEquals(PendingJump.Nothing, nav.jumpToNextPending(AppState(), TeamBoard()))
    }

    @Test fun autoPlacementFollowsTheWindowShape() {
        nav.windowWidth = 1400f
        nav.windowHeight = 900f
        assertEquals(InspectorPlacement.Trailing, nav.effectiveInspectorPlacement)
        nav.windowWidth = 900f
        assertEquals(InspectorPlacement.Bottom, nav.effectiveInspectorPlacement)
        nav.toggleInspectorDockPosition()
        assertEquals(InspectorPlacement.Trailing, nav.inspectorPlacement)
        assertTrue(nav.showInspector)
    }

    @Test fun aFileOpensOnItsTabWhicheverWasOpen() {
        for (tab in InspectorTab.entries) {
            nav.inspectorTab = tab
            nav.showInspector = false
            nav.inspectFile("/src/Parser.kt")
            assertTrue(nav.showInspector)
            assertEquals("from $tab", InspectorTab.Files, nav.inspectorTab)
            assertEquals(InspectorTarget.File("/src/Parser.kt"), nav.inspectorTarget)
        }
    }

    /** ios: a file covers Changes and Files alike, so without it the tab is the one from before. */
    @Test fun aClosedFileLeadsBackToTheTabItCovered() {
        nav.inspectFile("/a.kt")
        nav.inspectFile("/b.kt")
        nav.clearInspectorTarget()
        assertEquals(InspectorTab.Changes, nav.inspectorTab)
        nav.inspectorTab = InspectorTab.Files
        nav.inspectFile("/a.kt")
        nav.clearInspectorTarget()
        assertEquals(InspectorTab.Files, nav.inspectorTab)
    }

    @Test fun aTabPickedOverAFileStays() {
        nav.inspectFile("/a.kt")
        nav.inspectorTab = InspectorTab.Split
        nav.clearInspectorTarget()
        assertEquals(InspectorTab.Split, nav.inspectorTab)
        nav.inspectorTab = InspectorTab.Changes
        nav.inspectFile("/a.kt")
        nav.browseFiles()
        nav.clearInspectorTarget()
        assertEquals(InspectorTab.Files, nav.inspectorTab)
    }

    private val changes = TurnChanges.from(ActivityGroup(randomUuid(), mutableListOf(ChatEntry.Tool(ToolItem("t").apply { kind = "edit"; status = "completed"; editedPath = "/a.kt" }))))!!

    @Test fun whatIsShownOfTheSecondConversationGoesWithIt() {
        fun inspected(vararg targets: InspectorTarget, leave: () -> Unit) {
            for (t in targets) {
                nav.panelShown("a")
                nav.openSplitView("b")
                nav.sessionsChanged(setOf("a", "b", "c"))
                when (t) {
                    is InspectorTarget.File -> nav.inspectFile(t.path, t.sessionId)
                    is InspectorTarget.Changes -> nav.inspectChanges(t.changes, t.sessionId)
                }
                assertEquals(t, nav.inspectorTarget)
                leave()
                assertEquals(if (t.sessionId == null) t else null, nav.inspectorTarget)
            }
        }
        val all = arrayOf(InspectorTarget.File("/a.kt", "b"), InspectorTarget.Changes(changes, "b"), InspectorTarget.File("/a.kt"), InspectorTarget.Changes(changes))
        inspected(*all) { nav.showInspector = false }
        inspected(*all) { nav.splitSessionId = "c" }
        inspected(*all) { nav.sessionsChanged(setOf("a", "c")) }
        // another one goes, or the list is not there for a moment
        nav.inspectChanges(changes, "b")
        nav.sessionsChanged(setOf("a", "b", "c"))
        nav.sessionsChanged(emptySet())
        nav.sessionsChanged(setOf("a", "b"))
        nav.inspectorTab = InspectorTab.Split
        assertEquals(InspectorTarget.Changes(changes, "b"), nav.inspectorTarget)
    }

    @Test fun theSplitTabKeepsTheConversationWhoseChangesAreShown() {
        nav.panelShown("a")
        nav.openSplitView()   // the app picked one
        nav.inspectChanges(changes, "b")
        assertEquals("b", nav.splitSessionId)
    }

    @Test fun whatIsShownStaysInThePanelItWasOpenedIn() {
        nav.panelShown("a")
        nav.inspectChanges(changes)
        nav.panelLeft("a")
        nav.panelShown("a")
        assertNotNull(nav.inspectorTarget)
        nav.panelLeft("a")
        nav.panelShown("b")
        assertNull(nav.inspectorTarget)
        // a project's page has no panel
        nav.panelLeft("b")
        nav.inspectChanges(changes, "coordinator")
        assertNull(nav.splitSessionId)
        nav.panelShown("b")
        assertNull(nav.inspectorTarget)
    }

    @Test fun anOpenRequestClosesTheOverlays() {
        nav.showQuickSwitcher = true
        nav.showNew = true
        nav.consumeOpenRequest("s9", null)
        assertEquals("s9", nav.selection)
        assertFalse(nav.showQuickSwitcher)
        assertFalse(nav.showNew)
        nav.consumeOpenRequest("s9", "t4")
        assertEquals("t4", nav.selectedThreadId)
        assertNull(DesktopNavigation.threadId("s9"))
    }

    private fun sampleTask(
        id: String,
        sessionId: String?,
        status: ProjectTaskStatus = ProjectTaskStatus.Working,
        statusAt: Long = 1_000L,
        wait: ProjectTaskWait? = null,
        earlier: List<ProjectPastSession> = emptyList(),
    ) = ProjectTask(
        id = id,
        title = "Task $id",
        agent = "claude",
        sessionId = sessionId,
        earlier = earlier,
        status = status,
        statusAt = statusAt,
        wait = wait,
        running = status == ProjectTaskStatus.Working,
        step = "",
        summary = null,
        isolation = ProjectIsolation.Shared,
        worktree = null,
        handoff = null,
        outputs = emptyList(),
        spans = emptyList(),
        stats = ProjectStats(1, 1, 1000, 0, 0, 0, 0, 0, 0),
        createdAt = 500L,
        updatedAt = statusAt,
    )

    private fun sampleBoard(
        coordSessionId: String? = "s-coord",
        coordEarlier: List<ProjectPastSession> = listOf(ProjectPastSession("claude", "s-coord-old", 50L, 100L)),
        tasks: List<ProjectTask> = listOf(
            sampleTask("t1", "s-task-1", earlier = listOf(ProjectPastSession("claude", "s-task-old", 100L, 200L))),
        ),
    ) = ProjectsBoard(
        projects = listOf(
            Project(
                id = "p1",
                name = "Leash",
                tint = ProjectTint.Indigo,
                agent = "claude",
                cwd = "/Users/me/Leash",
                workspace = null,
                coordinator = ProjectCoordinator(
                    sessionId = coordSessionId,
                    since = 100L,
                    running = false,
                    pending = 0L,
                    step = "",
                    contextUsed = null,
                    contextSize = null,
                    crowded = false,
                    earlier = coordEarlier,
                    error = null,
                ),
                tasks = tasks,
                counts = ProjectCounts(
                    working = tasks.count { it.status == ProjectTaskStatus.Working }.toLong(),
                    waiting = tasks.count { it.status == ProjectTaskStatus.WaitingOnYou }.toLong(),
                    review = tasks.count { it.status == ProjectTaskStatus.ReadyForReview }.toLong(),
                    done = tasks.count { it.status == ProjectTaskStatus.Done }.toLong(),
                ),
                stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
                context = ProjectContextInfo(1, 0, "", null, null),
                reports = emptyList(),
                wakes = ProjectWakes(enabled = true, used = 0L, limit = 12L, held = false),
                createdAt = 100L,
                updatedAt = 2_000L,
            ),
        ),
        archived = emptyList(),
        waiting = tasks.count { it.status == ProjectTaskStatus.WaitingOnYou }.toLong(),
        updatedAt = 2_000L,
    )

    @Test fun openOwnerRoutesActiveCoordinatorAndTaskToProjectAndKeepsOthersBare() {
        val board = sampleBoard()
        val drafts = HashMap<String, ProjectDrafts>()
        val openTask = { pid: String, tid: String -> drafts.getOrPut(pid) { ProjectDrafts() }.openTask(tid) }

        // Coordinator opens the project page without opening a task.
        nav.openOwner("s-coord", board, openTask)
        assertEquals(DesktopNavigation.projectTag("p1"), nav.selection)
        assertNull(drafts["p1"]?.openTaskId)

        // Task opens the project page at that task.
        nav.openOwner("s-task-1", board, openTask)
        assertEquals(DesktopNavigation.projectTag("p1"), nav.selection)
        assertEquals("t1", drafts["p1"]?.openTaskId)

        // Earlier coordinator, earlier task, and ordinary conversations open bare.
        for (sid in listOf("s-coord-old", "s-task-old", "ordinary")) {
            nav.openOwner(sid, board, openTask)
            assertEquals(sid, nav.selection)
        }

        // Split view stays inactive on a project page and still works for ordinary conversations.
        nav.select("ordinary")
        nav.openSplitView("other")
        assertTrue(nav.isSplitActive)
        nav.openOwner("s-coord", board, openTask)
        assertFalse(nav.isSplitActive)
        assertEquals(SplitPane.Primary, nav.focusedPane)
    }

    @Test fun jumpToNextPendingWalksProjectWaitsThenConversationsThenThreads() {
        val req = { key: String, sid: String, at: Long ->
            PendingRequest(key = key, method = "session/request_permission", sessionId = sid, params = JsonObject(emptyMap()), createdAtMs = at)
        }
        val waitTask = sampleTask(
            id = "t-wait",
            sessionId = "s-task-wait",
            status = ProjectTaskStatus.WaitingOnYou,
            statusAt = 1_500L,
            wait = ProjectTaskWait(ProjectWaitReason.Decision, at = 1_500L, requestKey = null, detail = "Choose A or B"),
        )
        val permTask = sampleTask(
            id = "t-perm",
            sessionId = "s-task-perm",
            status = ProjectTaskStatus.WaitingOnYou,
            statusAt = 2_500L,
            wait = ProjectTaskWait(ProjectWaitReason.Permission, at = 2_500L, requestKey = "k-task", detail = null),
        )
        val board = sampleBoard(tasks = listOf(waitTask, permTask))
        val state = AppState(
            projectsBoard = board,
            pending = mapOf(
                "k-coord" to req("k-coord", "s-coord", 1_000L),
                "k-task" to req("k-task", "s-task-perm", 2_500L),
                "k-ord" to req("k-ord", "s-ordinary", 3_000L),
            ),
        )
        val team = TeamBoard(threads = listOf(TeamThread(id = "th1", title = "T", approval = TeamApproval("a", "b", "", "", TeamApproval.Reason.Limit))))
        val opened = mutableListOf<Pair<String, String>>()
        val openTask = { pid: String, tid: String -> opened += pid to tid }

        // 1. Coordinator wait (oldest, sinceMs = 1000) -> project page, no task opened.
        assertEquals(PendingJump.Project, nav.jumpToNextPending(state, team, openTask))
        assertEquals(DesktopNavigation.projectTag("p1"), nav.selection)
        assertTrue(opened.isEmpty())

        // 2. Decision task wait (sinceMs = 1500, no PendingRequest) -> project page at t-wait.
        assertEquals(PendingJump.Project, nav.jumpToNextPending(state, team, openTask))
        assertEquals(DesktopNavigation.projectTag("p1"), nav.selection)
        assertEquals(listOf("p1" to "t-wait"), opened)

        // 3. Permission task wait (sinceMs = 2500, covered by project wait so not visited twice) -> project page at t-perm.
        assertEquals(PendingJump.Project, nav.jumpToNextPending(state, team, openTask))
        assertEquals(listOf("p1" to "t-wait", "p1" to "t-perm"), opened)

        // 4. Ordinary conversation request -> bare conversation.
        assertEquals(PendingJump.Conversation, nav.jumpToNextPending(state, team, openTask))
        assertEquals("s-ordinary", nav.selection)

        // 5. Team thread approval -> Team thread.
        assertEquals(PendingJump.Thread, nav.jumpToNextPending(state, team, openTask))
        assertEquals("th1", nav.selectedThreadId)

        // 6. Wraps back to the first stop.
        assertEquals(PendingJump.Project, nav.jumpToNextPending(state, team, openTask))
        assertEquals(DesktopNavigation.projectTag("p1"), nav.selection)
    }

    @Test fun consumeOpenRequestRoutesProjectLinksAndProjectOwnedNotifications() {
        val board = sampleBoard()
        val drafts = HashMap<String, ProjectDrafts>()
        val openTask = { pid: String, tid: String -> drafts.getOrPut(pid) { ProjectDrafts() }.openTask(tid) }

        // Direct leash://project link with task.
        nav.consumeOpenRequest("", null, projectId = "p1", taskId = "t1", projectsBoard = board, openTask = openTask)
        assertEquals(DesktopNavigation.projectTag("p1"), nav.selection)
        assertEquals("t1", drafts["p1"]?.openTaskId)

        // Notification carrying the coordinator's session id -> project page.
        nav.select("ordinary")
        nav.consumeOpenRequest("s-coord", null, projectsBoard = board, openTask = openTask)
        assertEquals(DesktopNavigation.projectTag("p1"), nav.selection)

        // Notification carrying a task's session id -> project page at that task.
        drafts.clear()
        nav.consumeOpenRequest("s-task-1", null, projectsBoard = board, openTask = openTask)
        assertEquals(DesktopNavigation.projectTag("p1"), nav.selection)
        assertEquals("t1", drafts["p1"]?.openTaskId)

        // Ordinary conversation notification -> bare conversation.
        nav.consumeOpenRequest("ordinary", null, projectsBoard = board, openTask = openTask)
        assertEquals("ordinary", nav.selection)
    }

    @Test fun leavingSelectedProjectConversationDropsTheRowWithoutJumpingSelection() {
        val taskRef = SessionProjectRef(id = "p1", name = "Leash", taskId = "t1", earlier = false, archived = false)
        val state = AppState(
            sessions = listOf(
                SessionSummary("s-task-1", "claude", "/Users/me/Leash", "Task 1", 0L, running = false, pendingCount = 0, project = taskRef),
                SessionSummary("s-ord", "claude", "/Users/me/Leash", "Ordinary", 0L, running = false, pendingCount = 0),
            ),
        )
        // Bare conversation opened from a task's own menu: stays visible while selected.
        nav.openConversation("s-task-1")
        assertEquals("s-task-1", nav.selection)
        assertEquals(listOf("s-task-1", "s-ord"), SidebarSections.snapshot(state, emptySet(), nav.selection, "").all.map { it.id })

        // User navigates elsewhere (Home): row disappears and selection stays at Home without jumping.
        nav.select(null)
        assertNull(nav.selection)
        assertEquals(listOf("s-ord"), SidebarSections.snapshot(state, emptySet(), nav.selection, "").all.map { it.id })
    }
}
