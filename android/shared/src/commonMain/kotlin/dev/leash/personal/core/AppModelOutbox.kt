package dev.leash.personal.core

import dev.leash.personal.core.platform.Base64Codec
import dev.leash.personal.core.protocol.PromptBasis
import dev.leash.personal.core.protocol.PromptHandling
import dev.leash.personal.core.protocol.PromptOutcome
import dev.leash.personal.core.protocol.PromptParams
import dev.leash.personal.core.protocol.PromptState
import dev.leash.personal.core.protocol.ShellParams
import dev.leash.personal.core.protocol.ShellResult
import dev.leash.personal.core.protocol.UnsendParams
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.decodeResult
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.core.protocol.withField
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement

// Sending what is in the [Outbox]: a message is written there first and goes out as soon as its conversation is on a working
// link, now or after a reconnect. The bridge runs an id once, so nothing here has to know whether a lost frame arrived.

/** After this the bridge is asked again about a message it is still taking in, or that found the link closed. */
private const val RETRY_MS = 2_000L

/** The conversation as the user sees it; null when it was never loaded. */
private fun basis(st: ChatStore): PromptBasis? = st.epoch?.let { PromptBasis(it, st.lastSeq.toLong()) }

/** A message sent now goes out at once, from a conversation shown as it is: loaded, and not behind after a reconnect. */
private fun AppModel.canSendNow(st: ChatStore) =
    s.isReady(st.agent) && st.attached && st.lockedBy == null && !st.attaching && !st.pendingAttach && !st.reattachNeeded

internal fun AppModel.sendImpl(
    st: ChatStore,
    text: String,
    images: List<ByteArray>,
    files: List<PendingFile>,
    attachments: List<JsonElement>,
    steer: Boolean,
) {
    if (text.isEmpty() && images.isEmpty() && files.isEmpty() && attachments.isEmpty()) return
    userPromptedSessions += st.sessionId
    val now = canSendNow(st)
    outbox.write(st.sessionId, st.agent, text, images, files, attachments, steer, after = basis(st), sendingNow = now, quiet = now && st.running)
    pump(st)
}

/** The next waiting message of the conversation goes out, if it can. */
internal fun AppModel.pump(st: ChatStore) {
    val item = if (canSendNow(st)) outbox.next(st.sessionId) else null
    if (item != null) {
        val run = outbox.begin(item.id)
        if (item.files.all { it.link != null }) prompt(st, item.id, run)
        else scope.launch {
            try {
                for (i in item.files.indices) uploadFile(st, item.id, i)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                notTaken(st, item.id, run, e)
                return@launch
            }
            if (outbox.isCurrent(item.id, run)) prompt(st, item.id, run)
        }
    }
    outboxMoved(st)
}

/** Stores the item's file on the agent's host; the link stays with the item, so sending again does not upload again. */
private suspend fun AppModel.uploadFile(st: ChatStore, id: String, index: Int) {
    val file = outbox.item(id)?.files?.getOrNull(index) ?: return
    if (file.link != null) return
    val data = file.blob?.let { outbox.blob(it) } ?: throw BridgeError(-3, "the attached file is gone", issue = Issue.NoFileData)
    val link = upload(PendingFile(file.name, data), st)
    outbox.uploaded(id, index, link)
    val shown = st.outgoing.firstOrNull { it.id == id }?.item ?: return
    if (index < shown.files.size) FileRef.fromBlock(link)?.let { shown.files[index] = it; st.touch() }
}

private fun AppModel.prompt(st: ChatStore, id: String, run: Int) {
    val item = outbox.item(id) ?: return
    val sid = st.sessionId
    outbox.attempt(id)
    if (!st.running) {
        st.openingTurn = id
        st.turnStartedAtMs = Clock.now()
        st.running = true
        turnStartedHere(sid)
    }
    set { copy(running = running + sid) }
    // what the user just sent goes in any case; what waited goes only if nobody wrote here since
    val after = if (outbox.isByUser(id)) null else item.after
    scope.launch {
        try {
            val params = PromptParams(sessionId = sid, id = id, after = after, steer = if (item.steer) true else null, agent = st.agent)
            val r = link.call("session/prompt", params.toProtocolJson().withField("prompt", JsonArray(promptBlocks(item))), null)
            if (outbox.isCurrent(id, run)) taken(st, id, r)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            notTaken(st, id, run, e)
        }
    }
}

