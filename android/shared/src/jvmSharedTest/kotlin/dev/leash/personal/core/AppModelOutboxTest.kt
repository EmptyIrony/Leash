package dev.leash.personal.core

import dev.leash.personal.core.protocol.PromptState
import dev.leash.personal.ui.chat.OutgoingNote
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Messages over a connection that goes at the worst moment: whatever happens, the agent gets each one once. */
@OptIn(ExperimentalCoroutinesApi::class)
class AppModelOutboxTest {
    private class Rig(private val scope: TestScope, val disk: OutboxStore = InMemoryOutboxStore()) {
        val link = FakeLink()
        val bridge = FakeBridge(link)
        val model = AppModel(scope.backgroundScope, InMemorySettingsStore(Settings(host = "bridge.ts.net", token = "tok")), link, null, outboxStore = disk)
        val st get() = model.store("a")
        val prompts get() = link.callsOf("session/prompt")
        val states get() = st.outgoing.map { it.state }

        fun start(): Rig { model.start(); settle(); return this }
        fun settle() = scope.runCurrent()
        fun up() { bridge.up(); settle() }
        fun down() { bridge.down(); settle() }
        fun send(text: String, files: List<PendingFile> = emptyList()) { model.send(st, text, files = files); settle() }
        fun texts() = st.entries.mapNotNull { (it as? ChatEntry.Message)?.item?.takeIf { m -> m.role == MessageItem.Role.User }?.text }

        /** A file is encoded on another thread, which the test's clock does not wait for. */
        fun awaitRan() { for (n in 1..500) { settle(); if (bridge.ran.isNotEmpty()) return; Thread.sleep(10) } }
        fun awaitUpload() { for (n in 1..500) { settle(); if (bridge.uploads.isNotEmpty()) return; Thread.sleep(10) } }

        /** The agent got exactly [texts], the transcript shows each once, and nothing is left over. */
        fun settled(vararg texts: String) {
            assertEquals(texts.toList(), bridge.ran)
            assertEquals(texts.toList(), texts())
            assertTrue("${model.outbox.items}", model.outbox.items.isEmpty() && st.outgoing.isEmpty())
        }
    }

    /** Connected, with the conversation on screen. */
    private fun TestScope.open(disk: OutboxStore = InMemoryOutboxStore()): Rig {
        Clock.now = { 1_000_000L + testScheduler.currentTime }
        val r = Rig(this, disk).start()
        r.up()
        r.st.agent = "claude"
        r.model.watch(r.st)
        backgroundScope.launch { r.model.attach(r.st) }
        runCurrent()
        assertTrue(r.st.attached)
        return r
    }

    @After fun unpinClock() { Clock.now = { System.currentTimeMillis() } }

    @Test fun aMessageOnAGoodLinkRunsOnce() = runTest {
        val r = open()
        r.model.send(r.st, "hello")
        assertTrue(r.st.running)
        assertTrue(r.st.outgoing.single().underWay)
        assertNull(OutgoingNote.of(r.st.outgoing.single(), online = true, slow = false))
        r.settle()
        r.settled("hello")
        assertNull(r.prompts.single()["after"])
        assertTrue(r.st.running)
        r.bridge.endTurn(); r.settle()
        assertFalse(r.st.running)
        r.settled("hello")
    }

    @Test fun theLinkGoesBeforeTheBridgeHasTheMessage() = runTest {
        val r = open()
        r.bridge.loseNextFrame = true
        r.send("one")
        assertEquals(listOf(OutboxItem.State.Waiting), r.states)
        assertEquals(OutgoingNote.Waiting, OutgoingNote.of(r.st.outgoing.single(), online = false, slow = false))
        assertFalse(r.st.running)
        assertTrue(r.bridge.ran.isEmpty())
        r.up()
        r.settled("one")
        // the second one goes by itself, so only if nobody wrote since
        assertEquals(2, r.prompts.size)
        assertEquals(r.prompts[0]["id"], r.prompts[1]["id"])
        assertEquals("e1", r.prompts[1]["after"]["epoch"].string)
        assertTrue(r.st.running)
    }

