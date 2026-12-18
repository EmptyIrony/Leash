package dev.leash.personal.core

import dev.leash.personal.core.protocol.BoardSnapshot
import dev.leash.personal.core.protocol.ProtocolError
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.QuotaPush
import dev.leash.personal.core.protocol.decodeProtocol
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull

internal fun AppModel.handleMessage(m: JsonElement) {
    when (m["op"].string) {
        "ready" -> {
            applyAgent(m["agent"])
            val agents = (m["agents"].array ?: emptyList()).mapNotNull(::agentInfo)
            var quotas = s.quotas
            var quotaErrors = s.quotaErrors
            fun readQuota(id: String, j: JsonElement?) {
                try {
                    decodeProtocol<QuotaInfo>(j, "quota")?.let { quotas = quotas + (id to it) }
                } catch (e: ProtocolError) {
                    quotaErrors = quotaErrors + (id to e.toProblem())
                }
            }
            for (a in m["agents"].array ?: emptyList()) readQuota(a["id"].string ?: continue, a["quota"])
            if (agents.isEmpty()) readQuota("agy", m["quota"])
            val running = (m["running"].array ?: emptyList()).mapNotNull { it.string }.toSet()
            val pend = LinkedHashMap<String, PendingRequest>()
            for (p in m["pending"].array ?: emptyList()) parsePending(p)?.let { pend[it.key] = it }
            val bridge = m["bridge"]
            val usageCap = bridge["usage"].bool ?: s.usageSupported
            val teamCap = bridge["team"].bool == true
            val desk = m["desk"].bool ?: false
            val (board, boardError) = readTeamBoard(m["team"])
            set {
                copy(
                    bridgeHome = bridge["home"].string,
                    bridgeHostname = bridge["hostname"].string,
                    bridgePlatform = bridge["platform"].string,
                    usageSupported = usageCap,
                    teamSupported = teamCap,
                    teamBoard = board,
                    teamBoardError = boardError,
                    deskAttended = desk,
                    agents = agents,
                    quotas = quotas,
                    quotaErrors = quotaErrors,
                    pending = pend,
                    running = running,
                )
            }
            if (agents.isNotEmpty() && teamCap != s.teamTabs) setTeamTabs(teamCap)
            for ((sid, st) in stores) {
                if (!st.attached && sid !in running) st.running = false
            }
            turnStarts.keys.retainAll(running)
            hooks.requestsReconciled(pend.keys.toSet())
            refreshPendingCounts()
            scope.launch { refreshSessions() }
            scope.launch { refreshQuota() }
            for (st in stores.values.toList()) {
                if ((st.attached || st.pendingAttach) && s.isReady(st.agent)) scope.launch { attach(st) }
            }
        }
        "agent" -> {
            val id = m["agentId"].string
            if (id != null) {
                set {
                    copy(agents = agents.map { a ->
                        if (a.id != id) a else {
                            val info = m["info"]
                            a.copy(
                                state = m["state"].string ?: a.state,
                                error = m["error"].string,
                                name = if (info != null && !info.isJsonNull) (info["agentInfo"]["title"].string ?: info["agentInfo"]["name"].string) else a.name,
                                imageInput = if (info != null && !info.isJsonNull) (info["agentCapabilities"]["promptCapabilities"]["image"].bool ?: false) else a.imageInput,
                                steering = m["steering"].bool ?: false,
                                turbo = m["turbo"].bool ?: false,
                                btw = m["btw"].bool ?: false,
                                orchestrator = m["orchestrator"].bool ?: a.orchestrator,
                                undo = m["undo"].string,
                                fork = m["fork"].bool ?: false,
                                canUpdate = m["canUpdate"].bool ?: a.canUpdate,
                                update = if (m.obj?.containsKey("update") == true) AgentUpdateStatus.parse(m["update"]) else a.update,
                            )
                        }
                    })
                }
            }
            if (id == null || id == "agy") applyAgent(m)
            if (s.agentState == "ready" || m["state"].string == "ready") {
                scope.launch { refreshSessions() }
                for (st in stores.values.toList()) {
                    if ((st.attached || st.pendingAttach) && s.isReady(st.agent)) scope.launch { attach(st) }
                }
            }
        }
        "update" -> {
            val sid = m["sessionId"].string ?: return
            val st = stores[sid] ?: return
            val ep = m["epoch"].string
            if (ep != null && st.epoch != null && ep != st.epoch) {
                flushBufferedChunks(sid)
                scope.launch { attach(st) }
                return
            }
            val seq = m["seq"].int ?: 0
            val upd = m["update"] ?: JsonNull
            if (st.attaching) {
                st.bufferedUpdates += seq to upd
                return
            }
            val kind = upd["sessionUpdate"].string
            if (kind == "agent_message_chunk" || kind == "agent_thought_chunk") {
                if (chunkFlushJob?.isActive != true && bufferedChunks.isEmpty()) {
                    st.ingest(seq, upd, live = true)
                    scheduleChunkFlush()
                } else {
                    bufferedChunks.getOrPut(sid) { mutableListOf() }.add(seq to upd)
                    scheduleChunkFlush()
                }
            } else {
                flushBufferedChunks(sid)
                st.ingest(seq, upd, live = true)
            }
        }
        "request" -> addPending(m, notify = true)
        "resolved" -> {
            m["key"].string?.let { k -> set { copy(pending = pending - k) }; hooks.requestResolved(k) }
            refreshPendingCounts()
        }
        "turn" -> handleTurn(m)
        "session_info" -> {
            val sid = m["sessionId"].string ?: return
            val t = m["title"].string
            if (t != null) {
                set { copy(sessions = sessions.map { if (it.id == sid && it.title != t) it.copy(title = t) else it }) }
                stores[sid]?.title = t
            }
        }
        "queue" -> m["sessionId"].string?.let { sid -> stores[sid]?.queued = QueuedMessage.list(m["items"]) }
        "shell" -> m["sessionId"].string?.let { sid -> stores[sid]?.shellRunning = m["running"].bool == true }
        "session_flags" -> m["sessionId"].string?.let { sid -> stores[sid]?.autoApprove = m["autoApprove"].bool ?: false }
        "agent_flags" -> {
            val id = m["agentId"].string
            val orch = m["orchestrator"].bool
            if (id != null && orch != null) {
                set { copy(agents = agents.map { if (it.id == id) it.copy(orchestrator = orch) else it }) }
            }
        }
        "agent_update" -> {
            val id = m["agentId"].string
            if (id != null) {
                val upd = AgentUpdateStatus.parse(m["update"])
                set { copy(agents = agents.map { if (it.id == id) it.copy(update = upd) else it }) }
            }
        }
        "session_locked" -> {
            val sid = m["sessionId"].string ?: return
            val by = m["lockedBy"].string ?: "other"
            stores[sid]?.let { if (!it.running) { it.lockedBy = by; it.attached = false; it.pendingAttach = false } }
            set { copy(sessions = sessions.map { if (it.id == sid && it.lockedBy != by) it.copy(lockedBy = by) else it }) }
        }
        "session_unlocked" -> {
            val sid = m["sessionId"].string ?: return
            set { copy(sessions = sessions.map { if (it.id == sid && it.lockedBy != null) it.copy(lockedBy = null) else it }) }
            val st = stores[sid]
            if (st != null && st.lockedBy != null) {
                st.lockedBy = null
                if (visibleSessionId == sid) scope.launch { attach(st) }
            }
        }
        "quota" -> {
            try {
                val push = decodeProtocol<QuotaPush>(m, "quota push") ?: return
                set { copy(quotas = quotas + (push.agentId to push.quota), quotaErrors = quotaErrors - push.agentId) }
            } catch (e: ProtocolError) {
                val id = m["agentId"].string ?: "agy"
                set { copy(quotaErrors = quotaErrors + (id to e.toProblem())) }
            }
        }
        "usage_changed" -> set { copy(usageSupported = true, usageVersion = usageVersion + 1) }
        "desk" -> set { copy(deskAttended = m["attended"].bool ?: m["desk"].bool ?: false) }
        "team" -> {
            val before = threadSessionIds(s.teamBoard)
            applyTeamBoard(m["board"])
            if (threadSessionIds(s.teamBoard) != before) scope.launch { refreshSessions() }
        }
        "session_rewound" -> {
            val sid = m["sessionId"].string ?: return
            val st = stores[sid] ?: return
            flushBufferedChunks(sid)
            scope.launch { attach(st) }
        }
        "session_created" -> scope.launch { refreshSessions() }
        "read" -> applyRead(m)
        "sessions" -> {
            listVersion++
            applySessions((m["sessions"].array ?: emptyList()).mapNotNull(AppModel::summary), m["errors"].obj?.keys.orEmpty())
        }
        else -> {}
    }
}

