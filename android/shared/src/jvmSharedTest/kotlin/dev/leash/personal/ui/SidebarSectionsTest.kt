package dev.leash.personal.ui

import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppState
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.ui.list.FolderGroup
import dev.leash.personal.ui.list.SidebarItem
import dev.leash.personal.ui.list.SidebarSections
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SidebarSectionsTest {
    private fun s(id: String, cwd: String, agent: String = "claude", title: String? = id, pending: Int = 0, running: Boolean = false) =
        SessionSummary(id, agent, cwd, title, 0L, running, pending)

    private fun agent(id: String, home: String? = null) = AgentInfo(id, id, "ready", home = home)

    private val two = listOf(agent("claude", "/home/me"), agent("agy", "/Users/me"))

    @Test fun sectionsInOrderAndFoldersByShortPath() {
        val st = AppState(
            agents = two,
            sessions = listOf(
                s("a", "/home/me/p/x"), s("b", "/home/me/p/y", pending = 2), s("c", "/home/me/p/x", running = true),
                s("d", "/home/me"), s("e", "/Users/me", agent = "agy"), s("f", "/home/me/p/x/"),
            ),
        )
        val snap = SidebarSections.snapshot(st, emptySet(), null, "")
        assertEquals(listOf("b"), snap.needsYou.map { it.id })
        assertEquals(listOf("c"), snap.working.map { it.id })
        // both homes share General; a trailing slash is the same folder
        assertEquals(listOf("~/p/x", SidebarSections.GENERAL_FOLDER), snap.folders.map { it.id })
        assertEquals(listOf("a", "f"), snap.folders[0].items.map { it.id })
        assertEquals(listOf("d", "e"), snap.folders[1].items.map { it.id })
    }

    @Test fun liveTurnsCountAsWorking() {
        val st = AppState(sessions = listOf(s("a", "/p"), s("b", "/p")), running = setOf("b"))
        assertEquals(listOf("b"), SidebarSections.snapshot(st, emptySet(), null, "").working.map { it.id })
    }

    @Test fun threadConversationsHideUnlessSelectedWaitingSearchedOrShown() {
        val rows = listOf(s("t1", "/p"), s("t2", "/p"), s("t3", "/p", pending = 1), s("x", "/p"))
        val threads = setOf("t1", "t2", "t3")
        val st = AppState(sessions = rows)
        assertEquals(listOf("t2", "t3", "x"), SidebarSections.snapshot(st, threads, "t2", "").all.map { it.id })
        assertEquals(4, SidebarSections.snapshot(st, threads, null, "p").all.size)
        assertEquals(4, SidebarSections.snapshot(st.copy(showThreadSessions = true), threads, null, "").all.size)
    }

    @Test fun taskWorktreesHideUnlessSelectedWaitingSearchedOrShown() {
        val rows = listOf(
            s("wt1", "/home/me/.leash/worktrees/0c5c68b6/a1"),
            s("wt2", "/home/me/.leash/worktrees/0c5c68b6/a2", running = true),
            s("wt3", "/home/me/.leash/worktrees/0c5c68b6/a3", pending = 1),
            s("wt4", "/home/me/.leash/worktrees/0c5c68b6/a4"),
            s("real", "/home/me/workspace/Leash"),
        )
        val st = AppState(agents = two, sessions = rows)
        val snap = SidebarSections.snapshot(st, emptySet(), "wt4", "")
        assertEquals(listOf("wt3", "wt4", "real"), snap.all.map { it.id })
        assertEquals(listOf("wt3"), snap.needsYou.map { it.id })
        assertEquals(emptyList<String>(), snap.working.map { it.id })
        assertEquals(listOf("~/.leash/worktrees/0c5c68b6/a4", "~/workspace/Leash"), snap.folders.map { it.id })

        assertEquals(4, SidebarSections.snapshot(st, emptySet(), null, "worktrees").all.size)
        assertEquals(5, SidebarSections.snapshot(st.copy(showThreadSessions = true), emptySet(), null, "").all.size)
    }

    @Test fun filterNeedsSeveralAgentsAndAKnownOne() {
        val rows = listOf(s("a", "/p"), s("b", "/q", agent = "agy"))
        val st = AppState(agents = two, sessions = rows, agentFilter = "agy")
        assertEquals("agy", SidebarSections.filterAgent(st))
        assertEquals(listOf("b"), SidebarSections.snapshot(st, emptySet(), null, "").all.map { it.id })
        assertNull(SidebarSections.filterAgent(st.copy(agentFilter = "codex")))
        assertNull(SidebarSections.filterAgent(st.copy(agents = two.take(1))))
        assertEquals(2, SidebarSections.snapshot(st.copy(agentFilter = "codex"), emptySet(), null, "").all.size)
    }

    @Test fun theFilterHidesNeitherRequestsNorRunningConversations() {
        val rows = listOf(s("ask", "/p", pending = 1), s("run", "/p", running = true), s("live", "/p"), s("a", "/p"), s("b", "/q", agent = "agy"))
        val st = AppState(agents = two, sessions = rows, running = setOf("live"))
        for (filter in listOf("all", "agy", "claude")) {
            val snap = SidebarSections.snapshot(st.copy(agentFilter = filter), emptySet(), null, "")
            assertEquals(filter, listOf("ask"), snap.needsYou.map { it.id })
            assertEquals(filter, listOf("run", "live"), snap.working.map { it.id })
        }
        val agy = SidebarSections.snapshot(st.copy(agentFilter = "agy"), emptySet(), null, "")
        assertEquals(listOf("/q"), agy.folders.map { it.id })
        assertEquals(false, agy.filterIsEmpty)
        val none = SidebarSections.snapshot(st.copy(agentFilter = "agy", sessions = rows.dropLast(1)), emptySet(), null, "")
        assertEquals(true, none.filterIsEmpty)
        assertEquals(listOf("ask", "run", "live"), none.all.map { it.id })
    }

    @Test fun showMoreUncapsAFolder() {
        val g = FolderGroup("f", "claude", "/p", (1..9).map { s("r$it", "/p") })
        assertEquals(4, SidebarSections.visibleItems(g, false, emptySet()).second)
        assertEquals(9 to 0, SidebarSections.visibleItems(g, false, setOf("f")).let { it.first.size to it.second })
        assertEquals(0, SidebarSections.visibleItems(g, true, emptySet()).second)
    }

    @Test fun expansionLoadsSavedOrTheNewestFolder() {
        assertEquals(setOf("a", "b"), SidebarSections.loadExpansion("b\na", "z"))
        assertEquals(emptySet<String>(), SidebarSections.loadExpansion("", "z"))
        assertEquals(setOf("z"), SidebarSections.loadExpansion(null, "z"))
        assertNull(SidebarSections.loadExpansion(null, null))
        assertEquals("a\nb", SidebarSections.saveExpansion(setOf("b", "a")))
    }

    @Test fun keyboardVisitsDrawnRowsAndClamps() {
        val st = AppState(sessions = listOf(s("n", "/p", pending = 1), s("w", "/p", running = true), s("a", "/p"), s("b", "/q")))
        val snap = SidebarSections.snapshot(st, emptySet(), null, "")
        val order = SidebarSections.keyboardOrder(snap, listOf("t"), threadsExpanded = true, expanded = setOf("/p"), searching = false, uncapped = emptySet())
        assertEquals(
            listOf(
                SidebarItem.Home, SidebarItem.Team, SidebarItem.Usage, SidebarItem.NeedsYou("n"), SidebarItem.Thread("t"),
                SidebarItem.Working("w"), SidebarItem.InFolder("/p", "a"),
            ),
            order,
        )
        assertEquals(5, SidebarSections.keyboardOrder(snap, listOf("t"), false, emptySet(), false, emptySet()).size)
        // a selection that is not listed: from the top, whichever way
        assertEquals(0, SidebarSections.step(5, null, 1))
        assertEquals(0, SidebarSections.step(5, null, -1))
        assertEquals(4, SidebarSections.step(5, 4, 1))
        assertEquals(0, SidebarSections.step(5, 0, -1))
        assertEquals(3, SidebarSections.step(5, 2, 1))
        assertNull(SidebarSections.step(0, null, 1))
    }
}
