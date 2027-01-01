package dev.leash.personal.core

import dev.leash.personal.core.protocol.ShellPush
import dev.leash.personal.core.protocol.UsageChangedPush
import dev.leash.personal.core.protocol.AgentFlagsPush
import dev.leash.personal.core.protocol.AgentRequest
import dev.leash.personal.core.protocol.AgentPush
import dev.leash.personal.core.protocol.AgentState
import dev.leash.personal.core.protocol.AgentSummary
import dev.leash.personal.core.protocol.AgentUpdatePush
import dev.leash.personal.core.protocol.BoardSnapshot
import dev.leash.personal.core.protocol.BridgeInfo
import dev.leash.personal.core.protocol.DeskPush
import dev.leash.personal.core.protocol.LinkPathPush
import dev.leash.personal.core.protocol.NoticedParams
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.protocol.ProjectsPush
import dev.leash.personal.core.protocol.ProtocolError
import dev.leash.personal.core.protocol.QueuePush
import dev.leash.personal.core.protocol.QuotaPush
import dev.leash.personal.core.protocol.ResolvedPush
import dev.leash.personal.core.protocol.SessionCreatedPush
import dev.leash.personal.core.protocol.SessionFlagsPush
import dev.leash.personal.core.protocol.SessionInfoPush
import dev.leash.personal.core.protocol.SessionList
import dev.leash.personal.core.protocol.SessionLockedPush
import dev.leash.personal.core.protocol.SessionRead
import dev.leash.personal.core.protocol.SessionRewoundPush
import dev.leash.personal.core.protocol.SessionUnlockedPush
import dev.leash.personal.core.protocol.TurnPush
import dev.leash.personal.core.protocol.UpdatePush
import dev.leash.personal.core.protocol.WorkspaceCancelPush
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import dev.leash.personal.core.protocol.WorkspacesPush
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.toProtocolJson
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive

internal fun AppModel.handleMessage(m: JsonElement) {
    when (m["op"].string) {
        "ready" -> {
            val info = decodeOrReport<BridgeInfo>(m, "ready") ?: run {
                set { copy(agents = emptyList(), agentState = "unknown") }
                return
            }
            val agents = info.agents.map(AgentInfo::of)
            applyAgent(info.agents.firstOrNull { it.id == "agy" } ?: info.agents.firstOrNull())
            var quotas = s.quotas
            var quotaErrors = s.quotaErrors
            for (a in info.agents) a.quota?.let { quotas = quotas + (a.id to it); quotaErrors = quotaErrors - a.id }
            val running = info.running.toSet()
            val pend = LinkedHashMap<String, PendingRequest>()
            for (p in m["pending"].array ?: emptyList()) {
                val r = decodeOrReport<AgentRequest>(p, "request") ?: continue
                pend[r.key] = PendingRequest.of(r, p["params"] ?: JsonNull)
            }
            link.boot = info.bridge.boot
            val teamCap = info.bridge.team
            set {
                copy(
                    bridgeHome = info.bridge.home,
                    bridgeHostname = info.bridge.hostname,
                    bridgePlatform = info.bridge.platform,
                    usageSupported = info.bridge.usage,
                    teamSupported = teamCap,
                    teamBoard = info.team,
                    teamBoardError = null,
                    projectsBoard = info.projects,
                    workspacePeers = info.workspaces ?: emptyList(),
                    deskAttended = info.desk,
                    agents = agents,
                    quotas = quotas,
                    quotaErrors = quotaErrors,
                    pending = pend,
                    running = running,
                )
            }
            settleAgents()
            updateProjectAlerts()
            if (agents.isNotEmpty() && teamCap != s.teamTabs) setTeamTabs(teamCap)
            for ((sid, st) in stores) {
                if (!st.attached && sid !in running) st.running = false
            }
            turnStarts.keys.retainAll(running)
            hooks.requestsReconciled(pend.keys.toSet())
            refreshPendingCounts()
            onBridgeReadyForWorkspace?.invoke()
            scope.launch { refreshSessions() }
            scope.launch { refreshQuota() }
            visitOutbox()
            attachWaiting()
        }
        "agent" -> {
            val push = decodeOrReport<AgentPush>(m, "agent push") ?: return
            val a = push.agent
            set {
                copy(
                    agents = if (agents.any { it.id == a.id }) agents.map { if (it.id == a.id) AgentInfo.of(a) else it } else agents + AgentInfo.of(a),
                    quotas = a.quota?.let { quotas + (a.id to it) } ?: quotas,
                )
            }
            if (a.id == "agy" || s.agents.size == 1) applyAgent(a)
            if (s.agentState == "ready" || a.state == AgentState.Ready) {
                scope.launch { refreshSessions() }
                attachWaiting()
            }
        }
        "update" -> {
            // the streaming hot path: the tree decoder reads the four envelope keys and never visits `update`
            val push = decodeOrReport<UpdatePush>(m, "update push") ?: return
            val sid = push.sessionId
            val st = stores[sid] ?: return
            if (st.epoch != null && push.epoch != st.epoch) {
                flushBufferedChunks(sid)
                scope.launch { attach(st) }
                return
            }
            val seq = push.seq.toInt()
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
            val push = decodeOrReport<ResolvedPush>(m, "resolved push") ?: return
            set { copy(pending = pending - push.key) }
            hooks.requestResolved(push.key)
            refreshPendingCounts()
        }
        "turn" -> handleTurn(m)
        "session_info" -> {
            val push = decodeOrReport<SessionInfoPush>(m, "session_info push") ?: return
            val sid = push.sessionId
            val t = push.title
            if (t != null) {
                set { copy(sessions = sessions.map { if (it.id == sid && it.title != t) it.copy(title = t) else it }) }
                stores[sid]?.title = t
            }
        }
        "queue" -> {
            val push = decodeOrReport<QueuePush>(m, "queue push") ?: return
            for (q in push.items) q.promptId?.let(::handedOver)
            stores[push.sessionId]?.let { st ->
                st.queued = push.items.map(QueuedMessage::of)
                pump(st)
            }
        }
        "shell" -> decodeOrReport<ShellPush>(m, "shell push")?.let { push ->
            stores[push.sessionId]?.shellRunning = push.running
            if (!push.running) turnOver(push.sessionId, null, OutboxItem.Kind.Shell)
        }
        "session_flags" -> {
            val push = decodeOrReport<SessionFlagsPush>(m, "session_flags push") ?: return
            stores[push.sessionId]?.autoApprove = push.autoApprove
        }
        "agent_flags" -> {
            val push = decodeOrReport<AgentFlagsPush>(m, "agent_flags push") ?: return
            set { copy(agents = agents.map { if (it.id == push.agentId) it.copy(orchestrator = push.orchestrator) else it }) }
        }
        "agent_update" -> {
            val push = decodeOrReport<AgentUpdatePush>(m, "agent_update push") ?: return
            set { copy(agents = agents.map { if (it.id == push.agentId) it.copy(update = push.update) else it }) }
        }
        "session_locked" -> {
            val push = decodeOrReport<SessionLockedPush>(m, "session_locked push") ?: return
            val sid = push.sessionId
            val by = push.lockedBy
            outbox.conversationLeft(sid)
            stores[sid]?.let {
                if (!it.running) { it.lockedBy = by; it.attached = false; it.pendingAttach = false }
                outboxMoved(it)
            }
            set { copy(sessions = sessions.map { if (it.id == sid && it.lockedBy != by) it.copy(lockedBy = by) else it }) }
        }
        "session_unlocked" -> {
            val sid = decodeOrReport<SessionUnlockedPush>(m, "session_unlocked push")?.sessionId ?: return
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
        "usage_changed" -> if (decodeOrReport<UsageChangedPush>(m, "usage_changed push") != null) set { copy(usageSupported = true, usageVersion = usageVersion + 1) }
        "desk" -> decodeOrReport<DeskPush>(m, "desk push")?.let { push -> set { copy(deskAttended = push.attended) } }
        "link_path" -> decodeOrReport<LinkPathPush>(m, "link_path push")?.let { push -> set { copy(linkPath = push) } }
        "team" -> {
            val before = threadSessionIds(s.teamBoard)
            applyTeamBoard(m["board"])
            if (threadSessionIds(s.teamBoard) != before) scope.launch { refreshSessions() }
        }
        "projects" -> {
            val push = decodeOrReport<ProjectsPush>(m, "projects push") ?: return
            val prev = s.projectsBoard
            val before = projectSessionIds(prev)
            if (push.board != prev) set { copy(projectsBoard = push.board) }
            if (prev != null) {
                val oldByProject = prev.projects.associateBy { it.id }
                for (proj in push.board.projects) {
                    val oldProj = oldByProject[proj.id] ?: continue
                    val oldIds = oldProj.tasks.mapTo(HashSet()) { it.id }
                    val added = proj.tasks.filter { it.id !in oldIds }.map { it.id }
                    if (added.isNotEmpty()) onLiveBoardTasksAdded?.invoke(proj.id, added, proj)
                }
            }
            updateProjectAlerts()
            // a conversation joined or left a project (or its task moved on to another one): refresh the list so project tags stay current
            if (projectSessionIds(push.board) != before) scope.launch { refreshSessions() }
        }
        "session_rewound" -> {
            val sid = decodeOrReport<SessionRewoundPush>(m, "session_rewound push")?.sessionId ?: return
            val st = stores[sid] ?: return
            flushBufferedChunks(sid)
            scope.launch { attach(st) }
        }
        "session_created" -> if (decodeOrReport<SessionCreatedPush>(m, "session_created push") != null) scope.launch { refreshSessions() }
        "workspaces" -> decodeOrReport<WorkspacesPush>(m, "workspaces push")?.let { push -> set { copy(workspacePeers = push.peers) } }
        "workspace_request" -> decodeOrReport<WorkspaceRequestPush>(m, "workspace_request push")?.let { req -> onWorkspaceRequest?.invoke(req) }
        "workspace_cancel" -> decodeOrReport<WorkspaceCancelPush>(m, "workspace_cancel push")?.let { c -> onWorkspaceCancel?.invoke(c) }
        "read" -> decodeOrReport<SessionRead>(m, "read push")?.let(::applyRead)
        "sessions" -> {
            val list = decodeOrReport<SessionList>(m, "sessions push") ?: return
            listVersion++
            applySessions(list.sessions.map(SessionSummary::of), list.failed.toSet())
        }
        else -> {}
    }
}

/** Conversations that are to be attached again, or for the first time. */
internal fun AppModel.attachWaiting() {
    for (st in stores.values.toList()) if ((st.attached || st.pendingAttach) && s.isReady(st.agent)) scope.launch { attach(st) }
}

private fun AppModel.handleTurn(m: JsonElement) {
    val turn = decodeOrReport<TurnPush>(m, "turn push") ?: return
    val sid = turn.sessionId
    flushBufferedChunks(sid)
    val isRunning = turn.running
    val isBusy = isRunning || turn.subagents > 0
    val wasBusy = sid in s.running
    val began = turnStarts[sid] ?: stores[sid]?.turnStartedAtMs
    set { copy(running = if (isBusy) running + sid else running - sid) }
    val stopReason = turn.stopReason
    if (wasBusy && !isBusy) {
        val userPrompted = sid in userPromptedSessions
        if (stores[sid]?.queued.isNullOrEmpty()) userPromptedSessions.remove(sid)
        if (!sceneActive && s.alertsHere) {
            turnEndedOffScreen(sid, turn.agentId, stopReason, began, userPrompted)
        }
    }
    val startedAt = turn.startedAt
    if (isBusy) turnStarts[sid] = startedAt ?: turnStarts[sid] ?: Clock.now() else turnStarts.remove(sid)
    hooks.turnChanged(sid, isBusy, stopReason, startedAt)
    stores[sid]?.let { st ->
        st.liveTelemetry.bytesPerToken = LiveTurnTelemetry.bytesPerToken(JsonPrimitive(turn.bytesPerToken))
        st.openingTurn = null
        st.turnStamp = if (isRunning) startedAt else null
        if (startedAt != null) st.turnStartedAtMs = startedAt
        else if (isRunning && !st.running) st.turnStartedAtMs = Clock.now()
        if (isRunning && !st.running) st.lastStopReason = null
        st.running = isRunning
        if (!isRunning) st.lastStopReason = stopReason
    }
    if (!isRunning) turnOver(sid, stopReason)
    set {
        copy(sessions = sessions.map { row ->
            if (row.id != sid) row else {
                var r = row.copy(running = isBusy)
                if (wasBusy && !isBusy) r = r.copy(turnEndedAtMs = turn.turnEndedAt ?: Clock.now(), lastStopReason = stopReason)
                r
            }
        })
    }
    if (wasBusy && !isBusy && sceneActive && visibleSessionId == sid) markSeen(sid)
}

/** The single-agent fields (Antigravity's, or the only agent's) that older screens read. */
private fun AppModel.applyAgent(a: AgentSummary?) {
    if (a == null) return
    set { copy(agentState = a.state.string, agentError = a.error, agentName = a.name ?: agentName, imageInput = a.imageInput) }
}

/**
 * A bridge-owned message as its protocol type. One that does not match is not read with defaults: it is dropped and the
 * session list says why (the bridge and the app are out of step).
 */
internal inline fun <reified T> AppModel.decodeOrReport(m: JsonElement, what: String): T? = try {
    decodeProtocol<T>(m, what)
} catch (e: ProtocolError) {
    set { copy(sessionsError = e.toProblem()) }
    null
}

/** A request push, or one of `ready`'s and `bridge/attach`'s `pending`: an [AgentRequest] with the agent's `params` beside it. */
internal fun AppModel.addPending(p: JsonElement, notify: Boolean) {
    val r = decodeOrReport<AgentRequest>(p, "request") ?: return
    val req = PendingRequest.of(r, p["params"] ?: JsonNull)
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

private fun AppModel.turnEndedOffScreen(sid: String, a: String, stopReason: String?, began: Long?, userPrompted: Boolean = false) {
    if (ProjectAlertPolicy.coversTurnEnd(sid, s.projectsBoard, userPrompted)) return
    if (!hooks.alertTurnEnd(sid, a, s.agentLabel(a), s.conversationTitle(sid) ?: stores[sid]?.title, stopReason, began)) return
    noticedTurnEnd(sid, a)
}

private fun AppModel.noticedTurnEnd(sid: String, agent: String) {
    scope.launch { runCatching { link.call("bridge/noticed", NoticedParams(agent = agent, sessionId = sid, turnEnd = true).toProtocolJson(), 10_000) } }
}

internal fun AppModel.updateProjectAlerts() {
    val board = s.projectsBoard ?: return
    val (nextState, diff) = ProjectAlertPolicy.diff(board, isAgentReady = { s.isReady(it) }, state = projectAlertState)
    projectAlertState = nextState
    if (sceneActive || !s.alertsHere) return
    for ((key, item) in diff.toPost) {
        val agent = item.aboutAgent ?: "agy"
        val sid = item.aboutSessionId ?: "project.$key"
        val stopReason = if (item.isFailure) "error" else "end_turn"
        if (hooks.alertTurnEnd(sid, agent, s.agentLabel(agent), item.subtitle, stopReason, null)) {
            item.aboutSessionId?.let { noticedTurnEnd(it, agent) }
        }
    }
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

/** Every conversation of an active project (coordinator and tasks, current and earlier; ios `AppModel.projectSessions`). */
internal fun projectSessionIds(board: ProjectsBoard?): Set<String> = buildSet {
    for (p in board?.projects.orEmpty()) {
        p.coordinator.sessionId?.let { add("${p.agent} $it") }
        for (e in p.coordinator.earlier) add("earlier:${e.agent} ${e.sessionId}")
        for (t in p.tasks) {
            t.sessionId?.let { add("${t.agent} $it") }
            for (e in t.earlier) add("earlier:${e.agent} ${e.sessionId}")
        }
    }
}

/** Whose conversation it is: a thread's, now or before a fresh start. */
internal fun BoardSnapshot.agentOfSession(id: String): String? = (threads + done).firstNotNullOfOrNull { t ->
    t.sessions.entries.firstOrNull { it.value == id }?.key ?: t.retired.firstOrNull { it.sessionId == id }?.agent
}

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
    settleAgents()
}