private fun AppModel.handleTurn(m: JsonElement) {
    val sid = m["sessionId"].string ?: return
    flushBufferedChunks(sid)
    val isRunning = m["running"].bool == true
    val isBusy = isRunning || (m["subagents"].int ?: 0) > 0
    val wasBusy = sid in s.running
    val began = turnStarts[sid] ?: stores[sid]?.turnStartedAtMs
    set { copy(running = if (isBusy) running + sid else running - sid) }
    val stopReason = m["stopReason"].string
    if (wasBusy && !isBusy && !sceneActive && s.alertsHere) {
        turnEndedOffScreen(sid, m["agentId"].string, stopReason, began)
    }
    val startedAt = m["startedAt"].long
    if (isBusy) turnStarts[sid] = startedAt ?: turnStarts[sid] ?: Clock.now() else turnStarts.remove(sid)
    hooks.turnChanged(sid, isBusy, stopReason, startedAt)
    stores[sid]?.let { st ->
        st.liveTelemetry.bytesPerToken = LiveTurnTelemetry.bytesPerToken(m["bytesPerToken"])
        if (startedAt != null) st.turnStartedAtMs = startedAt
        else if (isRunning && !st.running) st.turnStartedAtMs = Clock.now()
        if (isRunning && !st.running) st.lastStopReason = null
        st.running = isRunning
        if (!isRunning) st.lastStopReason = stopReason
    }
    set {
        copy(sessions = sessions.map { row ->
            if (row.id != sid) row else {
                var r = row.copy(running = isBusy)
                if (wasBusy && !isBusy) r = r.copy(turnEndedAtMs = m["turnEndedAt"].long ?: Clock.now(), lastStopReason = stopReason)
                r
            }
        })
    }
    if (wasBusy && !isBusy && sceneActive && visibleSessionId == sid) markSeen(sid)
}

