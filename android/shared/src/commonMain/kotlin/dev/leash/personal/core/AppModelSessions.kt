package dev.leash.personal.core

import dev.leash.personal.core.protocol.UndoPreview
import dev.leash.personal.core.protocol.UndoResult
import dev.leash.personal.core.protocol.UndoPreviewParams
import dev.leash.personal.core.protocol.UndoParams
import dev.leash.personal.core.protocol.UndoKind
import dev.leash.personal.core.protocol.ForkParams
import dev.leash.personal.core.protocol.ForkResult
import dev.leash.personal.core.protocol.decodeResult
import dev.leash.personal.core.protocol.AttachParams
import dev.leash.personal.core.protocol.AttachResult
import dev.leash.personal.core.protocol.HistoryParams
import dev.leash.personal.core.protocol.HistoryResult
import dev.leash.personal.core.protocol.ProtocolError
import dev.leash.personal.core.protocol.SessionList
import dev.leash.personal.core.protocol.SessionRead
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.toProtocolJson
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

internal suspend fun AppModel.refreshSessionsImpl() {
    if (!s.agentReady) return
    set { copy(sessionsLoading = true) }
    val version = ++listVersion
    try {
        // every agent's list, merged by the bridge (no paging)
        val list = decodeProtocol<SessionList>(link.call("session/list", JsonObject(emptyMap())), "session/list result")
            ?: throw ProtocolError("session/list result", IllegalArgumentException("no result"))
        if (version == listVersion) applySessions(list.sessions.map(SessionSummary::of), list.failed.toSet())
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        if (version == listVersion) set { copy(sessionsError = e.toProblem()) }
    } finally {
        set { copy(sessionsLoading = false) }
    }
}

internal fun AppModel.applySessions(all: List<SessionSummary>, failed: Set<String>) {
    val ids = all.mapTo(HashSet()) { it.id }
    val kept = s.sessions.filter { it.agent in failed && it.id !in ids }
    var next = (all + kept).sortedByDescending { it.updatedAtMs ?: Long.MIN_VALUE }
    next = next.map { if (it.id in s.running) it.copy(running = true) else it }
    next = withPendingCounts(next)
    set { copy(sessions = next, sessionsError = null) }
    settleAgents()
    for (r in next) {
        stores[r.id]?.let { st ->
            if ((st.cwd == null || r.isLocalWorkspace) && r.cwd.isNotEmpty()) st.cwd = r.cwd
            if (st.title == null && r.title != null) st.title = r.title
        }
    }
    val sid = visibleSessionId
    val row = next.firstOrNull { it.id == sid }
    if (sceneActive && s.openRequest == null && row != null && !row.markedUnread && isUnread(row)) markSeen(row.id)
}

/** Another device (or this one, echoed) read a conversation or marked it unread. */
internal fun AppModel.applyRead(r: SessionRead) {
    set { copy(sessions = sessions.map { if (it.id == r.sessionId) it.copy(seenAtMs = r.seenAt, markedUnread = r.markedUnread) else it }) }
}

internal suspend fun AppModel.undoPreviewImpl(st: ChatStore, seq: Int?, messageId: String?, userIndex: Int?): UndoPreview {
    val params = UndoPreviewParams(st.sessionId, seq?.takeIf { it > 0 }?.toLong(), messageId?.takeIf { it.isNotEmpty() }, userIndex?.toLong(), st.agent)
    return decodeResult(link.call("bridge/undoPreview", params.toProtocolJson(), 15_000), "bridge/undoPreview result")
}

internal suspend fun AppModel.performUndoImpl(
    st: ChatStore,
    seq: Int?,
    messageId: String?,
    userIndex: Int?,
    revertFiles: Boolean,
): UndoResult {
    val params = UndoParams(st.sessionId, seq?.takeIf { it > 0 }?.toLong(), messageId?.takeIf { it.isNotEmpty() }, userIndex?.toLong(), revertFiles, st.agent)
    val result = try {
        decodeResult<UndoResult>(link.call("bridge/undo", params.toProtocolJson(), 45_000), "bridge/undo result")
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        hooks.haptic(Haptic.Error)
        throw e
    }
    val newSid = result.newSessionId
    if (newSid != null) {
        val next = store(newSid)
        next.agent = st.agent
        next.cwd = st.cwd
        next.title = if (result.mode == UndoKind.Fork) st.title else null
        if (result.promptText.isNotEmpty()) setDraft(result.promptText, newSid)
        scope.launch { refreshSessions() }
    } else {
        attach(st)
        putBack(st, result.promptText)
    }
    hooks.haptic(Haptic.Success)
    return result
}