    @Test fun theLinkGoesAfterTheBridgeGotTheMessage() = runTest {
        val r = open()
        r.bridge.loseNextAnswer = true
        r.send("two")
        assertEquals(listOf("two"), r.bridge.ran)
        assertEquals(listOf(OutboxItem.State.Waiting), r.states)
        r.up()
        r.settled("two")
        assertEquals(1, r.prompts.size)
        assertTrue(r.st.running)
    }

    @Test fun messagesWrittenOfflineGoOutInOrder() = runTest {
        val r = open()
        r.down()
        r.send("first"); r.send("second"); r.send("third")
        assertEquals(List(3) { OutboxItem.State.Waiting }, r.states)
        assertTrue(r.prompts.isEmpty())
        r.up()
        // the bridge queues what comes while the first one's turn runs
        assertEquals(listOf("first"), r.bridge.ran)
        r.bridge.endTurn(); r.settle(); r.bridge.endTurn(); r.settle()
        r.settled("first", "second", "third")
    }

    @Test fun aMessageMidTurnIsTheQueuesFromTheStart() = runTest {
        val r = open()
        r.bridge.othersTurn(); r.settle()
        r.model.send(r.st, "later")
        assertTrue(r.st.outgoing.isEmpty())
        r.settle()
        assertEquals(listOf("later"), r.st.queued.map { it.text })
        assertEquals(OutboxItem.State.HandedOver, r.model.outbox.items.single().state)
        assertTrue(r.st.outgoing.isEmpty())
        r.bridge.endTurn(); r.settle()
        assertEquals(listOf("later"), r.bridge.ran)
        assertTrue(r.model.outbox.items.isEmpty())
    }

    @Test fun aQueuedMessageIsSentAgainOnlyOnceTheRestartedBridgeSaysItDoesNotKnowIt() = runTest {
        val r = open()
        r.send("go")
        r.send("later")
        assertEquals(1, r.st.queued.size)
        r.bridge.restart(); r.settle()
        // the row of the old queue is still on screen: it says nothing about the new bridge
        assertEquals(1, r.st.queued.size)
        assertEquals(1, r.model.outbox.items.size)
        assertEquals(2, r.prompts.size)
        // it may have run by now, so no wait makes it "not sent" before the bridge was asked
        advanceTimeBy(Outbox.AUTO_SEND_LIMIT_MS - 1_000); r.settle()
        assertEquals(OutboxItem.State.HandedOver, r.model.outbox.items.single().state)
        r.up()
        assertEquals(3, r.prompts.size)
        assertEquals(r.prompts[1]["id"], r.prompts[2]["id"])
        assertEquals(listOf("go", "later"), r.bridge.ran)
        assertTrue(r.model.outbox.items.isEmpty())
        assertTrue(r.st.queued.isEmpty())
    }

    @Test fun aQueuedMessageTheBridgeStillHasIsNotSentAgain() = runTest {
        val r = open()
        r.send("go")
        r.send("later")
        r.down()
        r.up()
        assertEquals(2, r.prompts.size)
        assertEquals(listOf("go"), r.bridge.ran)
        assertEquals(OutboxItem.State.HandedOver, r.model.outbox.items.single().state)
        r.bridge.endTurn(); r.settle()
        r.settled("go", "later")
    }

    @Test fun aMessageThatWaitedPastTheLimitForARestartedBridgeAsksTheUser() = runTest {
        val r = open()
        r.bridge.loseNextFrame = true
        r.send("old")
        advanceTimeBy(Outbox.AUTO_SEND_LIMIT_MS + 1_000); r.settle()
        assertEquals("it may have arrived", listOf(OutboxItem.State.Waiting), r.states)
        r.up()
        assertEquals(listOf(OutboxItem.State.Late), r.states)
        assertTrue(r.bridge.ran.isEmpty())
    }

    @Test fun theUserDecidesWhatTheBridgeCannotTell() = runTest {
        val r = open()
        r.bridge.loseNextAnswer = true
        r.send("risky")
        r.bridge.restart(); r.settle()
        r.bridge.ran.clear()
        // the echo was lost with the bridge
        val old = r.st.outgoing.single().id
        r.model.outbox.apply(dev.leash.personal.core.protocol.PromptStatus(old, PromptState.Unsure))
        r.model.outboxMoved(r.st)
        assertEquals(listOf(OutboxItem.State.Unsure), r.states)
        assertEquals(OutgoingNote.Unsure, OutgoingNote.of(r.st.outgoing.single(), online = false, slow = false))
        r.model.sendAgain(r.st, old)
        // the user decided that it runs again: a new id, the same bubble
        assertNotEquals(old, r.st.outgoing.single().id)
        assertEquals(listOf(OutboxItem.State.Waiting), r.states)
    }

