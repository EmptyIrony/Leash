package dev.leash.personal.core

import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.PromptBasis
import dev.leash.personal.core.protocol.PromptState
import dev.leash.personal.core.protocol.PromptStatus
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement

/**
 * One message (or "!" command) from the moment the user sends it until the bridge has it for good. It carries its own id to
 * the bridge (`PromptParams.id`), which runs an id once, so sending it again after a lost connection is safe.
 */
@Serializable
data class OutboxItem(
    val id: String,
    val sessionId: String,
    val agent: String,
    val kind: Kind = Kind.Message,
    val text: String,
    /** The pictures (JPEG), by blob name. */
    val images: List<String> = emptyList(),
    val files: List<File> = emptyList(),
    val steer: Boolean = false,
    val writtenAt: Long,
    /** The conversation as the user saw it when writing; null when it was never loaded. */
    val after: PromptBasis? = null,
    /** It may have reached the bridge. */
    val attempted: Boolean = false,
    val state: State = State.Waiting,
) {
    enum class Kind { Message, Shell }

    enum class State {
        /** Goes out by itself as soon as it can (a shell command never does). */
        Waiting,
        /** In the bridge's queue: the queue tray shows it. Kept until it ran, since a bridge that restarts loses its queue. */
        HandedOver,
        /** Not sent, and not by itself any more: it waited too long, someone wrote in the conversation meanwhile, the bridge refused it. */
        Late, MovedOn, Failed,
        /** The bridge stopped while it was on its way to the agent, and cannot say whether it got there. */
        Unsure,
        /** Thrown away by the user after it had left once; the bridge still has to hear of it. */
        Discarding,
        ;

        val isNotSent: Boolean get() = this == Late || this == MovedOn || this == Failed || this == Unsure
    }

    /** An attached file: its bytes are kept in [blob] until it was uploaded, [link] (a resource_link block) is where it lies on the agent's host. */
    @Serializable
    data class File(val name: String, val size: Long? = null, val blob: String? = null, val link: JsonElement? = null)

    val blobs: List<String> get() = images + files.mapNotNull { it.blob }
}

/** Where the outbox survives a restart: an index, and one blob per picture or file. Calls come one at a time. */
interface OutboxStore {
    suspend fun load(): List<OutboxItem>
    /**
     * [adding] first, then the index in one step, then [removing]: a kill at any moment leaves a readable outbox. False when it
     * could not be written: the outbox goes on from memory.
     */
    suspend fun save(items: List<OutboxItem>, adding: Map<String, ByteArray>, removing: List<String>): Boolean
    suspend fun blob(name: String): ByteArray?
}

/** The demo bridge's outbox, and the tests'. */
class InMemoryOutboxStore(var items: List<OutboxItem> = emptyList()) : OutboxStore {
    val blobs = mutableMapOf<String, ByteArray>()
    override suspend fun load() = items
    override suspend fun save(items: List<OutboxItem>, adding: Map<String, ByteArray>, removing: List<String>): Boolean {
        blobs += adding
        this.items = items
        blobs -= removing.toSet()
        return true
    }
    override suspend fun blob(name: String) = blobs[name]
}

/**
 * What the user sent and the bridge has not confirmed, of every conversation, in the order it was written. It holds the rules
 * and the storage; AppModelOutbox does the sending. [scope] runs on one thread, as the model's.
 */
class Outbox(private val scope: CoroutineScope, private val store: OutboxStore = InMemoryOutboxStore()) {
    var items: List<OutboxItem> = emptyList()
        private set

    private class Run(val id: String, val number: Int)
    /** The message under way per conversation: one at a time, so they arrive in order. */
    private val underWay = mutableMapOf<String, Run>()
    private val shellsUnderWay = mutableSetOf<String>()
    private var runs = 0
    /** Sent by the user on a working link. Without it a message goes out only if the conversation did not move on. */
    private val byUser = mutableSetOf<String>()
    /** Written while a turn ran, on a working link: the queue tray is about to show it, so it draws no bubble. */
    private val quiet = mutableSetOf<String>()
    /** Sent again once already because the conversation had to be loaded first. */
    private val reloaded = mutableSetOf<String>()
    /** Bytes that are not in the [store] yet. */
    private val held = mutableMapOf<String, ByteArray>()
    private val lock = Mutex()

    suspend fun load() {
        val oldest = Clock.now() - KEEP_MS
        val saved = store.load().filter { s -> s.writtenAt >= oldest && items.none { it.id == s.id } }
        items = saved + items
    }

    // MARK: reading

