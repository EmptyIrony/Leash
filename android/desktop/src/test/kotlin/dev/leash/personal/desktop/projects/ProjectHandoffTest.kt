package dev.leash.personal.desktop.projects

import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectEntryKind
import dev.leash.personal.core.protocol.ProjectHandoff
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTaskWait
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.desktop.projects.ProjectTaskBridge.Companion.AT
import dev.leash.personal.desktop.projects.ProjectTaskBridge.Companion.refused
import dev.leash.personal.desktop.projects.ProjectTaskBridge.Companion.task
import kotlinx.coroutines.CompletableDeferred
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Giving a task to another agent, in the drawn window over a scripted bridge. */
class ProjectHandoffTest {
    private val HAND = "Hand to Another Agent…"
    private fun waits(id: String, reason: ProjectWaitReason) =
        task(id, status = ProjectTaskStatus.WaitingOnYou).copy(wait = ProjectTaskWait(reason, AT, "it says why"))

    private fun ProjectWindow.label(agent: String) = model.state.value.agentLabel(agent)
    private fun ProjectWindow.others() = model.state.value.agents.filter { it.isReady && it.id != "claude" }.map { it.id }

    private suspend fun ProjectWindow.openSheet(taskId: String = "t1") {
        drafts.openTask(taskId)
        frames(20)
        click(checkNotNull(icon("More")))
        until("the menu") { shows(HAND) }
        frames(20)
        click(middle(HAND))
        until("the sheet") { shows("What should it do? (optional)") }
        frames(40)
    }

    @Test fun offeredForAnOpenTaskOnly() = projectWindow(
        task("open"), task("done", status = ProjectTaskStatus.Done), task("moving").copy(handoff = ProjectHandoff("codex", AT)),
    ) {
        fun commands(id: String, stale: Boolean = false) =
            bridge.board.projects.single().let { p -> DesktopProjectTaskCommands(shell, drafts, p, p.tasks.first { it.id == id }, stale) }
        assertTrue(commands("open").canHandOff)
        for (c in listOf(commands("open", stale = true), commands("done"), commands("moving"))) {
            assertFalse(c.canHandOff)
            c.handOff()
            assertNull(drafts.handoff)
        }

        // in the row's menu as well; a finished task's menu has no such line
        rightClick(middle("Task open"))
        assertTrue(shows(HAND))
        key(Key.Escape)
        drafts.openTask("done")
        frames(20)
        click(checkNotNull(icon("More")))
        until("the menu") { shows("Reopen") }
        assertFalse(shows(HAND))
    }

    @Test fun offeredBesideReplyWhenTheAgentFailedOrIsDown() = projectWindow(waits("failed", ProjectWaitReason.Failed), waits("down", ProjectWaitReason.AgentDown)) {
        for (id in listOf("failed", "down")) {
            drafts.openTask(id)
            until(id) { shows(HAND) }
            frames(30)
            clickOn(HAND)
            assertEquals(id, drafts.handoff?.taskId)
            drafts.handoff = null
            frames(30)
        }
        // and on its card in the list
        drafts.closeTask()
        frames(30)
        assertTrue(shows(HAND))
    }

    @Test fun theOthersThatAreReadyAreChosenFromAndTheTaskGoesThere() = projectWindow(task("t1")) {
        openSheet()
        assertTrue("needs two to choose from", others().size >= 2)
        assertEquals("the first is chosen", others().first(), drafts.handoff!!.target)
        for (id in others()) assertTrue(id, shows(label(id)))
        assertTrue(shows(label("claude") + " writes a handoff note first."))

        val to = others()[1]
        type("Finish the tests ")
        clickOn(label(to))
        assertEquals(to, drafts.handoff!!.target)
        bridge.answers["projects/taskHandoff"] = { call ->
            val agent = call.text("to")!!
            bridge.entries["t1"] = listOf(ProjectEntry("e1", AT, ProjectEntryKind.Handoff, agent = "claude", text = "Half the tests are there.", to = agent))
            bridge.change { all -> all.map { it.copy(agent = agent, updatedAt = AT + 1) } }
            JsonObject(emptyMap())
        }
        clickOn("Hand Over")
        assertNull("" + drafts.handoff?.error + drafts.handoff?.busy, drafts.handoff?.error)
        until("the sheet to close") { drafts.handoff == null }
        val asked = bridge.asked("projects/taskHandoff").single()
        assertEquals(listOf("p1", "t1", to, "Finish the tests", null), listOf("projectId", "taskId", "to", "question", "cwd").map(asked::text))

        until("the record") { shows(label("claude") + " → " + label(to)) }
        assertTrue(shows("Half the tests are there."))
        assertTrue("the page names the new agent", nodes().any { n -> n.config.getOrNull(SemanticsProperties.Text)?.any { it.text == label(to) } == true })
    }

