package dev.leash.personal.core

import dev.leash.personal.core.platform.Base64Codec
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.PromptBasis
import dev.leash.personal.core.protocol.PromptHandling
import dev.leash.personal.core.protocol.PromptOutcome
import dev.leash.personal.core.protocol.PromptParams
import dev.leash.personal.core.protocol.PromptState
import dev.leash.personal.core.protocol.PromptStatus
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

/** A message sent into a running turn is the queue tray's to show; a bubble only when that takes this long. */
private const val QUIET_MS = 2_000L
/** A composer on screen takes at once what it is offered. */
private const val OFFER_MS = 500L

/**
 * The conversation as it is on screen, for a message that goes out later. Nothing was on screen before it was loaded once: that
 * fits no conversation, and the user decides when they have seen it.
 */
private fun basis(st: ChatStore): PromptBasis = st.epoch?.let { PromptBasis(it, st.lastSeq.toLong()) } ?: PromptBasis("", 0)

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
    val quiet = now && st.running
    val item = outbox.write(st.sessionId, st.agent, text, images, files, attachments, steer, after = basis(st), sendingNow = now, quiet = quiet)
    if (quiet) scope.launch { delay(QUIET_MS); if (outbox.unquiet(item.id)) syncOutgoing(st) }
    pump(st)
}

/** The next waiting message of the conversation goes out, if it can. */
internal fun AppModel.pump(st: ChatStore) {
    // while it is loaded again for a message ([notTaken]), that one is still on its way
    if (!canSendNow(st) && !st.attaching) outbox.conversationLeft(st.sessionId)
    expireOutbox()
    val item = if (canSendNow(st)) outbox.next(st.sessionId) else null
    if (item != null) {
        val run = outbox.begin(item.id)
        val byUser = outbox.isByUser(item.id)
        if (item.files.none { it.needsUpload() }) prompt(st, item.id, run, byUser)
        else scope.launch {
            try {
                for (i in item.files.indices) uploadFile(st, item.id, i)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                notTaken(st, item.id, run, byUser, e)
                return@launch
            }
            if (outbox.isCurrent(item.id, run)) prompt(st, item.id, run, byUser)
        }
    }
    outboxMoved(st)
}

/** Stores the item's file on the agent's host; the link stays with the item, so sending again does not upload again. */
private suspend fun AppModel.uploadFile(st: ChatStore, id: String, index: Int) {
    val file = outbox.item(id)?.files?.getOrNull(index) ?: return
    if (!file.needsUpload()) return
    val data = file.blob?.let { outbox.blob(it) } ?: throw unreadable(file.name)
    val link = upload(PendingFile(file.name, data), st)
    outbox.uploaded(id, index, link)
    val shown = st.outgoing.firstOrNull { it.id == id }?.item ?: return
    if (index < shown.files.size) FileRef.fromBlock(link)?.let { shown.files[index] = it; st.touch() }
}

private fun unreadable(name: String?) = BridgeError(-3, "couldn't read ${name ?: "a picture"}", issue = Issue.Unreadable, detail = name)

private fun AppModel.prompt(st: ChatStore, id: String, run: Int, byUser: Boolean) {
    val item = outbox.item(id) ?: return
    // locked or closed while its files went up: it was meant for the conversation as it was then
    if (!canSendNow(st)) { outbox.park(id); outboxMoved(st); return }
    val sid = st.sessionId
    if (!st.running) {
        st.openingTurn = id
        st.turnStartedAtMs = Clock.now()
        st.running = true
        turnStartedHere(sid)
    }
    set { copy(running = running + sid) }
    scope.launch {
        try {
            val prompt = JsonArray(promptBlocks(item))
            if (!outbox.isCurrent(id, run)) return@launch
            // what the user just sent goes in any case; what waited goes only if nobody wrote here since
            val after = if (outbox.isByUser(id)) null else item.after ?: PromptBasis("", 0)
            val params = PromptParams(sessionId = sid, id = id, after = after, steer = if (item.steer) true else null, agent = st.agent)
            outbox.attempt(id)
            val r = link.call("session/prompt", params.toProtocolJson().withField("prompt", prompt), null)
            taken(st, id, r)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            notTaken(st, id, run, byUser, e)
        }
    }
}