private fun agentInfo(a: JsonElement): AgentInfo? {
    val id = a["id"].string ?: return null
    val info = a["info"]
    return AgentInfo(
        id, a["label"].string ?: id, a["state"].string ?: "down", a["error"].string, a["home"].string,
        info["agentInfo"]["title"].string ?: info["agentInfo"]["name"].string,
        info["agentCapabilities"]["promptCapabilities"]["image"].bool ?: false,
        a["steering"].bool ?: false, a["turbo"].bool ?: false, a["btw"].bool ?: false,
        a["orchestrator"].bool, a["undo"].string, a["fork"].bool ?: false,
        a["canUpdate"].bool ?: false, AgentUpdateStatus.parse(a["update"]),
    )
}

private fun AppModel.applyAgent(a: JsonElement?) {
    if (a == null) return
    val info = a["info"]
    set {
        copy(
            agentState = a["state"].string ?: agentState,
            agentError = a["error"].string,
            agentName = if (info != null && !info.isJsonNull) (info["agentInfo"]["title"].string ?: info["agentInfo"]["name"].string) else agentName,
            imageInput = if (info != null && !info.isJsonNull) (info["agentCapabilities"]["promptCapabilities"]["image"].bool ?: false) else imageInput,
        )
    }
}

internal fun parsePending(p: JsonElement): PendingRequest? {
    val key = p["key"].string ?: return null
    val method = p["method"].string ?: return null
    val sub = p["subagent"]
    val subId = sub["sessionId"].string
    return PendingRequest(
        key = key,
        agentId = p["agentId"].string ?: key.substringBefore(':'),
        method = method,
        sessionId = p["sessionId"].string,
        params = p["params"] ?: JsonNull,
        subagent = if (subId != null) SubagentRef(subId, sub["title"].string, sub["description"].string) else null,
        createdAtMs = p["createdAt"].long,
    )
}

