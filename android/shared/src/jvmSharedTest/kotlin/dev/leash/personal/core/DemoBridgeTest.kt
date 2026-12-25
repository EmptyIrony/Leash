package dev.leash.personal.core

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonElement
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The demo bridge driven through the real AppModel: the scripted frames must be ones the reducers understand. */
@OptIn(ExperimentalCoroutinesApi::class)
class DemoBridgeTest {
    private class UnusedRealLink : BridgeLink {
        override var state: LinkState = LinkState.Idle
        override var onMessage: ((JsonElement) -> Unit)? = null
        override var onState: ((LinkState) -> Unit)? = null
        override var visible: Boolean = false
        override fun configure(host: String, port: Int, token: String) {}
        override fun connect() = error("realLink must not connect in demo mode")
        override fun ensureConnected() = error("realLink must not connect in demo mode")
        override fun check() = error("realLink must not connect in demo mode")
        override fun networkChanged() = error("realLink must not connect in demo mode")
        override fun disconnect() { state = LinkState.Idle }
        override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement =
            error("realLink.call($method) must not be called in demo mode")
        override suspend fun replyConfirmed(key: String, result: JsonElement, timeoutMs: Long): JsonElement =
            error("realLink.replyConfirmed($key) must not be called in demo mode")
        override fun reply(key: String, result: JsonElement) = error("realLink.reply($key) must not be called in demo mode")
    }

    private fun TestScope.model(): AppModel {
        val m = AppModel(backgroundScope, InMemorySettingsStore(Settings(useDemo = true)), UnusedRealLink(), { DemoBridge(backgroundScope) })
        m.start()
        advanceTimeBy(1_000); runCurrent()
        return m
    }

    @Test fun connectsListsSessionsAndSurfacesPendingRequests() = runTest {
        val m = model()
        val s = m.state.value
        assertTrue(s.useDemo && s.isConnected && s.agentReady)
        assertEquals(15, s.sessions.size)
        assertEquals(setOf("demo-permission", "demo-queue", "demo-subagent-live"), s.running)
        assertEquals(3, s.pending.size)
        assertEquals(2, s.sessions.first { it.id == "demo-permission" }.pendingCount)
        assertEquals("demo-subagent", s.sessions.first { it.id == "demo-subagent" }.id)
        assertEquals("cli", s.sessions.first { it.id == "demo-locked" }.lockedBy)
        assertTrue(s.pending.values.any { it.isPermission } && s.pending.values.any { !it.isPermission })
        assertNotNull(s.quotas["agy"])
    }

    @Test fun theRefactorConversationHasThinkingToolDiffMarkdownAndStats() = runTest {
        val m = model()
        val st = m.store("demo-refactor")
        m.attach(st)
        val items = st.displayItems()
        assertEquals(listOf("User", "Activity", "Answer", "Changes", "Stats"), items.map { it::class.simpleName })
        val g = (items.first { it is DisplayItem.Activity } as DisplayItem.Activity).group
        assertTrue(g.steps.any { it is ChatEntry.Message && it.item.role == MessageItem.Role.Thought })
        assertEquals(
            ActivitySummary(listOf(SummaryClause(SummaryKind.Explored, 2), SummaryClause(SummaryKind.Ran, 1), SummaryClause(SummaryKind.Edited, 1))),
            g.summary,
        )
        val answer = (items.first { it is DisplayItem.Answer } as DisplayItem.Answer).item.text
        assertTrue(answer.contains("kotlin\nfun parse") && answer.contains("![parser flow](/Users/demo"))
        assertEquals(1, (items.first { it is DisplayItem.Changes } as DisplayItem.Changes).changes.files.size)
        assertEquals(2, st.commands.size)
        assertEquals("Sonnet 5.5", st.modelOption!!.currentName)
    }