/** All of the message, or none of it. */
private suspend fun AppModel.promptBlocks(item: OutboxItem): List<JsonElement> = buildList {
    if (item.text.isNotEmpty()) add(jsonObj("type" to "text", "text" to item.text))
    for (name in item.images) {
        val data = outbox.blob(name) ?: throw unreadable(null)
        add(jsonObj("type" to "image", "mimeType" to "image/jpeg", "data" to Base64Codec.encode(data)))
    }
    item.files.forEach { f -> f.link?.let(::add) }
}

/** The bridge answered (a turn that ran answers with the agent's result: no outcome). */
private fun AppModel.taken(st: ChatStore, id: String, r: JsonElement) {
    outbox.answered(id)
    val handled = if (r["outcome"] != null) decodeProtocol<PromptHandling>(r, "session/prompt result") else null
    if (outbox.item(id) == null) { pump(st); return }
    when (handled?.outcome) {
        null -> outbox.remove(id)
        PromptOutcome.Steered, PromptOutcome.AlreadyRunning -> outbox.take(id)
        PromptOutcome.Queued, PromptOutcome.QueuedToSteer -> outbox.handOver(id)
        PromptOutcome.MovedOn -> { outbox.setNotSent(id, OutboxItem.State.MovedOn); abandonTurn(st, id) }
        PromptOutcome.AlreadySent -> {
            val state = handled.state
            if (state != PromptState.Running && state != PromptState.Queued) abandonTurn(st, id)
            outbox.release(id)
            if (state != null) outbox.apply(PromptStatus(id, state))
            // the bridge is still looking at the first one: ask again shortly
            if (state == PromptState.Accepted) { outboxMoved(st); pumpLater(st); return }
        }
    }
    pump(st)
}

/** The call (or an upload before it) failed. */
private suspend fun AppModel.notTaken(st: ChatStore, id: String, run: Int, byUser: Boolean, e: Exception) {
    val code = (e as? BridgeError)?.code
    if (code != BridgeError.CLOSED) outbox.answered(id)
    val item = outbox.item(id)
    if (item == null || item.state == OutboxItem.State.Taken) {
        // its echo has come: what went wrong is the turn, which the transcript tells
        if (code == BridgeError.CLOSED) return
        hooks.haptic(Haptic.Error)
        // an agent that stopped may not have it: the next attach says so
        if ((e as? BridgeError)?.problem?.kind != CallFailure.AgentExited) outbox.remove(id)
        return
    }
    if (!outbox.isCurrent(id, run)) return   // the connection went ([outboxLinkDown])
    when {
        code == BridgeError.CLOSED || code == BridgeError.TIMEOUT -> {
            abandonTurn(st, id)
            outbox.park(id)
            outboxMoved(st)
            pumpLater(st)
        }
        code == BridgeError.LOCKED_ELSEWHERE -> {
            st.lockedBy = e.holder ?: "other"
            st.attached = false
            giveBack(st, id, byUser, null)
        }
        (code == BridgeError.CHANGED_ELSEWHERE || code == BridgeError.NOT_ATTACHED) && outbox.reloadOnce(id) -> {
            outbox.release(id)
            abandonTurn(st, id, tell = false)
            attach(st)   // which sends it again
            if (!st.running) hooks.turnAborted(st.sessionId)
            if (st.lockedBy != null) giveBack(st, id, byUser, null)
        }
        else -> giveBack(st, id, byUser, e)
    }
}

