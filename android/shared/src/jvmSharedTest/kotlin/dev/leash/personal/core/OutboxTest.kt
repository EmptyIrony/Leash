package dev.leash.personal.core

import dev.leash.personal.core.protocol.PromptBasis
import dev.leash.personal.core.protocol.PromptState
import dev.leash.personal.core.protocol.PromptStatus
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class OutboxTest {
    private var now = 1_000_000L
    @Before fun pinClock() { Clock.now = { now } }
    @After fun unpinClock() { Clock.now = { System.currentTimeMillis() } }

    private fun TestScope.outbox(store: OutboxStore = InMemoryOutboxStore()) = Outbox(backgroundScope, store)
    private fun Outbox.write(text: String, sendingNow: Boolean = false, kind: OutboxItem.Kind = OutboxItem.Kind.Message) =
        write("s", "claude", text, kind = kind, sendingNow = sendingNow).id
    private fun Outbox.state(id: String) = item(id)?.state

    @Test fun messagesGoOutOneByOneInOrder() = runTest {
        val o = outbox()
        val a = o.write("a"); val b = o.write("b")
        assertEquals(a, o.next("s")!!.id)
        val run = o.begin(a)
        assertNull(o.next("s"))
        assertTrue(o.isCurrent(a, run))
        o.remove(a)
        assertFalse(o.isCurrent(a, run))
        assertEquals(b, o.next("s")!!.id)
        assertNull(o.next("another"))
    }

    @Test fun oneThatMayHaveArrivedIsNotCalledUnsentBeforeTheBridgeWasAsked() = runTest {
        val o = outbox()
        val fresh = o.write("never left"); val tried = o.write("may have arrived")
        o.attempt(tried)
        assertEquals(now + Outbox.AUTO_SEND_LIMIT_MS, o.nextDeadline)
        now += Outbox.AUTO_SEND_LIMIT_MS
        assertEquals(setOf("s"), o.expire())
        assertEquals(OutboxItem.State.Late, o.state(fresh))
        assertEquals(OutboxItem.State.Waiting, o.state(tried))
        o.apply(PromptStatus(tried, PromptState.Unknown))
        o.expire()
        assertEquals(OutboxItem.State.Late, o.state(tried))
        assertNull(o.nextDeadline)
    }

    @Test fun whatTheBridgeSaysBecameOfIt() = runTest {
        fun after(s: PromptState, prepare: Outbox.(String) -> Unit = {}): OutboxItem.State? {
            val o = outbox()
            val id = o.write("x")
            o.attempt(id)
            o.prepare(id)
            o.apply(PromptStatus(id, s))
            return o.state(id)
        }
        assertEquals(OutboxItem.State.Waiting, after(PromptState.Unknown))
        assertEquals(OutboxItem.State.Waiting, after(PromptState.Unknown) { handOver(it) })
        assertEquals(OutboxItem.State.Late, after(PromptState.Unknown) { setNotSent(it, OutboxItem.State.Late) })
        assertEquals(OutboxItem.State.Waiting, after(PromptState.Accepted))
        assertEquals(OutboxItem.State.HandedOver, after(PromptState.Queued))
        assertEquals(OutboxItem.State.Unsure, after(PromptState.Unsure))
        for (s in listOf(PromptState.Running, PromptState.Done, PromptState.Dropped)) assertNull(after(s))
        // what the user threw away stays until the bridge was told, unless the agent has it anyway
        assertEquals(OutboxItem.State.Discarding, after(PromptState.Unknown) { discard(it) })
        assertEquals(OutboxItem.State.Discarding, after(PromptState.Queued) { discard(it) })
        assertNull(after(PromptState.Done) { discard(it) })
    }

    @Test fun onlyWhatMayHaveReachedTheBridgeIsAskedAbout() = runTest {
        val o = outbox()
        o.write("never left")
        val tried = o.write("tried"); val underWay = o.write("under way")
        o.attempt(tried); o.attempt(underWay); o.begin(underWay)
        assertEquals(listOf(tried), o.toAskAbout("s"))
        o.linkDown()
        assertEquals(listOf(tried, underWay), o.toAskAbout("s"))
    }

    @Test fun sendingAgainKeepsTheIdUnlessNobodyCanAccountForIt() = runTest {
        val o = outbox()
        val late = o.write("late"); val unsure = o.write("unsure"); val last = o.write("last")
        o.setNotSent(late, OutboxItem.State.Late); o.setNotSent(unsure, OutboxItem.State.Unsure)
        val basis = PromptBasis("e2", 9)
        now += 1_000
        val a = o.sendAgain(late, basis, sendingNow = true)!!
        assertEquals(late, a.id)
        assertEquals(now, a.writtenAt)
        assertEquals(basis, a.after)
        assertTrue(o.isByUser(a.id))
        val b = o.sendAgain(unsure, basis, sendingNow = false)!!
        assertNotEquals(unsure, b.id)
        assertFalse(b.attempted || o.isByUser(b.id))
        assertEquals(listOf(last, a.id, b.id), o.items.map { it.id })
        assertNull("one that is on its way already", o.sendAgain(last, basis, sendingNow = true))
    }

    @Test fun aShellCommandIsNeverNextAndShowsOnlyWhenItWasNotSent() = runTest {
        val o = outbox()
        val id = o.write("ls", kind = OutboxItem.Kind.Shell)
        o.attempt(id)
        assertNull(o.next("s"))
        assertTrue(o.bubbles("s").isEmpty())
        o.apply(PromptStatus(id, PromptState.Unknown))
        assertEquals(OutboxItem.State.Late, o.state(id))
        assertEquals(listOf(id), o.bubbles("s").map { it.id })
        assertNull(o.next("s"))
    }

    @Test fun aLostLinkMakesEverythingWaitForTheNextOne() = runTest {
        val o = outbox()
        val id = o.write("x", sendingNow = true)
        val run = o.begin(id)
        o.linkDown()
        assertFalse(o.isUnderWay(id) || o.isCurrent(id, run) || o.isByUser(id))
        assertEquals(id, o.next("s")!!.id)
    }

    // MARK: on disk

    private suspend fun withFolder(body: suspend (File) -> Unit) {
        val folder = Files.createTempDirectory("leash-outbox").toFile()
        try { body(File(folder, "outbox")) } finally { folder.deleteRecursively() }
    }

    private fun item(id: String, images: List<String> = emptyList()) = OutboxItem(
        id, "s", "claude", text = "héllo 你好", images = images, files = listOf(OutboxItem.File("a.txt", 3, link = jsonObj("type" to "resource_link", "uri" to "file:///x"))),
        steer = true, writtenAt = 5, after = PromptBasis("e", 7), attempted = true, state = OutboxItem.State.HandedOver,
    )

    @Test fun theFilesHoldTheOutboxAndNothingElse() = runTest {
        withFolder { folder ->
            val store = FileOutboxStore(folder)
            assertTrue(store.load().isEmpty())
            assertTrue(store.save(listOf(item("1", listOf("p1"))), mapOf("p1" to byteArrayOf(1, 2)), emptyList()))
            assertEquals(listOf(item("1", listOf("p1"))), FileOutboxStore(folder).load())
            assertArrayEquals(byteArrayOf(1, 2), store.blob("p1"))
            assertNull(store.blob("other"))
            // killed between a blob and the index, or in the middle of a write
            File(folder, "p2").writeBytes(byteArrayOf(3)); File(folder, "outbox.json.tmp").writeText("[{")
            FileOutboxStore(folder).load()
            assertEquals(setOf("outbox.json", "p1"), folder.list()!!.toSet())
            store.save(emptyList(), emptyMap(), listOf("p1"))
            assertEquals(setOf("outbox.json"), folder.list()!!.toSet())
        }
    }

    @Test fun anUnreadableIndexIsAnEmptyOutboxAndAFullDiskIsNoCrash() = runTest {
        withFolder { folder ->
            folder.mkdirs()
            File(folder, "outbox.json").writeText("not json")
            assertTrue(FileOutboxStore(folder).load().isEmpty())
            // a folder that cannot be made: a file is in its place
            val blocked = File(folder, "blocked").apply { writeText("x") }
            assertFalse(FileOutboxStore(blocked).save(listOf(item("1")), emptyMap(), emptyList()))
        }
    }

    @Test fun whatCouldNotBeStoredStaysAtHand() = runTest {
        val full = object : OutboxStore {
            override suspend fun load() = emptyList<OutboxItem>()
            override suspend fun save(items: List<OutboxItem>, adding: Map<String, ByteArray>, removing: List<String>) = false
            override suspend fun blob(name: String): ByteArray? = null
        }
        val o = outbox(full)
        val i = o.write("s", "claude", "photo", images = listOf(byteArrayOf(7)))
        runCurrent()
        assertArrayEquals(byteArrayOf(7), o.blob(i.images.single()))
    }

    @Test fun loadingDropsWhatNobodyTouchedForAMonth() = runTest {
        now = 100L * 24 * 3600_000
        val store = InMemoryOutboxStore(listOf(item("old").copy(writtenAt = now - 31L * 24 * 3600_000), item("new").copy(writtenAt = now - 1_000)))
        val o = outbox(store)
        o.load()
        assertEquals(listOf("new"), o.items.map { it.id })
    }
}