    fun item(id: String): OutboxItem? = items.firstOrNull { it.id == id }
    fun inSession(sessionId: String): List<OutboxItem> = items.filter { it.sessionId == sessionId }
    fun isUnderWay(id: String): Boolean = id in shellsUnderWay || underWay.values.any { it.id == id }
    fun isCurrent(id: String, run: Int): Boolean = underWay.values.any { it.id == id && it.number == run }
    fun isByUser(id: String): Boolean = id in byUser
    /** The bytes when they are at hand (just written). */
    fun held(name: String): ByteArray? = held[name]
    suspend fun blob(name: String): ByteArray? = held[name] ?: lock.withLock { store.blob(name) }

    /** Ids to ask the bridge about on attach: whatever may have reached it and is not being answered right now. */
    fun toAskAbout(sessionId: String): List<String> = inSession(sessionId).filter { it.attempted && !isUnderWay(it.id) }.map { it.id }

    /** Conversations that need the link though nobody looks at them, with their agent. */
    fun sessionsNeedingLink(): Map<String, String> = items.filter { !it.state.isNotSent }.associate { it.sessionId to it.agent }

    /** Something of this conversation is still on its way to the bridge (what is in its queue is its own business). */
    fun isBusy(sessionId: String): Boolean =
        inSession(sessionId).any { it.state == OutboxItem.State.Waiting || it.state == OutboxItem.State.Discarding }

    /** Drawn after the transcript, in order: messages that wait, and whatever was not sent. A command shows only then. */
    fun bubbles(sessionId: String): List<OutboxItem> = inSession(sessionId).filter {
        it.state.isNotSent || (it.state == OutboxItem.State.Waiting && it.kind == OutboxItem.Kind.Message && it.id !in quiet)
    }

    /** When the next waiting message will have waited too long. */
    val nextDeadline: Long? get() = items.filter(::ages).minOfOrNull { it.writtenAt + AUTO_SEND_LIMIT_MS }

    /** One that may have arrived is not called unsent before the bridge was asked. */
    private fun ages(i: OutboxItem) = i.kind == OutboxItem.Kind.Message && i.state == OutboxItem.State.Waiting && !i.attempted &&
        i.id !in byUser && !isUnderWay(i.id)

    // MARK: writing

    /** [sendingNow]: the user sees a working link and the conversation as it is; [quiet]: and a turn runs in it. */
    fun write(
        sessionId: String, agent: String, text: String, images: List<ByteArray> = emptyList(), files: List<PendingFile> = emptyList(),
        links: List<JsonElement> = emptyList(), steer: Boolean = false, kind: OutboxItem.Kind = OutboxItem.Kind.Message,
        after: PromptBasis? = null, sendingNow: Boolean = false, quiet: Boolean = false,
    ): OutboxItem {
        val added = LinkedHashMap<String, ByteArray>()
        fun hold(data: ByteArray) = randomUuid().toString().also { added[it] = data }
        val item = OutboxItem(
            id = randomUuid().toString(), sessionId = sessionId, agent = agent, kind = kind, text = text,
            images = images.map(::hold),
            files = files.map { OutboxItem.File(it.name, it.size.toLong(), blob = hold(it.data)) } +
                links.map { OutboxItem.File(it["name"].string.orEmpty(), it["size"].long, link = it) },
            steer = steer, writtenAt = Clock.now(), after = after,
        )
        if (sendingNow) byUser += item.id
        if (quiet) this.quiet += item.id
        items = items + item
        save(adding = added)
        return item
    }

    /** The next message to go out in a conversation; null while one is under way or none waits. */
    fun next(sessionId: String): OutboxItem? {
        if (sessionId in underWay) return null
        expire()
        return inSession(sessionId).firstOrNull { it.kind == OutboxItem.Kind.Message && it.state == OutboxItem.State.Waiting }
    }

    /** Messages that waited too long stop going out by themselves; the conversations they are in. */
    fun expire(): Set<String> {
        val now = Clock.now()
        val late = items.filter { ages(it) && now - it.writtenAt >= AUTO_SEND_LIMIT_MS }
        if (late.isEmpty()) return emptySet()
        val ids = late.mapTo(HashSet()) { it.id }
        items = items.map { if (it.id in ids) it.copy(state = OutboxItem.State.Late) else it }
        save()
        return late.mapTo(HashSet()) { it.sessionId }
    }

    // MARK: on its way

    /** It goes out now; the number tells this attempt from a later one ([isCurrent]). */
    fun begin(id: String): Int {
        val item = item(id) ?: return 0
        runs++
        if (item.kind == OutboxItem.Kind.Shell) shellsUnderWay += id else underWay[item.sessionId] = Run(id, runs)
        return runs
    }

    /** A frame with it is about to leave. */
    fun attempt(id: String) = change(id) { it.copy(attempted = true) }

