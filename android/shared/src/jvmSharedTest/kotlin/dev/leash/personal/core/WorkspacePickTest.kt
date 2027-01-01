package dev.leash.personal.core

import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.core.protocol.WorkspaceMcpServerInfo
import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import dev.leash.personal.core.protocol.WorkspacePeerSummary
import dev.leash.personal.core.protocol.WorkspaceSkillInfo
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WorkspacePickTest {
    private fun server(id: String, error: String? = null) = WorkspaceMcpServerInfo(id = id, name = id, transport = "stdio", toolCount = 1, error = error)

    private fun peer(id: String, online: Boolean = true, servers: List<String> = emptyList()) = WorkspacePeerSummary(
        peerId = id, name = "PC " + id, platform = WorkspacePeerPlatform.Windows, home = "C:\\Users\\me", roots = emptyList(),
        mcpServers = servers.map { server(it) } + server("broken", error = "no"), skills = listOf(WorkspaceSkillInfo("build", "", "", "claude")), online = online,
    )

    @Test fun theBridgesComputerIsNeverBlocked() {
        val pick = WorkspacePick.of(null, listOf(peer("a")), last = peer("a"))
        assertFalse(pick.blocked)
        assertNull(pick.ref("/x", emptySet(), emptySet()))
    }

    @Test fun aComputerThatGoesOfflineStaysTheChoiceAndBlocks() {
        val here = WorkspacePick.of("a", listOf(peer("a"), peer("b")), last = null)
        assertFalse(here.blocked)
        // Listed as offline, or gone from the list: it must not turn into the bridge's computer.
        for (peers in listOf(listOf(peer("a", online = false), peer("b")), listOf(peer("b")), emptyList())) {
            val away = WorkspacePick.of("a", peers, last = here.peer)
            assertTrue(away.blocked)
            assertEquals("PC a", away.peer?.name)
            assertEquals("a", away.ref("C:\\x", emptySet(), emptySet())?.peerId)
            assertTrue(away.choices(peers).any { it.peerId == "a" && !it.online })
        }
        assertFalse(WorkspacePick.of("a", listOf(peer("a")), last = here.peer).blocked)
        assertFalse(WorkspacePick.of(null, emptyList(), last = here.peer).blocked)
    }

    @Test fun onlyOnlineComputersAreOfferedOtherwise() {
        val peers = listOf(peer("a"), peer("b", online = false))
        assertEquals(listOf("a"), WorkspacePick.of("a", peers, null).choices(peers).map { it.peerId })
        assertEquals(listOf("a"), WorkspacePick.of(null, peers, null).choices(peers).map { it.peerId })
    }

    @Test fun whatWasSwitchedOffStaysOffWhenTheComputerAnnouncesItselfAgain() {
        val off = setOf("pg")
        val before = WorkspacePick.of("a", listOf(peer("a", servers = listOf("pg", "git"))), null)
        assertEquals(listOf("git"), before.ref("C:\\x", off, emptySet())?.mcpServers)
        val after = WorkspacePick.of("a", listOf(peer("a", servers = listOf("pg", "git", "web"))), null)
        assertEquals(listOf("git", "web"), after.ref("C:\\x", off, emptySet())?.mcpServers)
        assertEquals(emptyList<String>(), after.ref("C:\\x", off, setOf("build"))?.skills)
    }

    @Test fun aFolderOutsideTheAnnouncedOnesIsNotPermitted() {
        val nothing = peer("a")
        assertFalse(nothing.permits("C:\\Work\\App"))
        assertFalse(nothing.permits("~"))
        assertTrue("nothing entered yet", nothing.permits(" "))
        val some = nothing.copy(roots = listOf("C:\\Work\\App", "C:\\Users\\me\\code"))
        assertTrue(some.permits("c:/work/app"))
        assertTrue(some.permits("C:\\Work\\App\\src"))
        assertTrue(some.permits("~\\code\\x"))
        assertTrue(some.permits("~/code"))
        assertFalse(some.permits("C:\\Work"))
        assertFalse(some.permits("C:\\Work\\App2"))
        assertTrue("a whole drive", nothing.copy(roots = listOf("D:\\")).permits("D:\\x"))
        assertTrue("that computer knows whose worktree it is", nothing.permits("C:\\Users\\me\\.leash\\worktrees\\p\\t"))
    }

    @Test fun aTasksWorktreeIsNoRecentFolder() {
        fun session(id: String, root: String) = SessionSummary(id, "claude", root, null, 0L, false, 0, workspace = SessionWorkspaceRef(peerId = "a", root = root))
        val state = AppState(sessions = listOf(session("task", "C:\\Users\\me\\.leash\\worktrees\\p\\t"), session("own", "C:\\Work\\App")))
        assertEquals(listOf("C:\\Work\\App"), state.recentLocalFolders("a"))
    }

    @Test fun aConversationShowsTheFolderOnItsOwnComputer() {
        val pc = peer("a").copy(home = "C:\\Users\\me")
        fun session(id: String, root: String, peerId: String? = "a") =
            SessionSummary(id, "claude", root, null, 0L, false, 0, workspace = peerId?.let { SessionWorkspaceRef(peerId = it, root = root) })
        val state = AppState(
            bridgeHome = "/config", workspacePeers = listOf(pc),
            sessions = listOf(session("pc", "C:\\Users\\me\\workspace"), session("cloud", "/config/workspace", peerId = null)),
        )
        // whatever folder the agent itself runs in on the bridge's computer
        assertEquals("~\\workspace", state.folderShown(ChatStore("pc").apply { agent = "claude"; cwd = "/config" }))
        assertEquals("~/workspace", state.folderShown(ChatStore("cloud").apply { agent = "claude"; cwd = "/config/workspace" }))
        assertNull(state.folderShown(ChatStore("unknown")))
        assertEquals("~", state.folderShown(session("x", "c:/users/ME")))
        assertEquals("C:\\Users\\me2\\x", state.folderShown(session("x", "C:\\Users\\me2\\x")))
        assertEquals("D:\\Work", state.folderShown(session("x", "D:\\Work")))
        // a computer that is away
        assertEquals("~\\workspace", state.folderShown(session("x", "C:\\Users\\me\\workspace", "away")))
        assertEquals("~/app", state.folderShown(session("x", "/Users/me/app", "away")))
        assertEquals("/config/workspace", state.folderShown(session("x", "/config/workspace", "away")))
    }

    @Test fun aFileInTheConversationsDesktopFolderIsReadThere() {
        fun session(id: String, root: String?) = SessionSummary(id, "claude", root ?: "/Users/me", null, 0L, false, 0, workspace = root?.let { SessionWorkspaceRef(peerId = "a", root = it) })
        val state = AppState(sessions = listOf(session("win", "C:\\Work\\App"), session("mac", "/Users/me/app"), session("cloud", null)))
        assertEquals("win", state.fileSession("C:\\Work\\App\\out\\w.html", "win"))
        assertEquals("win", state.fileSession("/c:/work/app/w.html", "win"))
        assertNull(state.fileSession("C:\\Work\\App2\\w.html", "win"))
        assertNull(state.fileSession("C:\\Work\\App\\..\\w.html", "win"))
        // The agent's own files are on the bridge's computer.
        assertNull(state.fileSession("/config/.gemini/brain/w.html", "win"))
        assertEquals("mac", state.fileSession("/Users/me/app/w.html", "mac"))
        assertNull(state.fileSession("/Users/me/App/w.html", "mac"))
        assertNull(state.fileSession("/Users/me/w.html", "mac"))
        assertNull(state.fileSession("/Users/me/w.html", "cloud"))
        assertNull(state.fileSession("/Users/me/w.html", null))
    }

    @Test fun initialPeerSkipsLocalWhenBridgeIsThisComputer() {
        val local = peer("this-pc")
        val other = peer("other-pc")
        assertEquals("this-pc", WorkspacePick.initialPeerId(localEnabled = true, localPeerId = "this-pc", peers = listOf(local), bridgeIsThisComputer = false))
        assertNull(WorkspacePick.initialPeerId(localEnabled = true, localPeerId = "this-pc", peers = listOf(local), bridgeIsThisComputer = true))
        assertNull(WorkspacePick.initialPeerId(localEnabled = true, localPeerId = "this-pc", peers = listOf(local, other), bridgeIsThisComputer = true))
        assertNull(WorkspacePick.initialPeerId(localEnabled = false, localPeerId = "this-pc", peers = listOf(local), bridgeIsThisComputer = false))
        assertNull(WorkspacePick.initialPeerId(localEnabled = true, localPeerId = "this-pc", peers = listOf(peer("this-pc", online = false)), bridgeIsThisComputer = false))
    }

    @Test fun omittingLocalPeerDropsPreselectedChoiceAndLeavesOtherPeers() {
        val local = peer("this-pc")
        val other = peer("other-pc")

        // Case 2: same computer alone -> local peer falls to null and no choices remain
        val alone = WorkspacePick.of("this-pc", listOf(local), last = local, omitPeerId = "this-pc")
        assertNull(alone.id)
        assertNull(alone.peer)
        assertFalse(alone.blocked)
        assertNull(alone.ref("C:\\x", emptySet(), emptySet()))
        assertEquals(emptyList<String>(), alone.choices(listOf(local), omitPeerId = "this-pc").map { it.peerId })

        // Case 3: same computer with another peer -> local peer falls to null, other peer stays offered
        val withOther = WorkspacePick.of("this-pc", listOf(local, other), last = local, omitPeerId = "this-pc")
        assertNull(withOther.id)
        assertEquals(listOf("other-pc"), withOther.choices(listOf(local, other), omitPeerId = "this-pc").map { it.peerId })

        // Choosing the other peer still works and stays blocked if it goes offline
        val pickedOther = WorkspacePick.of("other-pc", listOf(local, other), last = null, omitPeerId = "this-pc")
        assertEquals("other-pc", pickedOther.id)
        assertFalse(pickedOther.blocked)
        val otherAway = WorkspacePick.of("other-pc", listOf(local), last = other, omitPeerId = "this-pc")
        assertTrue(otherAway.blocked)
        assertEquals(listOf("other-pc"), otherAway.choices(listOf(local), omitPeerId = "this-pc").map { it.peerId })
    }
}
