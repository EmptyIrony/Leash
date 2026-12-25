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
    /** The conversation as the user saw it when writing; an empty epoch when it was never loaded. */
    val after: PromptBasis? = null,
    /** It may have reached the bridge. */
    val attempted: Boolean = false,
    /** The user took it out of the bridge's queue to have it back, and the answer may have been lost. */
    val wantedBack: Boolean = false,
    /** What was not sent already when the user wrote this: they saw it and wrote on, so it does not hold this one. */
    val seen: List<String> = emptyList(),
    val state: State = State.Waiting,
) {
    enum class Kind { Message, Shell }

    enum class State {
        /** Goes out by itself as soon as it can (a shell command never does). */
        Waiting,
        /** In the bridge's queue: the queue tray shows it. Kept until it ran, since a bridge that restarts loses its queue. */
        HandedOver,
        /**
         * The transcript shows it, or is about to. Kept, out of sight, until the turn is over: a bridge that stops before the agent
         * has it can only say so to an app that still asks.
         */
        Taken,
        /** Not sent, and not by itself any more: it waited too long, someone wrote in the conversation meanwhile, the bridge refused it. */
        Late, MovedOn, Failed,
        /** A message before it in the conversation was not sent, so this one is the user's to send as well. */
        Held,
        /** The bridge stopped while it was on its way to the agent, and cannot say whether it got there. */
        Unsure,
        /** Thrown away by the user after it had left once; the bridge still has to hear of it. */
        Discarding,
        ;

        val isNotSent: Boolean get() = this == Late || this == MovedOn || this == Failed || this == Held || this == Unsure
    }

    /**
     * An attached file: its bytes are kept in [blob], [link] (a resource_link block) is where it lies on the agent's host. The host
     * clears uploads away after three days, so one uploaded long before that is uploaded again.
     */
    @Serializable
    data class File(val name: String, val size: Long? = null, val blob: String? = null, val link: JsonElement? = null, val uploadedAt: Long? = null) {
        fun needsUpload(now: Long = Clock.now()): Boolean = link == null || (blob != null && now - (uploadedAt ?: 0) > UPLOAD_AGAIN_MS)
    }

    val blobs: List<String> get() = images + files.mapNotNull { it.blob }
}

private const val UPLOAD_AGAIN_MS = 24L * 3600_000

/** Where the outbox survives a restart: an index, and one blob per picture or file. Calls come one at a time. */
interface OutboxStore {
    /** Null when there is something that cannot be read now: it must not be written over. */
    suspend fun load(): List<OutboxItem>?
    /**
     * [adding] first, then the index in one step, then [removing]: a kill at any moment leaves a readable outbox. False when it
     * could not be written: the outbox goes on from memory.
     */
    suspend fun save(items: List<OutboxItem>, adding: Map<String, ByteArray>, removing: List<String>): Boolean
    suspend fun blob(name: String): ByteArray?
}

/** An outbox that does not outlive the app (the tests'). */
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
 * and the storage; AppModelOutbox does the sending. [scope] runs on one thread, as the model's. Without a [store] (the demo
 * bridge's) it does not outlive the app.
 */
class Outbox(private val scope: CoroutineScope, private val store: OutboxStore? = null) {
    var items: List<OutboxItem> = emptyList()
        private set

    private class Run(val id: String, val number: Int)
    /** The message under way per conversation: one at a time, so they arrive in order. */
    private val underWay = mutableMapOf<String, Run>()
    private val shellsUnderWay = mutableSetOf<String>()
    private var runs = 0
    /** Given to the bridge on this connection, and not answered yet. */
    private val calls = mutableSetOf<String>()
    /**
     * Sent by the user on a working link, and on its way since. Without it a message goes out only in time, and only if the
     * conversation did not move on. It is lost for good as soon as the message has to wait for anything else ([park],
     * [conversationLeft], [linkDown]).
     */
    private val byUser = mutableSetOf<String>()
    /** Written while a turn ran, on a working link: the queue tray is about to show it, so it draws no bubble. */
    private val quiet = mutableSetOf<String>()
    /** Sent again once already because the conversation had to be loaded first. */
    private val reloaded = mutableSetOf<String>()
    /** Bytes that are not in the [store] (yet). */
    private val held = mutableMapOf<String, ByteArray>()
    private val lock = Mutex()
    /** What is in the [store] was not read yet, and is not written over before it was. */
    private var unread = store != null
    /** The last save failed: the next one writes the bytes again too. */
    private var unsaved = false