    @Test fun thePermissionConversationShowsItsRequestsAndAnsweringResolvesThem() = runTest {
        val m = model()
        val st = m.store("demo-permission")
        m.attach(st)
        assertTrue(st.running)
        assertEquals(2, m.state.value.pendingFor("demo-permission").size)
        val p = m.state.value.pendingFor("demo-permission").first { it.isPermission }
        m.answerPermission(p, "allow", "allow_once"); runCurrent()
        assertEquals(1, m.state.value.pendingFor("demo-permission").size)
        val q = m.state.value.pendingFor("demo-permission").single()
        m.answerElicitation(q, "accept", mapOf("question_0" to j("postgres"))); runCurrent()
        // what is left is the request of a subagent in another conversation
        assertEquals(listOf("demo-subagent-live"), m.state.value.pending.values.map { it.sessionId })
    }

    @Test fun theQueueConversationHasQueuedMessagesAndUndoWorks() = runTest {
        val m = model()
        val st = m.store("demo-queue")
        m.attach(st)
        assertEquals(listOf("agy:q1", "agy:q2"), st.queued.map { it.id })
        assertEquals(1, st.queued[1].imageCount)
        m.removeQueued(st, st.queued[0]); advanceTimeBy(200); runCurrent()
        assertEquals(listOf("agy:q2"), st.queued.map { it.id })
        m.undoRemoveQueued(st); advanceTimeBy(200); runCurrent()
        assertEquals(listOf("agy:q1", "agy:q2"), st.queued.map { it.id })
    }

    @Test fun theSubagentConversationHasAFinishedSubagentWithItsOwnTranscript() = runTest {
        val m = model()
        val st = m.store("demo-subagent")
        m.attach(st)
        val sub = st.subagent("demo-child")!!
        assertFalse(sub.isRunning)
        assertEquals("Explore", sub.agentType)
        assertEquals(1, sub.stepCount)
        assertEquals("List the Gradle files", (sub.entries.first() as ChatEntry.Message).item.text)
    }

    @Test fun aLockedConversationIsRefusedWithTheHolder() = runTest {
        val m = model()
        val st = m.store("demo-locked")
        m.attach(st)
        assertEquals("cli", st.lockedBy)
        assertFalse(st.attached)
    }

    @Test fun promptingStreamsATurnAndEndsIdle() = runTest {
        val m = model()
        val st = m.store("demo-empty")
        m.attach(st)
        m.send(st, "Please fix the parser")
        assertEquals(1, st.outgoing.size)
        advanceTimeBy(1_000); runCurrent()
        assertTrue(st.outgoing.isEmpty())   // the echo adopted the bubble
        assertTrue(st.running)
        advanceTimeBy(10_000); runCurrent()
        assertFalse(st.running)
        assertEquals("end_turn", st.lastStopReason)
        val items = st.displayItems()
        assertEquals("Please fix the parser", (items.first() as DisplayItem.User).item.text)
        assertTrue(items.any { it is DisplayItem.Answer } && items.any { it is DisplayItem.Stats })
        assertFalse("demo-empty" in m.state.value.running)
    }

    @Test fun aMidTurnMessageIsQueuedForAgyAndSteeredForClaude() = runTest {
        val m = model()
        val agy = m.store("demo-empty")
        m.attach(agy)
        m.send(agy, "first")
        advanceTimeBy(500); runCurrent()
        m.send(agy, "second")
        advanceTimeBy(100); runCurrent()
        assertEquals(1, agy.queued.size)
        assertEquals("second", agy.queued[0].text)
        advanceTimeBy(10_000); runCurrent()   // the queue goes out as the next turn
        assertTrue(agy.queued.isEmpty())
        assertFalse(agy.running)
        assertEquals(listOf("first", "second"), agy.entries.mapNotNull { (it as? ChatEntry.Message)?.item?.takeIf { x -> x.role == MessageItem.Role.User }?.text })

        val claude = m.store("demo-refactor")
        m.attach(claude)
        m.send(claude, "go")
        advanceTimeBy(500); runCurrent()
        m.send(claude, "queued next")
        advanceTimeBy(100); runCurrent()
        assertEquals(1, claude.queued.size)
        assertEquals("queued next", claude.queued[0].text)
        advanceTimeBy(10_000); runCurrent()   // plain mid-turn send drains as the next turn
        assertTrue(claude.queued.isEmpty())
        assertFalse(claude.running)
        assertTrue(claude.entries.any { it is ChatEntry.Message && it.item.text == "queued next" })

        m.send(claude, "go again")
        advanceTimeBy(500); runCurrent()
        m.send(claude, "also this", steer = true)
        advanceTimeBy(100); runCurrent()
        assertTrue(claude.queued.isEmpty())
        assertTrue(claude.entries.any { it is ChatEntry.Message && it.item.text == "also this" })
        advanceTimeBy(10_000); runCurrent()
    }

