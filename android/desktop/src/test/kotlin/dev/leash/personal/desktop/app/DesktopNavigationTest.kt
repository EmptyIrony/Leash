package dev.leash.personal.desktop.app

import dev.leash.personal.core.AppState
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.team.TeamApproval
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamThread
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
}