private suspend fun AppModel.promptBlocks(item: OutboxItem): List<JsonElement> = buildList {
    if (item.text.isNotEmpty()) add(jsonObj("type" to "text", "text" to item.text))
    for (name in item.images) outbox.blob(name)?.let { add(jsonObj("type" to "image", "mimeType" to "image/jpeg", "data" to Base64Codec.encode(it))) }
    item.files.forEach { f -> f.link?.let(::add) }
}

/** The bridge answered (a turn that ran answers with the agent's result: no outcome). */
private fun AppModel.taken(st: ChatStore, id: String, r: JsonElement) {
    val handled = if (r["outcome"] != null) decodeProtocol<PromptHandling>(r, "session/prompt result") else null
    when (handled?.outcome) {
        null, PromptOutcome.Steered, PromptOutcome.AlreadyRunning -> outbox.remove(id)
        PromptOutcome.Queued, PromptOutcome.QueuedToSteer -> outbox.handOver(id)
        PromptOutcome.MovedOn -> { outbox.setNotSent(id, OutboxItem.State.MovedOn); abandonTurn(st, id) }
        PromptOutcome.AlreadySent -> when (handled.state) {
            PromptState.Queued -> outbox.handOver(id)
            PromptState.Running -> outbox.remove(id)
            PromptState.Done, PromptState.Dropped -> { outbox.remove(id); abandonTurn(st, id) }
            PromptState.Unsure -> { outbox.setNotSent(id, OutboxItem.State.Unsure); abandonTurn(st, id) }
            PromptState.Accepted, PromptState.Unknown, null -> { outbox.release(id); abandonTurn(st, id); outboxMoved(st); pumpLater(st); return }
        }
    }
    pump(st)
}

/** The call (or an upload before it) failed. */
private suspend fun AppModel.notTaken(st: ChatStore, id: String, run: Int, e: Exception) {
    val code = (e as? BridgeError)?.code
    if (!outbox.isCurrent(id, run)) {
        // the agent had it already: the transcript says how that went
        if (code != BridgeError.CLOSED) hooks.haptic(Haptic.Error)
        return
    }
    when {
        code == BridgeError.CLOSED || code == BridgeError.TIMEOUT -> {
            abandonTurn(st, id)
            outbox.leaveWaiting(id)
            outboxMoved(st)
            pumpLater(st)
        }
        code == BridgeError.LOCKED_ELSEWHERE -> {
            st.lockedBy = e.holder ?: "other"
            st.attached = false
            giveBack(st, id, null)
        }
        (code == BridgeError.CHANGED_ELSEWHERE || code == BridgeError.NOT_ATTACHED) && outbox.reloadOnce(id) -> {
            outbox.release(id)
            abandonTurn(st, id, tell = false)
            attach(st)   // which sends it again
            if (!st.running) hooks.turnAborted(st.sessionId)
            if (st.lockedBy != null && outbox.item(id)?.state == OutboxItem.State.Waiting) giveBack(st, id, null)
        }
        else -> giveBack(st, id, e)
    }
}

