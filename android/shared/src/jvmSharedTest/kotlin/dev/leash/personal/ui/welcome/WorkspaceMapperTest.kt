package dev.leash.personal.ui.welcome

import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppState
import dev.leash.personal.core.SessionSummary
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class WorkspaceMapperTest {
    private val state = AppState(
        bridgeHome = "/Users/j",
        agents = listOf(
            AgentInfo("agy", "Antigravity", "ready", home = "/Users/j"),
            AgentInfo("claude", "Claude Code", "ready", home = "/config"),
            AgentInfo("codex", "Codex", "ready", home = "/Users/j"),
        ),
        sessions = listOf(
            SessionSummary("1", "claude", "/config/workspace/Leash", "a", 0L, false, 0),
            SessionSummary("2", "agy", "/Users/j/workspace/Leash", "b", 0L, false, 0),
            SessionSummary("3", "codex", "/Users/j/notes", "c", 0L, false, 0),
            SessionSummary("4", "agy", "/Users/j", "d", 0L, false, 0),
        ),
    )
    private val m = WorkspaceMapper(state)

    @Test fun canonicalizeMergesContainerHostAndTildePaths() {
        assertEquals(CanonicalWorkspace("~/workspace/Leash", "Leash", false), m.canonicalize("/config/workspace/Leash/"))
        assertEquals("~/workspace/Leash", m.canonicalize("/Users/j/workspace/Leash", "agy").canonicalPath)
        assertEquals(WorkspaceMapper.GENERAL, m.canonicalize("/Users/j"))
        assertEquals(WorkspaceMapper.GENERAL, m.canonicalize(" ~ "))
        assertEquals(CanonicalWorkspace("/opt/x", "x", false), m.canonicalize("/opt/x"))
    }

    @Test fun resolveMapsClaudeIntoItsContainerAndFlagsUnmountedFolders() {
        assertEquals(WorkspaceResolution.Mapped("/config/workspace/Leash", "/config/workspace/Leash"), m.resolve("~/workspace/Leash", "claude"))
        assertEquals(WorkspaceResolution.Mapped("/config", "/config"), m.resolve("~", "claude"))
        assertEquals(WorkspaceResolution.UnmountedInCC("~/notes"), m.resolve("~/notes", "claude"))
        assertEquals(WorkspaceResolution.Mapped("/Users/j/workspace/Leash", null), m.resolve("~/workspace/Leash", "agy"))
        assertEquals(WorkspaceResolution.Mapped("/Users/j", null), m.resolve("~", "codex"))
        assertTrue(m.isContainerizedCC("claude"))
        assertFalse(m.isContainerizedCC("agy"))
    }

    @Test fun aWindowsHostKeepsItsBackslashes() {
        val win = WorkspaceMapper(AppState(agents = listOf(AgentInfo("agy", "Antigravity", "ready", home = "C:\\Users\\j"))))
        assertEquals("~/src/app", win.canonicalize("C:\\Users\\j\\src\\app", "agy").canonicalPath)
        assertEquals(WorkspaceResolution.Mapped("C:\\Users\\j\\src\\app", null), win.resolve("~/src/app", "agy"))
    }

    @Test fun recentWorkspacesAreMergedAcrossAgents() {
        assertEquals(listOf("~/workspace/Leash", "~/notes", "~"), m.recentWorkspaces().map { it.canonicalPath })
        assertEquals(listOf("~/notes"), m.pickerWorkspaces("NOT").map { it.canonicalPath })
        val noHome = WorkspaceMapper(state.copy(sessions = state.sessions.take(1)))
        assertEquals(listOf("~/workspace/Leash", "~"), noHome.pickerWorkspaces("").map { it.canonicalPath })
    }

    @Test fun recentWorkspacesExcludeTaskWorktrees() {
        val withWorktrees = state.copy(
            sessions = listOf(
                SessionSummary("wt1", "agy", "/Users/j/.leash/worktrees/0c5c68b6/f7a947", "w1", 0L, false, 0),
                SessionSummary("wt2", "claude", "/config/.leash/worktrees/0c5c68b6/2e04e2", "w2", 0L, false, 0),
            ) + state.sessions,
        )
        assertEquals(listOf("~/workspace/Leash", "~/notes", "~"), WorkspaceMapper(withWorktrees).recentWorkspaces().map { it.canonicalPath })
    }
}