    @Test fun whenTheFolderIsNeededItIsAskedForAndNothingWrittenIsLost() = projectWindow(task("t1")) {
        openSheet()
        type("Go on with the parser")
        bridge.answers["projects/taskHandoff"] = { call -> if (call.text("cwd") == null) throw refused(CallFailure.NeedsFolder) else JsonObject(emptyMap()) }
        val name = label(others().first())
        clickOn("Hand Over")
        until("the folder field") { shows("Folder on " + name + "’s computer") }
        val draft = drafts.handoff!!
        assertEquals("Go on with the parser", draft.question)
        assertNull("a question, not an error", draft.error)
        assertFalse("not without a folder", draft.canGo)
        frames(40)
        clickOn("Hand Over")
        assertEquals(1, bridge.asked("projects/taskHandoff").size)

        // another agent is asked afresh; the question stays
        draft.folder = "/srv/one"
        draft.choose(others()[1])
        assertEquals(listOf("", false, "Go on with the parser"), listOf(draft.folder, draft.needsFolder, draft.question))
        frames(30)
        clickOn("Hand Over")
        until("the folder field again") { draft.needsFolder }
        frames(40)
        draft.folder = " /srv/parser "
        frames(10)
        clickOn("Hand Over")
        until("the sheet to close") { drafts.handoff == null }
        assertEquals("/srv/parser", bridge.asked("projects/taskHandoff").last().text("cwd"))
        assertEquals("Go on with the parser", bridge.asked("projects/taskHandoff").last().text("question"))
    }

    @Test fun aRefusalIsShownInPlaceAndOneHandOverIsSentAtATime() = projectWindow(task("t1")) {
        openSheet()
        type("Please")
        val answer = CompletableDeferred<JsonObject>()
        bridge.answers["projects/taskHandoff"] = { answer.await() }
        val draft = drafts.handoff!!
        key(Key.Enter)
        key(Key.Enter)
        clickOn("Hand Over")
        draft.go(shell, drafts, "p1")
        key(Key.Escape)
        assertEquals(1, bridge.asked("projects/taskHandoff").size)
        assertTrue(draft.busy)
        assertEquals("on its way, it stays", draft, drafts.handoff)

        answer.completeExceptionally(BridgeError(-1, "The bridge said no"))
        until("the refusal") { shows("The bridge said no") }
        assertEquals(draft, drafts.handoff)
        assertEquals("Please", draft.question)
        assertTrue("it can be tried again", draft.canGo)
        frames(20)
        key(Key.Escape)
        assertNull(drafts.handoff)
        assertEquals("Esc is the sheet's, not the page's behind it", "t1", drafts.openTaskId)
    }

    @Test fun openedAgainWhileItFadesOutItChoosesAnew() = projectWindow(task("t1")) {
        openSheet()
        key(Key.Escape)
        drafts.handoff = ProjectHandoffDraft("t1")
        frames(4)
        assertEquals(others().first(), drafts.handoff!!.target)
    }

    @Test fun aTaskThatWentAwayMeanwhileIsSaidSo() = projectWindow(task("t1"), task("t2")) {
        openSheet()
        bridge.change { all -> all.filter { it.id != "t1" } }
        until("the words") { shows("This task no longer exists.") }
        assertNotNull(drafts.handoff)
        assertFalse(shows("Hand Over"))
    }
}
