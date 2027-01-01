package dev.leash.personal.desktop.projects

import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectEntryKind
import dev.leash.personal.core.protocol.ProjectTaskDetail
import dev.leash.personal.desktop.screens.ProjectScreens
import org.junit.Assert.assertEquals
import org.junit.Test

class ProjectDraftsTest {
    @Test fun onlyTheTasksLookedAtLastKeepTheirRecord() {
        val detail = ProjectTaskDetail(ProjectScreens.sampleProject().tasks.first(), emptyList())
        val drafts = ProjectDrafts()
        repeat(KEPT_DETAILS) { drafts.keepDetail("t$it", detail) }
        drafts.keepDetail("t0", detail)   // loaded again: the latest now
        drafts.keepDetail("new", detail)
        assertEquals((listOf("t0", "new") + (2..<KEPT_DETAILS).map { "t$it" }).toSet(), drafts.details.keys.toSet())
    }

    @Test fun asManySentRepliesLeaveAsTheRecordHasNewOnes() {
        val at = 1_000_000_000L
        fun you(id: String, at: Long) = ProjectEntry(id, at, ProjectEntryKind.You, text = id)
        fun sent(id: String, text: String = id) = SentProjectReply(id, text, at, attachments = if (text.isEmpty()) 1 else 0)
        val drafts = ProjectDrafts()
        fun left() = drafts.sentReplies["t"].orEmpty().map { it.id }
        for (s in listOf(sent("files", text = ""), sent("a"), sent("b"))) drafts.take("t", s, ReplyAttachments.None)

        drafts.settle("t", listOf(you("old", at - 200_000)))   // from before them
        assertEquals(listOf("files", "a", "b"), left())
        drafts.settle("t", listOf(you("old", at - 200_000), you("e1", at - 1_000)))   // the bridge's clock is a little behind
        assertEquals(listOf("files", "b"), left())
        drafts.settle("t", listOf(you("old", at - 200_000), you("e1", at - 1_000)))   // nothing new
        assertEquals(listOf("files", "b"), left())
        drafts.settle("t", listOf(you("e2", at + 1_000), ProjectEntry("x", at + 2_000, ProjectEntryKind.Agent, agent = "claude", text = "Done")))
        assertEquals(emptyList<String>(), left())
    }

    @Test fun whatIsGivenBackStandsBeforeWhatCameMeanwhile() {
        val drafts = ProjectDrafts()
        val (first, second) = List(2) { ReplyAttachments(pictures = listOf(ReplyPicture(byteArrayOf(1)))) }
        val sent = SentProjectReply("s", "first", 1, attachments = 1)
        drafts.replies["t"] = " first "
        drafts.attach("t", first)
        drafts.take("t", sent, first)
        assertEquals(null to ReplyAttachments.None, drafts.replies["t"] to drafts.attachments("t"))
        drafts.replies["t"] = "second"
        drafts.attach("t", second)
        drafts.giveBack("t", sent, first)
        assertEquals("first\nsecond" to first + second, drafts.replies["t"] to drafts.attachments("t"))
        assertEquals(null, drafts.sentReplies["t"])
    }
}
