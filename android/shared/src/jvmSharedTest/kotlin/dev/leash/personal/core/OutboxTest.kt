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
        assertEquals("the one before it was not sent", OutboxItem.State.Held, o.state(tried))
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
        assertEquals(OutboxItem.State.Taken, after(PromptState.Running))
        for (s in listOf(PromptState.Done, PromptState.Dropped)) assertNull(after(s))
        assertNull("too late: it runs", after(PromptState.Running) { discard(it) })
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
        assertEquals("what the user sends follows in order", listOf(a.id, b.id, last), o.items.map { it.id })
        assertEquals("sending the first does not send the rest", OutboxItem.State.Held, o.state(last))
        assertNull("one that is on its way already", o.sendAgain(a.id, basis, sendingNow = true))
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

    // MARK: one that was not sent

    /** "Now push it" does not go out without the message before it. */
    @Test fun onceOneIsNotSentTheLaterOnesAreTheUsersToSendToo() = runTest {
        val o = outbox()
        val a = o.write("a")
        now += 240_000
        val b = o.write("b"); val other = o.write("other", "claude", "x").id
        now += 120_000
        assertEquals(setOf("s"), o.expire())
        assertEquals(listOf(OutboxItem.State.Late, OutboxItem.State.Held, OutboxItem.State.Waiting), listOf(a, b, other).map { o.state(it) })
        val c = o.write("c")
        assertEquals("the user saw them and wrote on, also without a link", c, o.next("s")!!.id)
        now += 1_000
        val e = o.write("e")
        now += Outbox.AUTO_SEND_LIMIT_MS - 1_000
        o.expire()
        assertEquals("it holds what waited behind it", listOf(OutboxItem.State.Late, OutboxItem.State.Held), listOf(c, e).map { o.state(it) })
        o.remove(e)

        // sent on a working link, with the unsent ones before the user's eyes: it goes
        val d = o.write("d", sendingNow = true)
        assertEquals(d, o.next("s")!!.id)
        o.remove(d)
        assertNull(o.next("s"))

        o.sendAgain(a, null, sendingNow = false)
        assertEquals("sending the first does not send the rest", OutboxItem.State.Held, o.state(b))
        o.sendAgain(b, null, sendingNow = false)
        assertEquals(listOf(a, b, c), o.inSession("s").map { it.id })
        assertEquals(listOf(OutboxItem.State.Waiting, OutboxItem.State.Waiting, OutboxItem.State.Late), o.inSession("s").map { it.state })

        val shell = outbox()
        val refused = shell.write("make", kind = OutboxItem.Kind.Shell); val behind = shell.write("b")
        shell.setNotSent(refused, OutboxItem.State.Failed)
        assertEquals("a command holds nothing", behind, shell.next("s")!!.id)

        for (why in listOf(OutboxItem.State.Failed, OutboxItem.State.MovedOn, OutboxItem.State.Unsure)) {
            val box = outbox()
            val first = box.write("a", sendingNow = true); val next = box.write("b", sendingNow = true)
            box.begin(first)
            box.setNotSent(first, why)
            assertEquals("$why", OutboxItem.State.Held, box.state(next))
            box.discard(first)
            assertNull("discarding the first does not send the rest", box.next("s"))
        }
    }

    /** Sent by the user on a working link, it is held to no rule; that ends as soon as it has to wait. */
    @Test fun aMessageThatHasToWaitIsUnderTheRulesAgain() = runTest {
        for (wait in listOf<(Outbox, String) -> Unit>({ o, id -> o.park(id) }, { o, _ -> o.conversationLeft("s") }, { o, _ -> o.linkDown() })) {
            val o = outbox()
            val id = o.write("a", sendingNow = true)
            o.begin(id)
            assertNull(o.nextDeadline)
            wait(o, id)
            o.release(id)
            assertFalse(o.isByUser(id))
            now += 5 * 3600_000L
            o.expire()
            assertEquals(OutboxItem.State.Late, o.state(id))
        }
    }

    // MARK: until the agent has it

    /** The echo comes before the agent has the message, so the copy here outlives it. */
    @Test fun aCopyIsKeptUntilTheTurnIsOver() = runTest {
        fun taken(o: Outbox) = o.write("a", sendingNow = true).also { o.begin(it); o.attempt(it); o.take(it) }
        val o = outbox()
        val id = taken(o)
        assertEquals(OutboxItem.State.Taken, o.state(id))
        assertTrue("out of sight", o.bubbles("s").isEmpty())
        val next = o.write("b")
        assertEquals("the next one does not wait for the turn", next, o.next("s")!!.id)
        o.remove(next)
        o.turnEnded("s")
        assertEquals("its own call says what became of it", OutboxItem.State.Taken, o.state(id))
        o.answered(id)
        o.turnEnded("other")
        assertEquals(OutboxItem.State.Taken, o.state(id))
        o.turnEnded("s")
        assertNull(o.state(id))

        for ((state, becomes) in listOf(PromptState.Running to OutboxItem.State.Taken, PromptState.Unsure to OutboxItem.State.Unsure,
            PromptState.Unknown to OutboxItem.State.Waiting, PromptState.Queued to OutboxItem.State.HandedOver, PromptState.Done to null, PromptState.Dropped to null)) {
            val box = outbox()
            val copy = taken(box)
            box.linkDown()
            assertEquals(mapOf("s" to "claude"), box.sessionsNeedingLink())
            assertEquals(listOf(copy), box.toAskAbout("s"))
            assertFalse("nothing is on its way", box.isBusy("s"))
            box.apply(PromptStatus(copy, state))
            assertEquals("$state", becomes, box.state(copy))
        }
    }

    /** The bridge forgets after seven days: then "unknown" does not say that a message never ran. */
    @Test fun anOldMessageTheBridgeDoesNotKnowMayHaveRun() = runTest {
        val o = outbox()
        val id = o.write("a")
        o.attempt(id)
        o.linkDown()
        now += 8L * 24 * 3600_000
        o.apply(PromptStatus(id, PromptState.Unknown))
        assertEquals(OutboxItem.State.Unsure, o.state(id))

        // one that the bridge had taken is no question any more
        for (state in listOf(PromptState.Unknown, PromptState.Unsure)) {
            val taken = o.write("b")
            o.take(taken)
            now += 8L * 24 * 3600_000
            o.apply(PromptStatus(taken, state))
            assertNull("$state", o.state(taken))
        }
    }

    /** Taken out of the bridge's queue to be edited, and the answer with its text got lost. */
    @Test fun aMessageTheUserWantsBackIsNotDropped() = runTest {
        for ((state, becomes) in listOf(PromptState.Dropped to OutboxItem.State.Failed, PromptState.Unknown to OutboxItem.State.Failed,
            PromptState.Queued to OutboxItem.State.HandedOver, PromptState.Done to null)) {
            val o = outbox()
            val id = o.write("a")
            o.attempt(id); o.handOver(id); o.wantBack(id); o.linkDown()
            o.apply(PromptStatus(id, state))
            assertEquals("$state", becomes, o.items.firstOrNull()?.state)
            if (state == PromptState.Dropped) assertNotEquals("the bridge does not take that id again", id, o.items.single().id)
        }
    }

    @Test fun uploadsAreRepeatedBeforeTheHostClearsThemAway() = runTest {
        val o = outbox()
        val id = o.write("s", "claude", "see", files = listOf(PendingFile("a.txt", byteArrayOf(1)))).id
        assertTrue(o.item(id)!!.files[0].needsUpload())
        o.uploaded(id, 0, jsonObj("type" to "resource_link", "uri" to "file:///tmp/a.txt"))
        now += 3600_000
        assertFalse(o.item(id)!!.files[0].needsUpload())
        now += 2L * 24 * 3600_000
        assertTrue(o.item(id)!!.files[0].needsUpload())
        assertFalse("one that was there from the start", OutboxItem.File("b", link = jsonObj("uri" to "file:///b")).needsUpload())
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
            assertEquals(emptyList<OutboxItem>(), store.load())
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
            assertEquals(emptyList<OutboxItem>(), FileOutboxStore(folder).load())
            assertEquals("kept as it was", "not json", File(folder, "outbox-damaged.json").readText())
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
        o.load()
        val i = o.write("s", "claude", "photo", images = listOf(byteArrayOf(7)))
        runCurrent()
        assertArrayEquals(byteArrayOf(7), o.blob(i.images.single()))
    }

    /** One that cannot be decoded does not take the others with it, nor their pictures. */
    @Test fun aDamagedEntryIsSetAside() = runTest {
        withFolder { folder ->
            val store = FileOutboxStore(folder)
            store.save(listOf(item("1", listOf("p1")), item("2", listOf("p2"))), mapOf("p1" to byteArrayOf(1), "p2" to byteArrayOf(2)), emptyList())
            val index = File(folder, "outbox.json")
            index.writeText(index.readText().replaceFirst("HandedOver", "Damaged"))
            assertEquals(listOf("2"), FileOutboxStore(folder).load()!!.map { it.id })
            assertTrue("\"1\"" in File(folder, "outbox-damaged.json").readText())
            assertArrayEquals(byteArrayOf(1), store.blob("p1"))
        }
    }

    /** What cannot be read now is not written over, and comes back. */
    @Test fun anIndexThatCannotBeReadNowIsNotLost() = runTest {
        withFolder { folder ->
            FileOutboxStore(folder).save(listOf(item("1", listOf("p1"))), mapOf("p1" to byteArrayOf(1)), emptyList())
            // a folder in its place stands for a file that cannot be opened
            val index = File(folder, "outbox.json"); val aside = File(folder, "aside.json")
            assertTrue(index.renameTo(aside) && index.mkdir())
            assertNull(FileOutboxStore(folder).load())
            assertTrue(index.delete() && aside.renameTo(index))
            assertEquals(listOf("1"), FileOutboxStore(folder).load()!!.map { it.id })
            assertArrayEquals(byteArrayOf(1), FileOutboxStore(folder).blob("p1"))
        }
        val store = object : OutboxStore {
            var readable = false
            val inner = InMemoryOutboxStore(listOf(item("old").copy(sessionId = "x", writtenAt = now)))
            override suspend fun load() = if (readable) inner.load() else null
            override suspend fun save(items: List<OutboxItem>, adding: Map<String, ByteArray>, removing: List<String>) = inner.save(items, adding, removing)
            override suspend fun blob(name: String) = inner.blob(name)
        }
        val o = outbox(store)
        assertFalse(o.load())
        val new = o.write("s", "claude", "new", images = listOf(byteArrayOf(7)))
        runCurrent()
        assertEquals(listOf("old"), store.inner.items.map { it.id })
        store.readable = true
        assertTrue(o.load())
        runCurrent()
        assertEquals(listOf("old", new.id), o.items.map { it.id })
        assertEquals(listOf("old", new.id), store.inner.items.map { it.id })
        assertArrayEquals(byteArrayOf(7), store.inner.blob(new.images.single()))
    }

    @Test fun loadingDropsWhatNobodyTouchedForAMonth() = runTest {
        now = 100L * 24 * 3600_000
        val store = InMemoryOutboxStore(listOf(item("old").copy(writtenAt = now - 31L * 24 * 3600_000), item("new").copy(writtenAt = now - 1_000)))
        val o = outbox(store)
        o.load()
        assertEquals(listOf("new"), o.items.map { it.id })
    }
}