/** Refused: it stays in the transcript as not sent. Is the user still there, the composer may take it over ([takeBack]). */
private fun AppModel.giveBack(st: ChatStore, id: String, byUser: Boolean, e: Exception?) {
    if (outbox.item(id)?.state?.isNotSent != false) return
    abandonTurn(st, id)
    outbox.setNotSent(id, OutboxItem.State.Failed)
    if (byUser && outbox.item(id) != null) {
        if (e != null) st.composerError = e.toProblem()
        offer(st, id)
    }
    hooks.haptic(Haptic.Error)
    pump(st)
}

/** To the composer of this conversation, if one is on screen. It takes it at once, or the message shows as not sent. */
private fun AppModel.offer(st: ChatStore, id: String) {
    if (!isWatched(st.sessionId)) return
    st.givenBack = st.givenBack + id
    scope.launch { delay(OFFER_MS); withdraw(st, listOf(id)) }
}

/** No composer took these. */
internal fun AppModel.withdraw(st: ChatStore, ids: List<String>) {
    if (st.givenBack.none { it in ids }) return
    st.givenBack = st.givenBack.filter { it !in ids }
    syncOutgoing(st)
}

/**
 * The composer takes what it was offered, all of it in the order it was written. It is the composer's from then on: what was typed
 * there meanwhile stays after it.
 */
internal suspend fun AppModel.takeBackImpl(st: ChatStore): Outbox.Returned? {
    val ids = st.givenBack
    if (ids.isEmpty()) return null
    val taken = outbox.takeBack(ids)
    withdraw(st, ids)
    return taken
}

/** What the user gets back from the bridge (a message taken out of its queue, an undone one). */
internal fun AppModel.putBack(st: ChatStore, text: String, images: List<ByteArray> = emptyList()) {
    if (text.isEmpty() && images.isEmpty()) return
    offer(st, outbox.putBack(st.sessionId, st.agent, text, images))
    syncOutgoing(st)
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
    if (!s.isConnected) {
        // the composer has let go of it: it stays, for the user to run or throw away
        outbox.setNotSent(outbox.write(st.sessionId, st.agent, cmd, kind = OutboxItem.Kind.Shell).id, OutboxItem.State.Failed)
        outboxMoved(st)
        notConnected(st)
        return
    }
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
                // the next attach says whether it ran
                BridgeError.CLOSED -> outbox.release(item.id)
                BridgeError.TIMEOUT -> { outbox.release(item.id); scope.launch { attach(st) } }
                BridgeError.ALREADY_SENT -> outbox.remove(item.id)
                else -> {
                    // refused before it ran: the command is still the user's
                    if (outbox.item(item.id)?.state == OutboxItem.State.Taken) outbox.remove(item.id) else outbox.setNotSent(item.id, OutboxItem.State.Failed)
                    st.composerError = e.toProblem()
                    hooks.haptic(Haptic.Error)
                }
            }
        }
        outbox.answered(item.id)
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
    // what the composer is about to have draws no bubble
    st.outgoing = outbox.bubbles(st.sessionId).filter { it.state != OutboxItem.State.Failed || it.id !in st.givenBack }.map { i ->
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
    // it could not be read when the app started
    scope.launch { if (outbox.load()) { stores.values.forEach(::syncOutgoing); visitOutbox(); attachWaiting() } }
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

/** The queue the bridge sent holds this message. */
internal fun AppModel.handedOver(id: String) {
    if (outbox.item(id)?.state == OutboxItem.State.Waiting) outbox.handOver(id)
}

/**
 * The user's message [id] is in the transcript. The bridge writes down that it gave it to the agent only after that, so the copy
 * here stays until the turn is over.
 */
internal fun AppModel.echoed(st: ChatStore, id: String) {
    val item = outbox.item(id) ?: return
    if (item.state == OutboxItem.State.Taken) return
    outbox.take(id)
    scope.launch { pump(st) }
}

/** A turn ended, or a command. When the agent stopped in the middle, what it has is asked at the next attach. */
internal fun AppModel.turnOver(sessionId: String, stopReason: String?, kind: OutboxItem.Kind = OutboxItem.Kind.Message) {
    if (stopReason != "error" && stopReason != "agent_exited") outbox.turnEnded(sessionId, kind)
}