    @Test fun anUnsureAnswerOnAttachAsksTheUser() = runTest {
        val r = open()
        r.down()
        r.send("risky")
        val id = r.st.outgoing.single().id
        r.model.outbox.attempt(id)
        r.bridge.sent[id] = PromptState.Unsure
        r.up()
        assertEquals(listOf(OutboxItem.State.Unsure), r.states)
        assertTrue(r.prompts.isEmpty())
        r.model.discard(r.st, id); r.settle()
        assertTrue(r.st.outgoing.isEmpty() && r.model.outbox.items.isEmpty())
        assertEquals(1, r.link.callsOf("bridge/unsend").size)
    }

    @Test fun aMessageThatWaitedTooLongIsNotSentByItself() = runTest {
        val r = open()
        r.down()
        r.send("old news")
        advanceTimeBy(Outbox.AUTO_SEND_LIMIT_MS - 1); r.settle()
        assertEquals(listOf(OutboxItem.State.Waiting), r.states)
        advanceTimeBy(1); r.settle()
        assertEquals("while the app runs, at its limit", listOf(OutboxItem.State.Late), r.states)
        r.up()
        assertTrue(r.prompts.isEmpty())
        val id = r.st.outgoing.single().id
        r.model.sendAgain(r.st, id); r.settle()
        r.settled("old news")
        assertEquals(id, r.prompts.single()["id"].string)
        assertNull(r.prompts.single()["after"])
    }

    @Test fun aMessageIsNotSentByItselfOnceSomeoneElseWrote() = runTest {
        val r = open()
        r.down()
        r.send("mine")
        r.bridge.othersWrote("someone else")
        r.up()
        assertEquals(listOf(OutboxItem.State.MovedOn), r.states)
        assertTrue(r.bridge.ran.isEmpty())
        assertFalse(r.st.running)
        r.model.sendAgain(r.st, r.st.outgoing.single().id); r.settle()
        assertEquals(listOf("mine"), r.bridge.ran)
        assertEquals(listOf("someone else", "mine"), r.texts())
        assertTrue(r.model.outbox.items.isEmpty())
    }

    @Test fun oneThatWasNotSentDoesNotHoldUpTheNext() = runTest {
        val r = open()
        r.down()
        r.send("mine")
        r.bridge.othersWrote("someone else")
        r.up()
        r.send("another")
        assertEquals(listOf("another"), r.bridge.ran)
        assertEquals(listOf(OutboxItem.State.MovedOn), r.states)
    }

    @Test fun discardWhileWaitingOfflineIsJustGone() = runTest {
        val r = open()
        r.down()
        r.send("never mind")
        r.model.discard(r.st, r.st.outgoing.single().id)
        assertTrue(r.model.outbox.items.isEmpty() && r.st.outgoing.isEmpty())
        r.up()
        assertTrue(r.prompts.isEmpty() && r.link.callsOf("bridge/unsend").isEmpty())
    }

    @Test fun discardOfOneThatMayHaveArrivedIsToldToTheBridge() = runTest {
        val r = open()
        r.bridge.loseNextFrame = true
        r.send("never mind")
        val id = r.st.outgoing.single().id
        r.model.discard(r.st, id); r.settle()
        assertTrue(r.st.outgoing.isEmpty())
        assertEquals(OutboxItem.State.Discarding, r.model.outbox.items.single().state)
        r.up()
        assertEquals(id, r.link.callsOf("bridge/unsend").single()["id"].string)
        assertTrue(r.model.outbox.items.isEmpty() && r.bridge.ran.isEmpty())
        assertEquals("a late frame with it does not run", PromptState.Dropped, r.bridge.sent[id])
    }