    @Test fun aMessageWrittenOfflineWaitsAndGoesOutOnceWhenTheLinkIsBack() = runTest {
        val m = model()
        val st = m.store("demo-empty")
        m.watch(st)
        m.attach(st)
        m.link.disconnect(); runCurrent()
        m.send(st, "written on the train")
        advanceTimeBy(1_000); runCurrent()
        assertEquals(listOf(OutboxItem.State.Waiting), st.outgoing.map { it.state })
        m.link.connect()
        advanceTimeBy(12_000); runCurrent()
        assertTrue(st.outgoing.isEmpty() && m.outbox.items.isEmpty())
        assertEquals(listOf("written on the train"), st.entries.mapNotNull { (it as? ChatEntry.Message)?.item?.takeIf { x -> x.role == MessageItem.Role.User }?.text })
    }

    @Test fun theDemoShowsAMessageThatWasNotSentAndOneNobodyCanAccountFor() = runTest {
        val m = model()
        val st = m.store("demo-empty")
        m.attach(st)
        m.send(st, "the chat moved on")
        advanceTimeBy(500); runCurrent()
        m.send(st, "not sure this arrived")
        advanceTimeBy(500); runCurrent()
        // what the user sends goes before what was not sent
        assertEquals(listOf(OutboxItem.State.Unsure, OutboxItem.State.MovedOn), st.outgoing.map { it.state })
        assertFalse(st.running)
        for (o in st.outgoing) m.discard(st, o.id)
        advanceTimeBy(500); runCurrent()
        assertTrue(st.outgoing.isEmpty() && m.outbox.items.isEmpty())
    }

    @Test fun cancelStopsTheTurn() = runTest {
        val m = model()
        val st = m.store("demo-empty")
        m.attach(st)
        m.send(st, "long task")
        advanceTimeBy(600); runCurrent()
        assertTrue(st.running)
        m.cancel(st)
        advanceTimeBy(200); runCurrent()
        assertFalse(st.running)
        assertEquals("cancelled", st.lastStopReason)
    }

    @Test fun aPermissionPromptDuringATurnWaitsForTheAnswer() = runTest {
        val m = model()
        val st = m.store("demo-empty")
        m.attach(st)
        m.send(st, "needs permission to edit")
        advanceTimeBy(1_500); runCurrent()
        val p = m.state.value.pendingFor("demo-empty").single()
        assertTrue(st.running)
        m.answerPermission(p, "allow", "allow_once")
        advanceTimeBy(10_000); runCurrent()
        assertFalse(st.running)
        assertTrue(m.state.value.pendingFor("demo-empty").isEmpty())
        assertTrue(st.displayItems().any { it is DisplayItem.Changes })
    }

    @Test fun newSessionRegistersAndReachesTheList() = runTest {
        val m = model()
        val id = m.newSession("/Users/demo/workspace/leash", "claude")
        advanceTimeBy(500); runCurrent()
        assertTrue(m.state.value.sessions.any { it.id == id })
        assertTrue(m.existingStore(id)!!.attached)
    }

    @Test fun filesAreReadByPathAndModeAndUploadsComeBack() = runTest {
        val m = model()
        val png = m.fetchFile("docs/flow.png", "claude", "demo-refactor")
        assertEquals(0x89, png.data[0].toInt() and 0xFF)
        assertEquals("image/png", png.mimeType)
        assertTrue(m.fetchFile("docs/spec.pdf", "claude", null).data.decodeToString(0, 5) == "%PDF-")
        assertTrue(m.readTextPreview(DemoFiles.WIDGET, "agy", null).text!!.contains("<body>"))
        val long = m.readTextPreview("src/Parser.kt", "claude", "demo-refactor")
        assertTrue(long.text!!.lines().size > 40)
        try { m.fetchFile("logs/huge.log", "claude", null); org.junit.Assert.fail() } catch (e: BridgeError) { assertEquals(FileLimits.FILE_TOO_LARGE, e.code) }
        assertTrue(m.readTextPreview("logs/huge.log", "claude", null).truncated)
        try { m.fetchFile("nope.pdf", "claude", null); org.junit.Assert.fail() } catch (e: BridgeError) { assertEquals(-32006, e.code) }
        val st = m.store("demo-empty")
        val link = m.upload(PendingFile("my notes.txt", "hello".toByteArray()), st)
        val back = m.fetchFile(FileRef.fromBlock(link)!!.path, "agy", "demo-empty")
        assertEquals("hello", back.data.decodeToString())
    }

