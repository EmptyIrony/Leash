package dev.leash.personal.ui

import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DemoScript
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.ui.chat.ReviewFocus
import dev.leash.personal.ui.chat.SecondOpinion
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SecondOpinionTest {
    @Test fun theLatestExchangeCarriesThePromptReplyAndEditedFiles() {
        val st = ChatStore("s")
        DemoScript.refactorHistory().forEach { st.apply(it) }
        val ex = SecondOpinion.extractLatestExchange(st)!!
        assertTrue(ex.userPrompt.isNotEmpty())
        assertTrue(ex.assistantReply.isNotEmpty())
        assertTrue(ex.changedFiles.any { it.endsWith("Parser.kt") })
        val prompt = SecondOpinion.buildReviewPrompt("Claude", ex, ReviewFocus.BugsAndEdges, "  look at the parser  ")
        assertTrue(prompt.contains("Focus: Bugs & edge cases"))
        assertTrue(prompt.contains("Additional instructions: look at the parser\n"))
        assertTrue(prompt.contains("### Claude's Response"))
    }

    @Test fun aConversationInADesktopFolderIsReviewedOnThatDesktop() {
        val workspace = SessionWorkspaceRef(peerId = "win-1", peerName = "PC", root = "C:\\Work\\App", mcpServers = listOf("pg"))
        val state = AppState(
            bridgeHome = "/config",
            sessions = listOf(
                SessionSummary("local", "claude", workspace.root, null, 0L, false, 0, workspace = workspace),
                SessionSummary("cloud", "claude", "/config/workspace/leash", null, 0L, false, 0),
            ),
        )
        val local = ChatStore("local").apply { agent = "claude"; cwd = workspace.root }
        assertEquals(SecondOpinion.Place(workspace.root, workspace), SecondOpinion.placeFor(local, "codex", state))
        val cloud = ChatStore("cloud").apply { agent = "claude"; cwd = "/config/workspace/leash" }
        assertEquals(SecondOpinion.Place("/config/workspace/leash", null), SecondOpinion.placeFor(cloud, "codex", state))
    }

    @Test fun nothingToReviewWithoutAnAnswer() {
        assertNull(SecondOpinion.extractLatestExchange(ChatStore("empty")))
    }
}
