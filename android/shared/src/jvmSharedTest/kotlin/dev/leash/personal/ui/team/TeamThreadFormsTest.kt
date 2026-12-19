package dev.leash.personal.ui.team

import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamHandoff
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamSchedule
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.ui.list.RelativeAhead
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TeamThreadFormsTest {
    private val members = listOf(TeamMember("claude", "Claude Code", home = "/home/me"), TeamMember("agy", "Antigravity", home = "/Users/me"))
    private val board = TeamBoard(members = members)
    private val thread = TeamThread(id = "t", title = "T", holder = "claude", usual = "claude", heldSinceMs = 0)

    private fun session(id: String, agent: String, cwd: String = "", thread: String? = null, locked: String? = null, title: String? = null) =
        SessionSummary(id = id, agent = agent, cwd = cwd, title = title, updatedAtMs = null, running = false, pendingCount = 0, lockedBy = locked, thread = thread)

    @Test fun theComposerSendsToTheTargetElseTheHolder() {
        assertEquals("agy", teamComposerTarget(thread, board, "agy"))
        assertEquals("claude", teamComposerTarget(thread, board, null))
        assertEquals("agy", teamComposerTarget(thread.copy(holder = null, usual = "agy"), board, null))
        assertEquals("claude", teamComposerTarget(thread.copy(holder = null, usual = null), board, null))
        assertEquals("", teamComposerTarget(thread.copy(holder = null, usual = null), TeamBoard(), null))
        assertFalse(teamComposerHandsOver(thread, "claude", handOverMode = false))
        assertTrue(teamComposerHandsOver(thread, "agy", handOverMode = false))
        assertTrue(teamComposerHandsOver(thread, "claude", handOverMode = true))
    }

    @Test fun theComposerSubmitsOnlyWithSomethingToSend() {
        fun can(draft: String = "", mode: Boolean = false, busy: Boolean = false, folderMissing: Boolean = false, files: Boolean = false, t: TeamThread = thread, target: String = "claude") =
            teamComposerCanSubmit(t, target, mode, busy, folderMissing, draft, files)
        assertFalse(can())
        assertFalse(can("   "))
        assertTrue(can("hi"))
        assertTrue(can(files = true))
        assertTrue(can(mode = true))
        assertFalse(can(mode = true, folderMissing = true))
        assertFalse(can("hi", busy = true))
        assertFalse(can("hi", target = ""))
        assertFalse(can("hi", t = thread.copy(handoff = TeamHandoff.Writing("agy", ""))))
        assertTrue(teamComposerEnabled(thread))
        assertFalse(teamComposerEnabled(thread.copy(merged = true)))
        assertFalse(teamComposerEnabled(null))
    }

    @Test fun picturesBecomeNumberedPngFiles() {
        val png = { d: ByteArray -> if (d.isEmpty()) null else d + byteArrayOf(0) }
        assertEquals(listOf("image.png"), teamImagesAsFiles(listOf(byteArrayOf(1)), png).map { it.name })
        assertEquals(listOf("image-1.png", "image-3.png"), teamImagesAsFiles(listOf(byteArrayOf(1), byteArrayOf(), byteArrayOf(3)), png).map { it.name })
        assertEquals(2, teamImagesAsFiles(listOf(byteArrayOf(1)), png).single().size)
    }

    @Test fun theLiveButtonPrefersWhatYouWatchThenTheHolder() {
        val t = thread.copy(participants = listOf("agy", "claude"), sessions = mapOf("agy" to "s-agy"))
        assertEquals("codex", teamLiveAgent(t, "codex"))
        assertEquals("agy", teamLiveAgent(t, null))
        assertEquals("claude", teamLiveAgent(t.copy(sessions = mapOf("claude" to "s", "agy" to "a")), null))
        assertNull(teamLiveAgent(thread, null))
        assertTrue(teamIsWriting(t.copy(handoff = TeamHandoff.Writing("agy", "")), "agy"))
        assertFalse(teamIsWriting(t, "agy"))
    }

    @Test fun theThreadSubtitleSaysWhoHoldsIt() {
        assertEquals(TeamThreadStatus.Done, teamThreadStatus(thread.copy(merged = true)))
        assertEquals(TeamThreadStatus.Unassigned, teamThreadStatus(thread.copy(holder = null)))
        assertEquals(TeamThreadStatus.Holds("claude", borrowed = false), teamThreadStatus(thread))
        assertEquals(TeamThreadStatus.Holds("claude", borrowed = true), teamThreadStatus(thread.copy(borrowedFrom = "agy")))
    }

    @Test fun firstLinesNameUntitledThings() {
        assertEquals("Audit commits", teamFirstLine("\nAudit commits\nthen report"))
        assertEquals("a".repeat(60), teamFirstLine("a".repeat(80)))
        assertEquals("", teamFirstLine(""))
        val made = TeamSchedule(id = "s", agent = "codex", title = "Audit", text = "Audit\nmore", folder = "", hour = 8, minute = 30)
        assertEquals("", teamScheduleEditableTitle(made))
        assertEquals("Daily", teamScheduleEditableTitle(made.copy(title = "Daily")))
    }

    @Test fun theDefaultFolderIsTheNewestWithOneElseHome() {
        val sessions = listOf(session("1", "agy"), session("2", "agy", cwd = "/p/game"), session("3", "agy", cwd = "/p/old"))
        assertEquals("/p/game", teamDefaultFolder(sessions, members, "agy"))
        assertEquals("/home/me", teamDefaultFolder(sessions, members, "claude"))
        assertEquals("", teamDefaultFolder(sessions, members, "codex"))
    }

    @Test fun standingSavesOnlyWhatChanged() {
        val standing = mapOf("claude" to "merge PRs", "agy" to "")
        assertEquals(emptyMap<String, String>(), teamStandingChanges(members, mapOf("claude" to " merge PRs \n"), standing))
        assertEquals(mapOf("claude" to "", "agy" to "be brief"), teamStandingChanges(members, mapOf("agy" to " be brief"), standing))
        assertFalse(teamStandingTooLong("x".repeat(TEAM_STANDING_LIMIT) + "  "))
        assertTrue(teamStandingTooLong("x".repeat(TEAM_STANDING_LIMIT + 1)))
        assertFalse(teamStandingTooLong(null))
    }

    @Test fun existingConversationsAreTheAgentsStandaloneOnes() {
        val sessions = listOf(
            session("a", "agy", locked = "cli"), session("b", "agy", title = "Fix menu"), session("c", "agy", thread = "#4"),
            session("d", "claude"), session("e", "agy"),
        )
        val list = teamStandaloneConversations(sessions, "agy")
        assertEquals(listOf("a", "b", "e"), list.map { it.id })
        assertEquals(1, teamStandaloneConversations(sessions, "agy", limit = 1).size)
        assertEquals("b", teamFirstPickable(list))
        assertNull(teamPickedConversation(list, "a"))
        assertEquals("b", teamPickedConversation(list, "b")?.id)
        assertNull(teamPickedConversation(list, "d"))
    }

    @Test fun newThreadReadinessAndTitleHint() {
        val picked = session("b", "agy", title = "Fix menu")
        assertTrue(teamNewThreadReady("agy", false, false, TeamNewThreadSource.New, "go", null))
        assertFalse(teamNewThreadReady("agy", false, false, TeamNewThreadSource.New, "  ", null))
        assertFalse(teamNewThreadReady("agy", false, true, TeamNewThreadSource.New, "go", null))
        assertFalse(teamNewThreadReady("", false, false, TeamNewThreadSource.New, "go", null))
        assertFalse(teamNewThreadReady("agy", true, false, TeamNewThreadSource.New, "go", null))
        assertTrue(teamNewThreadReady("agy", false, false, TeamNewThreadSource.Existing, "", picked))
        assertFalse(teamNewThreadReady("agy", false, false, TeamNewThreadSource.Existing, "go", null))
        assertEquals("Ship it", teamNewThreadTitleHint(TeamNewThreadSource.New, "  Ship it\nnow", null))
        assertNull(teamNewThreadTitleHint(TeamNewThreadSource.New, " ", picked))
        assertEquals("Fix menu", teamNewThreadTitleHint(TeamNewThreadSource.Existing, "x", picked))
    }

    @Test fun relativeAheadNamesTheNextRun() {
        val min = 60_000L
        assertEquals(RelativeAhead.Now, RelativeAhead.of(0, 30_000))
        assertEquals(RelativeAhead.Now, RelativeAhead.of(30_000, 0))
        assertEquals(RelativeAhead.Minutes(5), RelativeAhead.of(5 * min, 0))
        assertEquals(RelativeAhead.Hours(2), RelativeAhead.of(150 * min, 0))
        assertEquals(RelativeAhead.Tomorrow, RelativeAhead.of(30 * 60 * min, 0))
        assertEquals(RelativeAhead.Days(3), RelativeAhead.of(3 * 24 * 60 * min, 0))
        assertEquals(RelativeAhead.Weeks(2), RelativeAhead.of(15 * 24 * 60 * min, 0))
    }
}
