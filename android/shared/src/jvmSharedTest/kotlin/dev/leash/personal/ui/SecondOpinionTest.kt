package dev.leash.personal.ui

import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DemoScript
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

    @Test fun nothingToReviewWithoutAnAnswer() {
        assertNull(SecondOpinion.extractLatestExchange(ChatStore("empty")))
    }
}
