package dev.leash.personal.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject

internal suspend fun AppModel.refreshSessionsImpl() {
    if (!s.agentReady) return
    set { copy(sessionsLoading = true) }
    val version = ++listVersion
    try {
        val all = mutableListOf<SessionSummary>()
        val failed = mutableSetOf<String>()
        var cursor: String? = null
        var pages = 0
        do {
            val params = if (cursor != null) jsonObj("cursor" to cursor) else JsonObject(emptyMap())
            val r = link.call("session/list", params)
            all += (r["sessions"].array ?: emptyList()).mapNotNull(AppModel::summary)
            failed += r["_leash"]["errors"].obj?.keys.orEmpty()
            cursor = r["nextCursor"].string
            pages++
        } while (cursor != null && pages < 10)
        if (version == listVersion) applySessions(all, failed)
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
    for (r in next) {
        stores[r.id]?.let { st ->
            if (!st.attached && st.agent != r.agent) st.agent = r.agent
            if (st.cwd == null && r.cwd.isNotEmpty()) st.cwd = r.cwd
            if (st.title == null && r.title != null) st.title = r.title
        }
    }
    val sid = visibleSessionId
    val row = next.firstOrNull { it.id == sid }
    if (sceneActive && s.openRequest == null && row != null && !row.markedUnread && isUnread(row)) markSeen(row.id)
}

internal fun AppModel.applyRead(m: JsonElement) {
    val sid = m["sessionId"].string ?: return
    val seen = m["seenAt"].long
    val marked = m["markedUnread"].bool == true
    set { copy(sessions = sessions.map { if (it.id == sid) it.copy(seenAtMs = seen, markedUnread = marked) else it }) }
}

internal suspend fun AppModel.undoPreviewImpl(st: ChatStore, seq: Int?, messageId: String?, userIndex: Int?): UndoPreview {
    val params = linkedMapOf<String, Any?>("sessionId" to st.sessionId, "agent" to st.agent)
    if (seq != null && seq > 0) params["seq"] = seq
    if (!messageId.isNullOrEmpty()) params["messageId"] = messageId
    if (userIndex != null) params["userIndex"] = userIndex
    val r = link.call("bridge/undoPreview", j(params), 15_000)
    return UndoPreview.parse(r)
}

internal suspend fun AppModel.performUndoImpl(
    st: ChatStore,
    seq: Int?,
    messageId: String?,
    userIndex: Int?,
    revertFiles: Boolean,
): UndoResult {
    val params = linkedMapOf<String, Any?>(
        "sessionId" to st.sessionId,
        "agent" to st.agent,
        "revertFiles" to revertFiles,
    )
    if (seq != null && seq > 0) params["seq"] = seq
    if (!messageId.isNullOrEmpty()) params["messageId"] = messageId
    if (userIndex != null) params["userIndex"] = userIndex
    val r = try {
        link.call("bridge/undo", j(params), 45_000)
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        hooks.haptic(Haptic.Error)
        throw e
    }
    val result = UndoResult.parse(r)
    val newSid = result.newSessionId
    if (newSid != null) {
        val next = store(newSid)
        next.agent = st.agent
        next.cwd = st.cwd
        next.title = if (result.mode == "fork") st.title else null
        if (result.promptText.isNotEmpty()) setDraft(result.promptText, newSid)
        scope.launch { refreshSessions() }
    } else {
        attach(st)
        if (result.promptText.isNotEmpty()) st.unsentDraft = result.promptText
    }
    hooks.haptic(Haptic.Success)
    return result
}

internal suspend fun AppModel.forkSessionImpl(
    st: ChatStore,
    seq: Int? = null,
    messageId: String? = null,
): String {
    val params = linkedMapOf<String, Any?>(
        "sessionId" to st.sessionId,
        "agent" to st.agent,
    )
    if (seq != null && seq > 0) params["seq"] = seq
    if (!messageId.isNullOrEmpty()) params["messageId"] = messageId
    val r = link.call("bridge/fork", j(params), 30_000)
    val newSid = r["sessionId"].string?.takeIf { it.isNotEmpty() }
        ?: throw BridgeError(-32603, "bridge/fork returned no sessionId")
    val next = store(newSid)
    next.agent = st.agent
    next.cwd = r["cwd"].string ?: st.cwd
    next.title = st.title
    scope.launch { refreshSessions() }
    return newSid
}

internal suspend fun AppModel.attachImpl(st: ChatStore) {
    if (!s.isReady(st.agent)) { st.pendingAttach = true; return }
    if (st.attaching) { st.reattachNeeded = true; return }
    st.pendingAttach = false
    st.attaching = true
    st.bufferedUpdates.clear()
    st.loading = st.entries.isEmpty()
    st.loadError = null
    val echoAtStart = st.pendingEcho?.id
    val wasRunning = st.running
    val prevEpoch = st.epoch
    try {
        val params = linkedMapOf<String, Any?>("sessionId" to st.sessionId, "sinceSeq" to st.lastSeq, "agent" to st.agent, "paged" to true)
        st.epoch?.let { params["epoch"] = it }
        st.cwd?.let { params["cwd"] = it }
        val r = link.call("bridge/attach", j(params), 120_000)
        val events = r["events"].array ?: emptyList()
        val isReset = r["reset"].bool == true
        if (isReset) {
            bufferedChunks.remove(st.sessionId)
            st.reset(events)
            st.hasMoreHistory = r["hasMore"].bool ?: false
            st.oldestHistoryCursor = r["oldestCursor"].long
            st.loadingMoreHistory = false
        } else {
            for (e in events) st.ingest(e["seq"].int ?: 0, e["update"] ?: JsonNull)
        }
        st.epoch = r["epoch"].string
        val reportedSeq = r["lastSeq"].int
        if (reportedSeq != null) {
            st.lastSeq = if (isReset) reportedSeq else maxOf(st.lastSeq, reportedSeq)
        }
        if (st.bufferedUpdates.isNotEmpty()) {
            val buffered = st.bufferedUpdates.toList()
            st.bufferedUpdates.clear()
            st.ingestBatch(buffered, live = true)
        }
        st.cwd = r["cwd"].string ?: st.cwd
        r["title"].string?.let { st.title = it }
        st.running = r["running"].bool ?: false
        if (!st.running) {
            val reason = r["lastStopReason"].string
            if (reason != null) st.lastStopReason = reason
            else if (wasRunning && prevEpoch != null && prevEpoch != st.epoch) st.lastStopReason = "agent_exited"
        }
        r["turnStartedAt"].long?.let { st.turnStartedAtMs = it }
        st.liveTelemetry.bytesPerToken = LiveTurnTelemetry.bytesPerToken(r["bytesPerToken"])
        val busy = st.running || (r["subagents"].int ?: 0) > 0
        set { copy(running = if (busy) running + st.sessionId else running - st.sessionId) }
        st.setConfigOptions(r["configOptions"])
        st.setModes(r["modes"])
        st.setCommands(r["availableCommands"])
        st.autoApprove = r["autoApprove"].bool ?: false
        st.queued = QueuedMessage.list(r["queue"])
        for (p in r["pending"].array ?: emptyList()) addPending(p, notify = false)
        st.attached = true
        st.lockedBy = null
        if (!st.running && echoAtStart != null && st.pendingEcho?.id == echoAtStart) st.pendingEcho = null
        bumpAttachGeneration()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        if (e is BridgeError && e.code == BridgeError.LOCKED_ELSEWHERE) {
            st.lockedBy = e.holder ?: "other"
            st.attached = false
            st.pendingAttach = false
            if (echoAtStart != null && st.pendingEcho?.id == echoAtStart) st.pendingEcho = null
        } else {
            st.loadError = e.toProblem()
        }
    } finally {
        st.bufferedUpdates.clear()
        st.loading = false
        st.attaching = false
        val sid = st.sessionId
        val lock = st.lockedBy
        set { copy(sessions = sessions.map { if (it.id == sid && it.lockedBy != lock) it.copy(lockedBy = lock) else it }) }
        if (st.reattachNeeded) { st.reattachNeeded = false; scope.launch { attach(st) } }
    }
}

internal suspend fun AppModel.loadMoreHistoryImpl(st: ChatStore): Boolean {
    val cursor = st.oldestHistoryCursor ?: return false
    if (!st.attached || !st.hasMoreHistory || st.loadingMoreHistory) return false
    val epochAtStart = st.epoch
    st.loadingMoreHistory = true
    return try {
        val params = linkedMapOf<String, Any?>(
            "sessionId" to st.sessionId,
            "agent" to st.agent,
            "before" to cursor,
        )
        epochAtStart?.let { params["epoch"] = it }
        val r = link.call("bridge/history", j(params), 60_000)
        if (st.epoch != epochAtStart) return false
        val events = r["events"].array ?: emptyList()
        val added = st.prependHistory(events)
        st.hasMoreHistory = r["hasMore"].bool ?: false
        st.oldestHistoryCursor = r["oldestCursor"].long
        added > 0
    } catch (e: CancellationException) {
        throw e
    } catch (e: BridgeError) {
        if (e.code == -32024 && st.epoch == epochAtStart) attach(st)
        false
    } catch (_: Exception) {
        false
    } finally {
        st.loadingMoreHistory = false
    }
}

internal suspend fun AppModel.newSessionImpl(cwd: String, agent: String): String {
    val r = link.call("session/new", jsonObj("cwd" to cwd, "agent" to agent), 120_000)
    val id = r["sessionId"].string ?: throw BridgeError(-3, "agent returned no session id", issue = Issue.NoSessionId)
    val st = store(id)
    st.cwd = cwd
    st.agent = agent
    st.epoch = r["epoch"].string
    st.lastSeq = r["lastSeq"].int ?: 0
    st.setConfigOptions(r["configOptions"])
    st.setModes(r["modes"])
    st.attached = true
    set { if (sessions.any { it.id == id }) this else copy(sessions = listOf(SessionSummary(id, agent, cwd, null, Clock.now(), false, 0)) + sessions) }
    return id
}