/** Refused: what the user just sent goes back into the composer with the reason; what went by itself stays as not sent. */
private suspend fun AppModel.giveBack(st: ChatStore, id: String, e: Exception?) {
    val item = outbox.item(id) ?: return
    abandonTurn(st, id)
    if (!outbox.isByUser(id) || item.state == OutboxItem.State.Discarding) {
        outbox.setNotSent(id, OutboxItem.State.Failed)
    } else {
        val images = item.images.mapNotNull { outbox.blob(it) }
        val files = item.files.mapNotNull { f -> f.blob?.let { outbox.blob(it) }?.let { PendingFile(f.name, it) } }
        val links = item.files.filter { it.blob == null }.mapNotNull { FileRef.linkText(it.link) }
        outbox.remove(id)
        val text = (listOf(item.text) + links).filter { it.isNotEmpty() }.joinToString("\n")
        if (text.isNotEmpty()) st.unsentDraft = text
        if (images.isNotEmpty()) st.unsentImages = images
        if (files.isNotEmpty()) st.unsentFiles = files
        if (e != null) st.composerError = e.toProblem()
    }
    hooks.haptic(Haptic.Error)
    pump(st)
}

/** The turn [id] was to start does not run after all (unless the bridge has said meanwhile that one does). */
private fun AppModel.abandonTurn(st: ChatStore, id: String, tell: Boolean = true) {
    if (st.openingTurn != id) return
    st.openingTurn = null
    st.running = false
    set { copy(running = running - st.sessionId) }
    if (tell) hooks.turnAborted(st.sessionId)
}

private fun AppModel.pumpLater(st: ChatStore) {
    scope.launch { delay(RETRY_MS); if (stores[st.sessionId] === st) pump(st) }
}

// MARK: "!" commands

/** A command needs a working link and is never sent by itself: it is kept only to say what became of it when the link goes. */
internal fun AppModel.runShellImpl(st: ChatStore, command: String) {
    val cmd = command.trim().replace('“', '"').replace('”', '"').replace('‘', '\'').replace('’', '\'').replace("—", "--")
    if (cmd.isEmpty() || st.shellRunning) return
    if (!s.isConnected) { notConnected(st); return }
    startShell(st, outbox.write(st.sessionId, st.agent, cmd, kind = OutboxItem.Kind.Shell, sendingNow = true))
}

private fun AppModel.notConnected(st: ChatStore) {
    st.composerError = BridgeError.notConnected().toProblem()
    hooks.haptic(Haptic.Error)
}

private fun AppModel.startShell(st: ChatStore, item: OutboxItem) {
    st.shellRunning = true
    outbox.begin(item.id)
    outbox.attempt(item.id)
    outboxMoved(st)
    scope.launch {
        try {
            val params = ShellParams(sessionId = st.sessionId, id = item.id, command = item.text, agent = st.agent)
            val r = decodeResult<ShellResult>(link.call("bridge/shell", params.toProtocolJson(), 160_000), "bridge/shell result")
            outbox.remove(item.id)
            if (r.exitCode != 0L) hooks.haptic(Haptic.Warning)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            when ((e as? BridgeError)?.code) {
                BridgeError.CLOSED -> outbox.release(item.id)   // the next attach asks what became of it
                BridgeError.ALREADY_SENT -> outbox.remove(item.id)
                else -> {
                    outbox.remove(item.id)
                    st.composerError = e.toProblem()
                    hooks.haptic(Haptic.Error)
                }
            }
        }
        st.shellRunning = false
        outboxMoved(st)
    }
}

// MARK: the user's choice under a bubble

internal fun AppModel.sendAgainImpl(st: ChatStore, id: String) {
    val item = outbox.item(id) ?: return
    val now = canSendNow(st)
    if (item.kind == OutboxItem.Kind.Shell && (!now || st.running || st.shellRunning)) {
        if (!now) notConnected(st)
        return
    }
    val again = outbox.sendAgain(id, after = basis(st), sendingNow = now) ?: return
    // the same bubble, also under a new id
    st.outgoing = st.outgoing.map { if (it.id == id) it.copy(id = again.id) else it }
    if (item.kind == OutboxItem.Kind.Shell) startShell(st, again) else pump(st)
}

internal fun AppModel.discardImpl(st: ChatStore, id: String) {
    outbox.discard(id)
    abandonTurn(st, id)
    tellDiscarded(st)
    pump(st)
}