internal fun AppModel.addPending(p: JsonElement, notify: Boolean) {
    val req = parsePending(p) ?: return
    set { copy(pending = pending + (req.key to req)) }
    refreshPendingCounts()
    if (notify) {
        set { copy(lastAttention = req) }
        if (req.sessionId != visibleSessionId) hooks.haptic(Haptic.Warning)
        val alerted = !sceneActive && s.alertsHere && hooks.alertRequest(req, s.agentLabel(req.agentId), s.conversationTitle(req.sessionId))
        if (alerted) noticed(req.key)
        hooks.requestArrived(req, alerted)
    }
}

internal fun AppModel.refreshPendingCounts() {
    val next = withPendingCounts(s.sessions)
    if (next != s.sessions) set { copy(sessions = next) }
}

internal fun AppModel.withPendingCounts(list: List<SessionSummary>): List<SessionSummary> =
    list.map { row -> row.copy(pendingCount = s.pending.values.count { it.sessionId == row.id }) }

private fun AppModel.turnEndedOffScreen(sid: String, agent: String?, stopReason: String?, began: Long?) {
    val a = agent ?: stores[sid]?.agent ?: s.sessions.firstOrNull { it.id == sid }?.agent ?: "agy"
    if (!hooks.alertTurnEnd(sid, a, s.agentLabel(a), s.conversationTitle(sid) ?: stores[sid]?.title, stopReason, began)) return
    scope.launch { runCatching { link.call("bridge/noticed", jsonObj("agent" to a, "sessionId" to sid, "turnEnd" to true), 10_000) } }
}

private const val CHUNK_FLUSH_DELAY_MS = 16L

private fun AppModel.scheduleChunkFlush() {
    if (chunkFlushJob?.isActive == true) return
    chunkFlushJob = scope.launch {
        delay(CHUNK_FLUSH_DELAY_MS)
        flushAllBufferedChunks()
    }
}

internal fun AppModel.flushBufferedChunks(sid: String) {
    val batch = bufferedChunks.remove(sid) ?: return
    if (batch.isEmpty()) return
    val st = stores[sid] ?: return
    st.ingestBatch(batch, live = true)
}

internal fun AppModel.flushAllBufferedChunks() {
    chunkFlushJob = null
    if (bufferedChunks.isEmpty()) return
    val snapshot = bufferedChunks.toMap()
    bufferedChunks.clear()
    for ((sid, batch) in snapshot) {
        if (batch.isEmpty()) continue
        val st = stores[sid] ?: continue
        if (st.attaching) {
            bufferedChunks.getOrPut(sid) { mutableListOf() }.addAll(0, batch)
        } else {
            st.ingestBatch(batch, live = true)
        }
    }
}

/** Every conversation in a Team thread ("agent session"). */
private fun threadSessionIds(board: BoardSnapshot?): Set<String> =
    board?.threads.orEmpty().flatMap { t -> t.sessions.map { (agent, sid) -> "$agent $sid" } }.toSet()

/** A board from the bridge, read strictly: one that does not match [BoardSnapshot] is no board, and the problem says why. */
private fun readTeamBoard(j: JsonElement?): Pair<BoardSnapshot?, Problem?> = try {
    decodeProtocol<BoardSnapshot>(j, "team board") to null
} catch (e: ProtocolError) {
    null to e.toProblem()
}

/** A board from the bridge ({op: "team"}, team/board): the Team views draw it, or say why there is none. */
internal fun AppModel.applyTeamBoard(j: JsonElement?) {
    val (board, error) = readTeamBoard(j)
    set { copy(teamSupported = true, teamBoard = board, teamBoardError = error) }
}