internal suspend fun AppModel.forkSessionImpl(
    st: ChatStore,
    seq: Int? = null,
    messageId: String? = null,
): String {
    val params = ForkParams(st.sessionId, seq?.takeIf { it > 0 }?.toLong(), messageId?.takeIf { it.isNotEmpty() }, st.agent)
    val r = decodeResult<ForkResult>(link.call("bridge/fork", params.toProtocolJson(), 30_000), "bridge/fork result")
    val next = store(r.sessionId)
    next.agent = st.agent
    next.cwd = s.workspaceOf(st.sessionId)?.root ?: r.cwd
    next.title = st.title
    scope.launch { refreshSessions() }
    return r.sessionId
}

internal suspend fun AppModel.attachImpl(st: ChatStore) {
    if (!s.isReady(st.agent)) { st.pendingAttach = true; return }
    if (st.attaching) { st.reattachNeeded = true; return }
    st.pendingAttach = false
    st.attaching = true
    st.bufferedUpdates.clear()
    st.loading = st.entries.isEmpty()
    st.loadError = null
    val wasRunning = st.running
    val prevEpoch = st.epoch
    val askedAt = Clock.now()
    var done = false
    try {
        val params = AttachParams(
            sessionId = st.sessionId, sinceSeq = st.lastSeq.toLong(), epoch = st.epoch, cwd = st.cwd, paged = true, pageBytes = pageSize.bytes, agent = st.agent,
            outbox = outbox.toAskAbout(st.sessionId).ifEmpty { null },
        )
        val r = link.call("bridge/attach", params.toProtocolJson(), 120_000)
        // the typed rest; the events and the agent's config stay the JSON they came as (never visited by the decoder)
        val a = decodeProtocol<AttachResult>(r, "bridge/attach result") ?: throw ProtocolError("bridge/attach result", IllegalArgumentException("no result"))
        val events = r["events"].array ?: emptyList()
        val isReset = a.reset
        if (isReset) {
            bufferedChunks.remove(st.sessionId)
            st.reset(events)
            st.hasMoreHistory = a.hasMore ?: false
            st.oldestHistoryCursor = a.oldestCursor
            st.loadingMoreHistory = false
        } else {
            for (e in events) st.ingest(e["seq"].int ?: 0, e["update"] ?: JsonNull)
        }
        st.epoch = a.epoch
        val reportedSeq = a.lastSeq.toInt()
        st.lastSeq = if (isReset) reportedSeq else maxOf(st.lastSeq, reportedSeq)
        if (st.bufferedUpdates.isNotEmpty()) {
            val buffered = st.bufferedUpdates.toList()
            st.bufferedUpdates.clear()
            st.ingestBatch(buffered, live = true)
        }
        // the agent of a conversation on a desktop runs in some folder of the bridge's computer: that is not its folder
        st.cwd = s.workspaceOf(st.sessionId)?.root ?: a.cwd ?: st.cwd
        a.title?.let { st.title = it }
        st.running = a.running
        if (!st.running) {
            val reason = a.lastStopReason
            if (reason != null) st.lastStopReason = reason
            else if (wasRunning && prevEpoch != null && prevEpoch != st.epoch) st.lastStopReason = "agent_exited"
        }
        a.turnStartedAt?.let { st.turnStartedAtMs = it }
        st.openingTurn = null
        st.turnStamp = if (a.running) a.turnStartedAt else null
        st.liveTelemetry.bytesPerToken = LiveTurnTelemetry.bytesPerToken(JsonPrimitive(a.bytesPerToken))
        val busy = st.running || a.subagents > 0
        set { copy(running = if (busy) running + st.sessionId else running - st.sessionId) }
        st.setConfigOptions(r["configOptions"])
        st.setModes(r["modes"])
        st.setCommands(r["availableCommands"])
        st.setPromptSuggestions(r["promptSuggestions"])
        st.autoApprove = a.autoApprove
        st.queued = a.queue.map(QueuedMessage::of)
        for (p in r["pending"].array ?: emptyList()) addPending(p, notify = false)
        st.attached = true
        st.lockedBy = null
        a.outbox?.forEach(outbox::apply)
        for (q in a.queue) q.promptId?.let(::handedOver)
        // a stop that did not get through is for that turn only
        val stop = st.stopWanted
        st.stopWanted = null
        if (stop != null && stop == st.turnStamp) cancel(st)
        done = true
        bumpAttachGeneration()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        if (e is BridgeError && e.code == BridgeError.LOCKED_ELSEWHERE) {
            st.lockedBy = e.holder ?: "other"
            st.attached = false
            st.pendingAttach = false
        } else {
            st.loadError = e.toProblem()
            pageMissed(e, askedAt)
            // the connection went, not the conversation: `ready` attaches again
            if (e is BridgeError && e.code == BridgeError.CLOSED && (isWatched(st.sessionId) || st.sessionId in outboxVisits)) st.pendingAttach = true
        }
    } finally {
        st.bufferedUpdates.clear()
        st.loading = false
        st.attaching = false
        val sid = st.sessionId
        val lock = st.lockedBy
        set { copy(sessions = sessions.map { if (it.id == sid && it.lockedBy != lock) it.copy(lockedBy = lock) else it }) }
        // what could not be loaded cannot be sent either: from here on it waits like anything written offline
        if (!done) outbox.conversationLeft(sid)
        if (st.reattachNeeded) { st.reattachNeeded = false; scope.launch { attach(st) } }
        else {
            if (done) tellDiscarded(st)
            pump(st)
        }
    }
}