    /** Reads what is in the [store], if that was not done yet. True when there is something new. */
    suspend fun load(): Boolean {
        if (!unread) return false
        val saved = lock.withLock { store?.load() } ?: return false
        if (!unread) return false
        unread = false
        val oldest = Clock.now() - KEEP_MS
        items = saved.filter { s -> s.writtenAt >= oldest && items.none { it.id == s.id } } + items
        if (unsaved) save()
        return saved.isNotEmpty()
    }

    // MARK: reading

    fun item(id: String): OutboxItem? = items.firstOrNull { it.id == id }
    fun inSession(sessionId: String): List<OutboxItem> = items.filter { it.sessionId == sessionId }
    fun isUnderWay(id: String): Boolean = id in shellsUnderWay || underWay.values.any { it.id == id }
    fun isCurrent(id: String, run: Int): Boolean = underWay.values.any { it.id == id && it.number == run }
    fun isByUser(id: String): Boolean = id in byUser
    /** The bytes when they are at hand (just written). */
    fun held(name: String): ByteArray? = held[name]
    suspend fun blob(name: String): ByteArray? = held[name] ?: lock.withLock { store?.blob(name) }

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
            seen = inSession(sessionId).filter { it.state.isNotSent }.map { it.id },
        )
        if (quiet) this.quiet += item.id
        put(item, sendingNow, ahead = sendingNow)
        save(adding = added)
        return item(item.id) ?: item
    }

    /** [ahead]: before what was not sent, as the transcript is about to have it. */
    private fun put(item: OutboxItem, sendingNow: Boolean, ahead: Boolean) {
        if (sendingNow) byUser += item.id
        val at = if (ahead) items.indexOfFirst { it.sessionId == item.sessionId && it.state.isNotSent } else -1
        items = if (at < 0) items + item else items.take(at) + item + items.drop(at)
    }

    /** Something the user gets back without a composer to put it in: not sent, under an id of its own. */
    fun putBack(sessionId: String, agent: String, text: String, images: List<ByteArray>): String {
        val added = images.associateBy { randomUuid().toString() }
        val item = OutboxItem(randomUuid().toString(), sessionId, agent, text = text, images = added.keys.toList(), writtenAt = Clock.now(), state = OutboxItem.State.Failed)
        items = items + item
        save(adding = added)
        return item.id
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
        val changed = HashSet<String>()
        items = items.map {
            if (!ages(it) || now - it.writtenAt < AUTO_SEND_LIMIT_MS) it
            else { changed += it.sessionId; it.copy(state = OutboxItem.State.Late) }
        }
        changed += holdBack()
        if (changed.isNotEmpty()) save()
        return changed
    }

    /**
     * Once a message is not sent, those after it in the conversation do not go out by themselves either: "now push it" is not what
     * the user meant without the first half. One the bridge may have is not judged before it was asked. A command holds
     * nothing.
     */
    private fun holdBack(): Set<String> {
        val broken = HashMap<String, MutableSet<String>>()
        val changed = HashSet<String>()
        val next = items.map { i ->
            if (i.kind != OutboxItem.Kind.Message) return@map i
            if (i.state.isNotSent) broken.getOrPut(i.sessionId) { HashSet() } += i.id
            if (broken[i.sessionId].orEmpty().all { it in i.seen } || i.state != OutboxItem.State.Waiting || i.attempted || isUnderWay(i.id)) return@map i
            byUser -= i.id
            quiet -= i.id
            changed += i.sessionId
            i.copy(state = OutboxItem.State.Held)
        }
        if (changed.isNotEmpty()) items = next
        return changed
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
    fun attempt(id: String) {
        calls += id
        change(id) { it.copy(attempted = true) }
    }

    /** The bridge answered, or never will on this connection. */
    fun answered(id: String) { calls -= id }

    fun uploaded(id: String, file: Int, link: JsonElement) = change(id) {
        it.copy(files = it.files.mapIndexed { i, f -> if (i == file) f.copy(link = link, uploadedAt = Clock.now()) else f })
    }

    /** Its bubble shows after all: the queue tray took too long. */
    fun unquiet(id: String): Boolean = quiet.remove(id)

    /** Not under way any more, and still to be sent. */
    fun release(id: String) {
        shellsUnderWay -= id
        underWay.entries.removeAll { it.value.id == id }
    }

    /** True once per message: load the conversation and send it again. */
    fun reloadOnce(id: String): Boolean = reloaded.add(id)

    /** It could not go after all, and waits: from now on under the rules for what goes out by itself. */
    fun park(id: String) {
        release(id)
        byUser -= id
        quiet -= id
    }

    /** The conversation is locked, or not open any more: nothing in it is on its way as the user sent it. */
    fun conversationLeft(sessionId: String) {
        for (i in inSession(sessionId)) { byUser -= i.id; quiet -= i.id }
    }

    /** The connection went: nothing is under way any more, and what waits goes out by itself later (or not). */
    fun linkDown() {
        underWay.clear()
        shellsUnderWay.clear()
        calls.clear()
        byUser.clear()
        quiet.clear()
        reloaded.clear()
    }

    /** The bridge has it in its queue. */
    fun handOver(id: String) {
        park(id)
        if (item(id)?.state != OutboxItem.State.Discarding) change(id) { it.copy(attempted = true, state = OutboxItem.State.HandedOver, wantedBack = false) }
    }

    /** Its echo came, or the bridge says that it runs: the transcript has it, and this copy waits for the end of the turn. */
    fun take(id: String) {
        if (item(id)?.state == OutboxItem.State.Discarding) { remove(id); return }
        park(id)
        change(id) { it.copy(attempted = true, state = OutboxItem.State.Taken, wantedBack = false) }
    }

    /**
     * The turn (or the command) ended as it should: the agent has what was in it. One whose own call is still open is not in it yet,
     * or the answer says so.
     */
    fun turnEnded(sessionId: String, kind: OutboxItem.Kind = OutboxItem.Kind.Message) {
        for (i in inSession(sessionId)) if (i.kind == kind && i.state == OutboxItem.State.Taken && i.id !in calls) remove(i.id)
    }

    fun setNotSent(id: String, why: OutboxItem.State) {
        park(id)
        if (item(id)?.state == OutboxItem.State.Discarding) remove(id) else change(id) { it.copy(state = why) }
    }

    /** Done with: the bridge has it for good, or the user has it back. */
    fun remove(id: String) {
        park(id)
        reloaded -= id
        calls -= id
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
        val old = Clock.now() - item.writtenAt >= BRIDGE_REMEMBERS_MS
        // the bridge had taken it, and nobody can say more by now: no question for the user
        if (old && item.state == OutboxItem.State.Taken && (status.state == PromptState.Unknown || status.state == PromptState.Unsure)) { remove(item.id); return }
        when (status.state) {
            // it never got there, or it waited in the queue of a bridge that restarted
            PromptState.Unknown -> when {
                discarding -> {}
                // the bridge does not remember one that old: it may have run
                old -> setNotSent(item.id, OutboxItem.State.Unsure)
                else -> change(item.id) {
                    it.copy(
                        attempted = false, wantedBack = false,
                        state = when {
                            it.wantedBack -> OutboxItem.State.Failed
                            it.state.isNotSent -> it.state
                            it.kind == OutboxItem.Kind.Shell -> OutboxItem.State.Late
                            else -> OutboxItem.State.Waiting
                        },
                    )
                }
            }
            PromptState.Accepted -> when {
                discarding || item.state.isNotSent -> {}
                item.kind == OutboxItem.Kind.Shell -> take(item.id)
                else -> change(item.id) { it.copy(state = OutboxItem.State.Waiting) }
            }
            PromptState.Queued -> handOver(item.id)
            PromptState.Running -> take(item.id)
            PromptState.Done -> remove(item.id)
            // the bridge does not take this id again
            PromptState.Dropped -> if (item.wantedBack) setNotSent(renew(item.id), OutboxItem.State.Failed) else remove(item.id)
            PromptState.Unsure -> setNotSent(item.id, OutboxItem.State.Unsure)
        }
    }

    // MARK: the user's choice

    /**
     * Send on one that was not sent: as if written now, after what waits already and before the others that were not sent. One
     * nobody can account for gets a new id: the user decided that it runs again. The item as it waits now.
     */
    fun sendAgain(id: String, after: PromptBasis?, sendingNow: Boolean): OutboxItem? {
        val state = item(id)?.state?.takeIf { it.isNotSent } ?: return null
        val now = if (state == OutboxItem.State.Unsure) renew(id) else id
        val item = item(now)?.copy(state = OutboxItem.State.Waiting, writtenAt = Clock.now(), after = after) ?: return null
        reloaded -= id
        items = items.filter { it.id != now }
        put(item, sendingNow, ahead = true)
        save()
        return item
    }

    /** The same message under an id the bridge has not had. */
    private fun renew(id: String): String {
        val new = randomUuid().toString()
        items = items.map { if (it.id == id) it.copy(id = new, attempted = false, wantedBack = false) else it }
        return new
    }

    /** The user takes it out of the bridge's queue. If the answer gets lost, the next attach tells whether it is out. */
    fun wantBack(id: String, on: Boolean = true) = change(id) { it.copy(wantedBack = on) }

    /** What the composer has of a message it takes over. */
    class Returned(val text: String, val images: List<ByteArray>, val files: List<PendingFile>)

    /**
     * What a composer on screen takes over, in the order it was written: it is the composer's from here on. A message that cannot be
     * read as a whole stays where it is, as not sent.
     */
    suspend fun takeBack(ids: List<String>): Returned? {
        fun waiting() = items.filter { it.id in ids && it.kind == OutboxItem.Kind.Message && it.state == OutboxItem.State.Failed }
        val bytes = HashMap<String, ByteArray>()
        for (name in waiting().flatMap { it.blobs }) blob(name)?.let { bytes[name] = it }
        // nothing suspends from here on: whoever is cancelled before it has all of them has none
        val taken = waiting().filter { i -> i.blobs.all { it in bytes } }.ifEmpty { return null }
        // a file that was on the host from the start comes back as its link
        val text = taken.flatMap { i -> listOf(i.text) + i.files.filter { it.blob == null }.mapNotNull { FileRef.linkText(it.link) } }
        taken.forEach { remove(it.id) }
        return Returned(
            text.filter { it.isNotEmpty() }.joinToString("\n"), taken.flatMap { it.images }.map(bytes::getValue),
            taken.flatMap { it.files }.mapNotNull { f -> f.blob?.let { PendingFile(f.name, bytes.getValue(it)) } },
        )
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
        holdBack()
        held += adding
        if (store == null) return
        if (unread) { unsaved = true; return }
        val now = items
        scope.launch {
            // the lock is fair: saves land in the order they were made
            lock.withLock {
                val bytes = if (unsaved) held.toMap() else adding
                if (store.save(now, bytes, removing)) { held -= bytes.keys; unsaved = false } else unsaved = true
            }
        }
    }

    companion object {
        /** A message that waited longer than this is not sent by itself any more. */
        const val AUTO_SEND_LIMIT_MS = 5 * 60_000L
        /** The bridge remembers what it ran for seven days. When it does not know one older than this, that says nothing. */
        const val BRIDGE_REMEMBERS_MS = 6L * 24 * 3600_000
        /** What nobody sent or discarded in this time is dropped at the next start. */
        private const val KEEP_MS = 30L * 24 * 3600_000
    }
}