    @Test fun itSurvivesTheAppBeingKilledAndGoesOutOffScreen() = runTest {
        val folder = Files.createTempDirectory("leash-outbox").toFile()
        try {
            // the disk works on its own thread here: the test's clock does not wait for it
            val disk = object : OutboxStore {
                val file = FileOutboxStore(File(folder, "outbox"))
                override suspend fun load() = kotlinx.coroutines.runBlocking { file.load() }
                override suspend fun save(items: List<OutboxItem>, adding: Map<String, ByteArray>, removing: List<String>) = kotlinx.coroutines.runBlocking { file.save(items, adding, removing) }
                override suspend fun blob(name: String) = kotlinx.coroutines.runBlocking { file.blob(name) }
            }
            val first = open(disk)
            first.down()
            first.send("before the kill", listOf(PendingFile("a.txt", "x".toByteArray())))
            val next = Rig(this, disk).start()
            assertNotNull(next.model.outbox.items.singleOrNull())
            next.up()
            next.awaitRan()
            assertEquals(listOf("before the kill"), next.bridge.ran)
            assertEquals(listOf("a.txt"), next.bridge.uploads)
            assertTrue(next.model.outbox.items.isEmpty())
            assertFalse("nobody looks at it: it is detached again", next.st.attached)
            assertEquals(1, next.link.callsOf("bridge/detach").size)
        } finally {
            folder.deleteRecursively()
        }
    }

    @Test fun aFileIsUploadedOnceThoughTheMessageGoesTwice() = runTest {
        val r = open()
        r.bridge.loseNextFrame = true
        r.send("see", listOf(PendingFile("a.txt", byteArrayOf(1))))
        r.awaitUpload()
        assertEquals(listOf("a.txt"), r.bridge.uploads)
        assertTrue(r.bridge.ran.isEmpty())
        r.up()
        assertEquals(listOf("see"), r.bridge.ran)
        assertEquals(listOf("a.txt"), r.bridge.uploads)
        assertEquals("file:///up/a.txt", r.prompts.last()["prompt"][1]["uri"].string)
    }

    @Test fun aShellCommandRunsOnceOrNotAtAll() = runTest {
        val r = open()
        r.bridge.loseNextAnswer = true
        r.model.runShell(r.st, "make"); r.settle()
        assertFalse(r.st.shellRunning)
        r.up()
        assertTrue(r.model.outbox.items.isEmpty() && r.st.outgoing.isEmpty())
        assertEquals(listOf("make"), r.bridge.shells)

        r.bridge.loseNextFrame = true
        r.model.runShell(r.st, "deploy"); r.settle()
        r.up()
        advanceTimeBy(60_000); r.settle()
        assertEquals("it never runs by itself", listOf("make"), r.bridge.shells)
        assertEquals(listOf(OutboxItem.State.Late), r.states)
        assertEquals("! deploy", r.st.outgoing.single().item.text)
        r.model.sendAgain(r.st, r.st.outgoing.single().id); r.settle()
        assertEquals(listOf("make", "deploy"), r.bridge.shells)
        assertTrue(r.model.outbox.items.isEmpty() && r.st.outgoing.isEmpty())
    }

    @Test fun aShellCommandNeedsAConnection() = runTest {
        val r = open()
        r.down()
        r.model.runShell(r.st, "ls"); r.settle()
        assertTrue(r.model.outbox.items.isEmpty())
        assertEquals(Issue.NotConnected, r.st.composerError!!.issue)
    }

    @Test fun aStopNamesItsTurnAndIsRepeatedOnlyForThatTurn() = runTest {
        val r = open()
        r.send("long")
        val turn = Clock.now()
        r.model.cancel(r.st); r.settle()
        assertEquals(listOf<Long?>(turn), r.bridge.stops)
        r.bridge.loseNextFrame = true
        r.model.cancel(r.st); r.settle()
        r.up()
        assertEquals("the same turn still runs", listOf<Long?>(turn, turn), r.bridge.stops)

        r.bridge.loseNextFrame = true
        r.model.cancel(r.st); r.settle()
        r.bridge.endTurn()
        advanceTimeBy(1_000)
        r.bridge.othersTurn()
        r.up()
        assertEquals("another turn is not stopped", 2, r.bridge.stops.size)
    }

    @Test fun leavingAConversationKeepsItAttachedUntilItsMessageIsOut() = runTest {
        val r = open()
        r.down()
        r.send("on my way out")
        r.model.unwatch(r.st)
        advanceTimeBy(700); r.settle()
        r.up()
        assertEquals(listOf("on my way out"), r.bridge.ran)
        assertFalse(r.st.attached)
    }
}