    fun uploaded(id: String, file: Int, link: JsonElement) =
        change(id) { it.copy(files = it.files.mapIndexed { i, f -> if (i == file) f.copy(link = link) else f }) }

    /** Not under way any more, and still to be sent. */
    fun release(id: String) {
        shellsUnderWay -= id
        underWay.entries.removeAll { it.value.id == id }
    }

    /** True once per message: load the conversation and send it again. */
    fun reloadOnce(id: String): Boolean = reloaded.add(id)

    /** It waits from here on as one the user no longer watches being sent. */
    fun leaveWaiting(id: String) {
        release(id)
        byUser -= id
        quiet -= id
    }

    /** The connection went: nothing is under way any more, and what waits goes out by itself later (or not). */
    fun linkDown() {
        underWay.clear()
        shellsUnderWay.clear()
        byUser.clear()
        quiet.clear()
        reloaded.clear()
    }

    /** The bridge has it in its queue. */
    fun handOver(id: String) {
        release(id)
        if (item(id)?.state != OutboxItem.State.Discarding) change(id) { it.copy(attempted = true, state = OutboxItem.State.HandedOver) }
    }

    fun setNotSent(id: String, why: OutboxItem.State) {
        release(id)
        if (item(id)?.state == OutboxItem.State.Discarding) remove(id) else change(id) { it.copy(state = why) }
    }

    /** Done with: the bridge has it for good, or the user has it back. */
    fun remove(id: String) {
        release(id)
        byUser -= id
        quiet -= id
        reloaded -= id
        val gone = item(id) ?: return
        items = items.filter { it.id != id }
        gone.blobs.forEach(held::remove)
        save(removing = gone.blobs)
    }

    /** What the bridge says became of an item it was asked about. A discarded one stays until the bridge was told. */
    fun apply(status: PromptStatus) {
        val item = item(status.id) ?: return
        if (isUnderWay(item.id)) return
        val discarding = item.state == OutboxItem.State.Discarding
        when (status.state) {
            // it never got there, or it waited in the queue of a bridge that restarted
            PromptState.Unknown -> if (!discarding) change(item.id) {
                it.copy(
                    attempted = false,
                    state = when {
                        it.state.isNotSent -> it.state
                        it.kind == OutboxItem.Kind.Shell -> OutboxItem.State.Late
                        else -> OutboxItem.State.Waiting
                    },
                )
            }
            PromptState.Accepted -> when {
                discarding -> {}
                item.kind == OutboxItem.Kind.Shell -> remove(item.id)
                else -> change(item.id) { it.copy(state = OutboxItem.State.Waiting) }
            }
            PromptState.Queued -> handOver(item.id)
            PromptState.Running, PromptState.Done, PromptState.Dropped -> remove(item.id)
            PromptState.Unsure -> setNotSent(item.id, OutboxItem.State.Unsure)
        }
    }

    // MARK: the user's choice

    /**
     * Send on one that was not sent. It goes to the end, as if written now. One nobody can account for gets a new id: the user
     * decided that it runs again. The item as it waits now.
     */
    fun sendAgain(id: String, after: PromptBasis?, sendingNow: Boolean): OutboxItem? {
        val old = item(id)?.takeIf { it.state.isNotSent } ?: return null
        val unsure = old.state == OutboxItem.State.Unsure
        val item = old.copy(
            id = if (unsure) randomUuid().toString() else old.id, attempted = old.attempted && !unsure,
            state = OutboxItem.State.Waiting, writtenAt = Clock.now(), after = after,
        )
        reloaded -= id
        if (sendingNow) byUser += item.id
        items = items.filter { it.id != id } + item
        save()
        return item
    }

    fun discard(id: String) {
        val item = item(id) ?: return
        if (item.attempted) change(id) { it.copy(state = OutboxItem.State.Discarding) } else remove(id)
    }

    // MARK: storage

    private inline fun change(id: String, body: (OutboxItem) -> OutboxItem) {
        val before = item(id) ?: return
        val after = body(before)
        if (after == before) return
        items = items.map { if (it.id == id) after else it }
        save()
    }

    private fun save(adding: Map<String, ByteArray> = emptyMap(), removing: List<String> = emptyList()) {
        held += adding
        val now = items
        scope.launch {
            // the lock is fair: saves land in the order they were made
            if (lock.withLock { store.save(now, adding, removing) }) held -= adding.keys
        }
    }

    companion object {
        /** A message that waited longer than this is not sent by itself any more. */
        const val AUTO_SEND_LIMIT_MS = 5 * 60_000L
        /** What nobody sent or discarded in this time is dropped at the next start. */
        private const val KEEP_MS = 30L * 24 * 3600_000
    }
}