    @Test fun aPromptWithAnAttachmentEchoesItAsAFileChip() = runTest {
        val m = model()
        val st = m.store("demo-empty")
        m.attach(st)
        val link = m.upload(PendingFile("spec.pdf", DemoFiles.pdf("x")), st)
        m.send(st, "look at this", attachments = listOf(link))
        advanceTimeBy(1_000); runCurrent()
        val user = (st.displayItems().first() as DisplayItem.User).item
        assertEquals("look at this", user.text)
        assertEquals(listOf("spec.pdf"), user.files.map { it.name })
        advanceTimeBy(10_000); runCurrent()
    }

    @Test fun aShellRunLandsInTheTranscriptAsInputAndOutput() = runTest {
        val m = model()
        val st = m.store("demo-empty")
        m.attach(st)
        m.runShell(st, "pwd")
        advanceTimeBy(100); runCurrent()
        assertTrue(st.shellRunning)
        advanceTimeBy(1_000); runCurrent()
        assertFalse(st.shellRunning)
        val users = st.entries.mapNotNull { (it as? ChatEntry.Message)?.item?.text }
        assertEquals("<bash-input>pwd</bash-input>", users[0])
        assertTrue(users[1].startsWith("<bash-stdout>" + DemoScript.PROJECT))
    }

    @Test fun aSideQuestionIsAnsweredWithoutTouchingTheConversation() = runTest {
        val m = model()
        val st = m.store("demo-refactor")
        m.attach(st)
        val before = st.entries.size
        m.askSideQuestion(st, "what is long about this?")
        assertEquals(1, st.sideQuestions.size)
        advanceTimeBy(2_000); runCurrent()
        assertTrue(st.sideQuestions.single().answer!!.length > 400)
        assertEquals(before, st.entries.size)
    }

    @Test fun theNewConversationsShowChangesEmbedsAndFiles() = runTest {
        val m = model()
        val changes = m.store("demo-changes").also { m.attach(it) }
        val c = (changes.displayItems().first { it is DisplayItem.Changes } as DisplayItem.Changes).changes
        assertEquals(3, c.files.size)
        assertTrue(c.files[1].created && c.files[2].deleted)
        assertTrue(c.canCommit)
        val embed = m.store("demo-embed").also { m.attach(it) }
        assertTrue((embed.displayItems().first { it is DisplayItem.Answer } as DisplayItem.Answer).item.text.contains("<agent-embed src="))
        val files = m.store("demo-files").also { m.attach(it) }
        val user = (files.displayItems().first() as DisplayItem.User).item
        assertEquals(1, user.images.size)
        // like the real bridge: the history refers to its images, and bridge/media hands them out in slices
        val photo = user.images.single() as ChatImage.Remote
        assertEquals(96 to 64, photo.width to photo.height)
        assertEquals(photo.size.toInt(), m.images.load(photo.ref, "demo-files", "claude").size)
        val shots = files.entries.filterIsInstance<ChatEntry.Tool>().flatMap { it.item.images }.map { it as ChatImage.Remote }
        assertEquals(listOf(480 to 280, 540 to 1200), shots.map { it.width to it.height })
        for (shot in shots) assertEquals(shot.size.toInt(), m.images.load(shot.ref, "demo-files", "claude").size)
        assertEquals(listOf("spec.pdf"), user.files.map { it.name })
        assertNotNull(m.state.value.quotas["claude"]!!.limiting("claude-sonnet", "claude"))
    }
}