/** The bridge hears of messages thrown away after they had left once: it may have one, or yet get it. */
internal fun AppModel.tellDiscarded(st: ChatStore) {
    if (!s.isConnected) return
    for (item in outbox.inSession(st.sessionId)) {
        if (item.state != OutboxItem.State.Discarding || !unsending.add(item.id)) continue
        scope.launch {
            try {
                link.call("bridge/unsend", UnsendParams(sessionId = item.sessionId, id = item.id, agent = item.agent).toProtocolJson())
                outbox.remove(item.id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val code = (e as? BridgeError)?.code
                if (code != BridgeError.CLOSED && code != BridgeError.TIMEOUT) outbox.remove(item.id)
            } finally {
                unsending -= item.id
            }
            outboxMoved(st)
        }
    }
}

// MARK: what the outbox asks of the model

/** The bubbles, the deadline and a visit follow what changed in the outbox. */
internal fun AppModel.outboxMoved(st: ChatStore) {
    syncOutgoing(st)
    watchOutboxDeadline()
    if (st.sessionId in outboxVisits && !outbox.isBusy(st.sessionId)) {
        outboxVisits -= st.sessionId
        if (!isWatched(st.sessionId)) detach(st)
    }
}

internal fun AppModel.syncOutgoing(st: ChatStore) {
    val shown = st.outgoing.associateBy { it.id }
    st.outgoing = outbox.bubbles(st.sessionId).map { i ->
        val old = shown[i.id]
        val underWay = outbox.isUnderWay(i.id)
        OutgoingMessage(
            i.id, old?.item ?: bubble(st, i), i.state, underWay,
            opensTurn = st.openingTurn == i.id || (underWay && old?.opensTurn == true),
        )
    }
}

private fun AppModel.bubble(st: ChatStore, i: OutboxItem): MessageItem {
    val item = MessageItem(MessageItem.Role.User, if (i.kind == OutboxItem.Kind.Shell) "! " + i.text else i.text, null)
    item.synthetic = true
    item.files += i.files.map { f -> FileRef.fromBlock(f.link) ?: FileRef(f.name, "", f.size) }
    val held = i.images.mapNotNull(outbox::held)
    if (held.size == i.images.size) item.images += held.map { ChatImage.Local(it) }
    else scope.launch {
        val images = i.images.mapNotNull { outbox.blob(it) }
        // its echo brings them when it is a row of the transcript by now
        if (st.outgoing.any { it.item === item }) { item.images += images.map { ChatImage.Local(it) }; st.touch() }
    }
    return item
}

/** One timer, for the message that is the next to have waited too long. */
internal fun AppModel.watchOutboxDeadline() {
    outboxTimer?.cancel()
    val due = outbox.nextDeadline
    outboxTimer = if (due == null) null else scope.launch {
        delay(maxOf(0L, due - Clock.now()))
        expireOutbox()
    }
}

internal fun AppModel.expireOutbox() {
    for (sid in outbox.expire()) stores[sid]?.let { outboxMoved(it) }
    watchOutboxDeadline()
}

/** On `ready`: conversations with something to send or to tell are attached, also those nobody looks at (until it is done). */
internal fun AppModel.visitOutbox() {
    expireOutbox()
    for ((sid, agent) in outbox.sessionsNeedingLink()) {
        val st = store(sid)
        if (st.attached || st.pendingAttach) continue
        st.agent = agent
        st.pendingAttach = true
        outboxVisits += sid
    }
}

/** The link went: nothing is under way any more, and every conversation has to be attached again before it can send. */
internal fun AppModel.outboxLinkDown() {
    outbox.linkDown()
    for (st in stores.values) {
        if (st.attached) st.pendingAttach = true
        st.openingTurn?.let { abandonTurn(st, it) }   // the next attach tells whether it runs
        syncOutgoing(st)
    }
    watchOutboxDeadline()
}

/** The user's message [id] is in the transcript: the agent has it. */
internal fun AppModel.echoed(st: ChatStore, id: String) {
    if (outbox.item(id) == null) return
    outbox.remove(id)
    scope.launch { pump(st) }
}