internal suspend fun AppModel.loadMoreHistoryImpl(st: ChatStore): Boolean {
    val cursor = st.oldestHistoryCursor ?: return false
    if (!st.attached || !st.hasMoreHistory || st.loadingMoreHistory) return false
    val epochAtStart = st.epoch
    val askedAt = Clock.now()
    st.loadingMoreHistory = true
    return try {
        val params = HistoryParams(sessionId = st.sessionId, before = cursor, maxBytes = pageSize.bytes, epoch = epochAtStart, agent = st.agent)
        val r = link.call("bridge/history", params.toProtocolJson(), 60_000)
        if (st.epoch != epochAtStart) return false
        val page = decodeProtocol<HistoryResult>(r, "bridge/history result") ?: throw ProtocolError("bridge/history result", IllegalArgumentException("no result"))
        val events = r["events"].array ?: emptyList()
        val added = st.prependHistory(events)
        st.hasMoreHistory = page.hasMore
        st.oldestHistoryCursor = page.oldestCursor
        added > 0
    } catch (e: CancellationException) {
        throw e
    } catch (e: BridgeError) {
        if (e.code == -32024 && st.epoch == epochAtStart) attach(st)
        pageMissed(e, askedAt)
        false
    } catch (e: ProtocolError) {
        // the bridge and the app are out of step: asking again would fail the same way
        set { copy(sessionsError = e.toProblem()) }
        st.hasMoreHistory = false
        false
    } catch (_: Exception) {
        false
    } finally {
        st.loadingMoreHistory = false
    }
}

/** A page of transcript did not come: the next one is smaller, if this one was too much for the link. */
private fun AppModel.pageMissed(e: Exception, askedAt: Long) {
    val code = (e as? BridgeError)?.code
    if (code == BridgeError.CLOSED || code == BridgeError.TIMEOUT) pageSize.missed(Clock.now() - askedAt, timedOut = code == BridgeError.TIMEOUT)
}

internal suspend fun AppModel.newSessionImpl(
    cwd: String,
    agent: String,
    workspace: dev.leash.personal.core.protocol.SessionWorkspaceRef? = null,
): String {
    val fields = linkedMapOf<String, kotlinx.serialization.json.JsonElement>(
        "cwd" to JsonPrimitive(cwd),
        "agent" to JsonPrimitive(agent),
    )
    if (workspace != null) {
        fields["workspace"] = workspace.toProtocolJson()
    }
    val r = link.call("session/new", JsonObject(fields), 120_000)
    val id = r["sessionId"].string ?: throw BridgeError(-3, "agent returned no session id", issue = Issue.NoSessionId)
    val effectiveCwd = workspace?.root ?: cwd
    val st = store(id)
    st.cwd = effectiveCwd
    st.agent = agent
    st.epoch = r["epoch"].string
    st.lastSeq = r["lastSeq"].int ?: 0
    st.setConfigOptions(r["configOptions"])
    st.setModes(r["modes"])
    st.attached = true
    set { if (sessions.any { it.id == id }) this else copy(sessions = listOf(SessionSummary(id, agent, effectiveCwd, null, Clock.now(), false, 0, workspace = workspace)) + sessions) }
    return id
}
