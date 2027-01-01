import Foundation
import SwiftUI

extension AppModel {
    // MARK: inbound
    func handle(_ m: JSON) {
        #if os(iOS)
        // Phone Use: an MCP request for Swipt, which the bridge cannot reach itself (PhoneUse.swift)
        if m["op"]?.string == "phone_request" { relayToSwipt(m); return }
        #endif
        switch m["op"]?.string {
        case "ready":
            guard let info = decodeOrReport(m, as: BridgeInfo.self, what: "ready") else {
                agents = []
                agentState = "unknown"
                return
            }
            link.boot = info.bridge.boot
            tailnet.reachedBridge()
            applyAgent(info.agents.first(where: { $0.id == "agy" }) ?? info.agents.first)
            bridgeHome = info.bridge.home
            bridgeHostname = info.bridge.hostname
            bridgePlatform = info.bridge.platform
            agents = info.agents.map { AgentInfo($0) }
            for a in info.agents { if let q = a.quota { quotas[a.id] = q; quotaErrors[a.id] = nil } }
            pending = [:]
            for p in m["pending"]?.array ?? [] { addPending(p, notify: false) }
            running = Set(info.running)
            turnStarts = turnStarts.filter { running.contains($0.key) }
            for (sid, s) in stores where !s.attached && !running.contains(sid) { s.running = false }
            teamSupported = info.bridge.team
            usageSupported = info.bridge.usage
            teamBoardError = nil
            if info.team != teamBoard { withAnimation(Motion.layout) { teamBoard = info.team } }
            projectsBoardError = nil
            if info.projects != projectsBoard { withAnimation(Motion.layout) { projectsBoard = info.projects } }
            let nextPeers = info.workspaces ?? []
            if nextPeers != workspacePeers { withAnimation(Motion.layout) { workspacePeers = nextPeers } }
            settleAgents()
            deskAttended = info.desk
            // after deskAttended: whether this device alerts depends on it
            TeamAlerts.shared.update()
            ProjectAlerts.shared.update()
            #if os(iOS)
            announcePhoneUse()
            #else
            // A Mac often only watches: threads, schedules, turns started on the phone. Asking at the first send (as
            // the iPhone does) could mean never asking, so it asks once it is connected.
            notifier.askPermission()
            onBridgeReadyForWorkspace?()
            #endif
            syncKeepRunning()
            Task { await refreshSessions() }
            Task { await refreshQuota() }
            for s in stores.values where s.attached || s.pendingAttach { Task { await attach(s) } }
            attachForOutbox()
            trimTranscripts()
        case "agent":
            guard let a = decodeOrReport(m, as: AgentPush.self, what: "agent push")?.agent else { return }
            if let i = agents.firstIndex(where: { $0.id == a.id }) { agents[i] = AgentInfo(a) } else { agents.append(AgentInfo(a)) }
            if let q = a.quota { quotas[a.id] = q; quotaErrors[a.id] = nil }
            if a.id == "agy" || agents.count == 1 { applyAgent(a) }
            if agentState == "ready" || a.state == .ready {
                Task { await refreshSessions() }
                for s in stores.values where (s.attached || s.pendingAttach) && isReady(s.agent) { Task { await attach(s) } }
            }
        case "update":
            // the streaming hot path: the envelope is read off the frame without Codable, the ACP content left as it is
            let push: UpdatePush
            do { push = try UpdatePush(frame: m) } catch {
                sessionsError = error.localizedDescription
                return
            }
            let sid = push.sessionId
            guard let store = stores[sid] else { return }
            if store.epoch != nil, push.epoch != store.epoch {
                flushBufferedChunks(for: sid)
                // agent restarted; resync. One that was left meanwhile does so when it is opened.
                if store.attached || store.attaching || isOnScreen(sid) { Task { await attach(store) } }
                return
            }
            let seq = push.seq
            let upd = m["update"] ?? .null
            if store.attaching {
                // Hold live updates arriving while bridge/attach is in flight so catch-up events apply first.
                bufferedChunks[sid, default: []].append((seq, upd))
                return
            }
            let kind = upd["sessionUpdate"]?.string
            if kind == "agent_message_chunk" || kind == "agent_thought_chunk" {
                bufferedChunks[sid, default: []].append((seq, upd))
                scheduleChunkFlush()
            } else {
                flushBufferedChunks(for: sid)
                store.ingest(seq: seq, update: upd, live: true)
            }
            return
        case "request":
            addPending(m, notify: true)
        case "resolved":
            guard let push = decodeOrReport(m.without(["result"]), as: ResolvedPush.self, what: "resolved push") else { return }
            pending.removeValue(forKey: push.key)
            notifier.remove(request: push.key)
            refreshPendingCounts()
            trimTranscripts()
        case "turn":
            guard let turn = decodeOrReport(m, as: TurnPush.self, what: "turn push") else { return }
            let sid = turn.sessionId
            flushBufferedChunks(for: sid)
            // `running`: a prompt is in flight; with subagents still working the turn isn't over (the list, the
            // Live Activity and notifications wait for them), though the conversation takes a new message as usual
            let isRunning = turn.running
            let isBusy = isRunning || turn.subagents > 0
            let wasBusy = running.contains(sid)
            let began = turnStarts[sid] ?? stores[sid]?.turnStartedAt
            if isBusy { running.insert(sid) } else { running.remove(sid) }
            if wasBusy && !isBusy {
                let userPrompted = userPromptedSessions.contains(sid)
                if stores[sid]?.queued.isEmpty ?? true { userPromptedSessions.remove(sid) }
                if !sceneActive {
                    turnEndedOffScreen(sid, agent: turn.agentId, stopReason: turn.stopReason, began: began, userPrompted: userPrompted)
                }
            }
            syncKeepRunning()
            let startedAt = turn.startedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
            if isBusy { turnStarts[sid] = startedAt ?? turnStarts[sid] ?? Date() } else { turnStarts[sid] = nil }
            if let s = stores[sid] {
                s.liveTelemetry.bytesPerToken = LiveTurnTelemetry.bytesPerToken(from: .number(turn.bytesPerToken))
                s.turnStamp = turn.startedAt
                if let startedAt { s.turnStartedAt = startedAt }
                else if isRunning && !s.running { s.turnStartedAt = Date() }
                if isRunning && !s.running { s.lastStopReason = nil }
                s.running = isRunning
                if !isRunning { s.lastStopReason = turn.stopReason }
            }
            if !isRunning { turnEnded(sid, stopReason: turn.stopReason) }
            if let i = sessions.firstIndex(where: { $0.id == sid }) {
                var row = sessions[i]
                row.running = isBusy
                // as session/list would say it: the unread dot appears without waiting for the next refresh
                if wasBusy && !isBusy {
                    row.turnEndedAt = turn.turnEndedAt.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
                    row.lastStopReason = turn.stopReason
                }
                if row != sessions[i] { withAnimation(Motion.layout) { sessions[i] = row } }
            }
            if wasBusy && !isBusy && chatInView && isOnScreen(sid) { markSeen(sid) }
            if !isBusy { trimTranscripts() }
        case "session_info":
            guard let push = decodeOrReport(m, as: SessionInfoPush.self, what: "session_info push") else { return }
            let sid = push.sessionId
            if let i = sessions.firstIndex(where: { $0.id == sid }), let t = push.title, sessions[i].title != t {
                withAnimation(Motion.layout) { sessions[i].title = t }
            }
            if let s = stores[sid], let t = push.title { s.title = t }
            if running.contains(sid) { syncKeepRunning() }
        case "read":
            if let r = decodeOrReport(m, as: SessionRead.self, what: "read push") { applyRead(r) }
        case "desk":
            if let push = decodeOrReport(m, as: DeskPush.self, what: "desk push") { deskAttended = push.attended }
        case "link_path":
            if let push = decodeOrReport(m, as: LinkPathPush.self, what: "link_path push") { linkPath = push }
        case "team":
            let before = AppModel.threadSessions(teamBoard)
            applyTeamBoard(m["board"])
            TeamAlerts.shared.update()
            // a conversation joined or left a thread: the list marks it
            if AppModel.threadSessions(teamBoard) != before { Task { await refreshSessions() } }
        case "projects":
            let before = AppModel.projectSessions(projectsBoard)
            applyProjectsBoard(m["board"], live: true)
            ProjectAlerts.shared.update()
            // a conversation joined a project (or its task moved on to another one): the list marks it
            if AppModel.projectSessions(projectsBoard) != before { Task { await refreshSessions() } }
        case "queue":
            guard let push = decodeOrReport(m, as: QueuePush.self, what: "queue push") else { return }
            if let s = stores[push.sessionId] {
                s.queued = push.items.map { QueuedMessage($0) }
                for q in s.queued { if let id = q.promptId { handedOver(id) } }
                pump(s)
            }
        case "prompt_cache":
            guard let push = decodeOrReport(m, as: PromptCachePush.self, what: "prompt_cache push") else { return }
            stores[push.sessionId]?.promptCache = push.cache
        case "shell":
            guard let push = decodeOrReport(m, as: ShellPush.self, what: "shell push") else { return }
            stores[push.sessionId]?.shellRunning = push.running
            if !push.running {
                turnEnded(push.sessionId, stopReason: nil, kind: .shell)
                trimTranscripts()
            }
        case "session_flags":
            guard let push = decodeOrReport(m, as: SessionFlagsPush.self, what: "session_flags push") else { return }
            if let s = stores[push.sessionId] { s.autoApprove = push.autoApprove }
        case "agent_flags":
            guard let push = decodeOrReport(m, as: AgentFlagsPush.self, what: "agent_flags push") else { return }
            if let i = agents.firstIndex(where: { $0.id == push.agentId }) { agents[i].orchestrator = push.orchestrator }
        case "agent_update":
            guard let push = decodeOrReport(m, as: AgentUpdatePush.self, what: "agent_update push") else { return }
            if let i = agents.firstIndex(where: { $0.id == push.agentId }) { agents[i].update = push.update }
        case "session_locked":
            // opened in Claude Code on the computer: the bridge dropped its copy; Retry reloads once it is closed there
            guard let push = decodeOrReport(m, as: SessionLockedPush.self, what: "session_locked push") else { return }
            let sid = push.sessionId
            let by = push.lockedBy
            outbox.conversationLeft(sid)
            if let s = stores[sid], !s.running { s.lockedBy = by; s.attached = false; s.pendingAttach = false }
            if let s = stores[sid] { refreshOutgoing(s) }
            if let i = sessions.firstIndex(where: { $0.id == sid }), sessions[i].lockedBy != by {
                withAnimation(Motion.layout) { sessions[i].lockedBy = by }
            }
        case "session_unlocked":
            // closed / finished on the computer: reload the transcript if this conversation is on screen
            guard let sid = decodeOrReport(m, as: SessionUnlockedPush.self, what: "session_unlocked push")?.sessionId else { return }
            if let i = sessions.firstIndex(where: { $0.id == sid }), sessions[i].lockedBy != nil {
                withAnimation(Motion.layout) { sessions[i].lockedBy = nil }
            }
            if let s = stores[sid], s.lockedBy != nil {
                s.lockedBy = nil
                if isOnScreen(sid) { Task { await attach(s) } }
            }
        case "quota":
            do {
                let push = try m.decoded(as: QuotaPush.self, what: "quota push")
                quotas[push.agentId] = push.quota
                quotaErrors[push.agentId] = nil
            } catch {
                quotaErrors[m["agentId"]?.string ?? "agy"] = error.localizedDescription
            }
        case "usage_changed":
            if decodeOrReport(m, as: UsageChangedPush.self, what: "usage_changed push") != nil { usageVersion += 1 }
        case "session_rewound":
            guard let sid = decodeOrReport(m, as: SessionRewoundPush.self, what: "session_rewound push")?.sessionId,
                  let store = stores[sid] else { return }
            flushBufferedChunks(for: sid)
            // every device hears of it; here it only matters to a conversation that is open. Another one has the epoch from
            // before, so the bridge sends it whole when it is opened.
            if store.attached || store.attaching || isOnScreen(sid) { Task { await attach(store) } }
        case "session_created":
            if decodeOrReport(m, as: SessionCreatedPush.self, what: "session_created push") != nil { Task { await refreshSessions() } }
        case "workspaces":
            if let push = decodeOrReport(m, as: WorkspacesPush.self, what: "workspaces push"), push.peers != workspacePeers {
                withAnimation(Motion.layout) { workspacePeers = push.peers }
            }
        case "workspace_request":
            if let req = decodeOrReport(m, as: WorkspaceRequestPush.self, what: "workspace_request push") {
                onWorkspaceRequest?(req)
            }
        case "workspace_cancel":
            if let cancel = decodeOrReport(m, as: WorkspaceCancelPush.self, what: "workspace_cancel push") {
                onWorkspaceCancel?(cancel)
            }
        case "sessions":
            // the bridge sends its whole list when it changed (a conversation started on the computer, say)
            guard let list = decodeOrReport(m, as: SessionList.self, what: "sessions push") else { return }
            listVersion += 1   // an answer still on its way is older than this
            applySessions(list.sessions.map { SessionSummary($0) }, failed: Set(list.failed))
        default:
            break
        }
    }

    /// The single-agent fields (Antigravity's, or the only agent's) that older screens read.
    func applyAgent(_ a: AgentSummary?) {
        guard let a else { return }
        agentState = a.state.rawValue
        agentError = a.error
        agentName = a.name ?? agentName
        imageInput = a.imageInput
    }

    /// A bridge-owned message as its protocol type. One that does not match is not read with defaults: it is dropped
    /// and the session list says why (the bridge and the app are out of step).
    func decodeOrReport<T: Decodable>(_ m: JSON, as type: T.Type, what: String) -> T? {
        do { return try m.decoded(as: type, what: what) } catch {
            sessionsError = error.localizedDescription
            return nil
        }
    }

    /// A request push, or one of `ready`'s and `bridge/attach`'s `pending`: an `AgentRequest` with the agent's `params`
    /// (loose ACP JSON) beside it.
    func addPending(_ p: JSON, notify: Bool) {
        guard let r = decodeOrReport(p.without(["params"]), as: AgentRequest.self, what: "request") else { return }
        let req = PendingRequest(r, params: p["params"] ?? .null)
        let key = req.key
        pending[key] = req
        refreshPendingCounts()
        if notify {
            lastAttention = req
            if sceneActive && !isOnScreen(req.sessionId) { Haptics.warning() }
            // off screen Leash alerts itself (and Bark stays quiet), on the one device that should: alertsHere
            let alerted = !sceneActive && alertsHere && notifier.request(req, label: agentLabel(req.agentId), conversation: conversationTitle(req.sessionId))
            if alerted { noticed(key: key) }
        }
    }

    /// Rows move between "Needs you" and their folder as counts change.
    func refreshPendingCounts() {
        let next = withPendingCounts(sessions)
        guard next != sessions else { return }
        #if os(macOS)
        // NSOutlineView leaves departing rows stuck on top of incoming rows when animated at the cap=5 boundary.
        sessions = next
        #else
        withAnimation(Motion.layout) { sessions = next }
        #endif
    }

    func withPendingCounts(_ list: [SessionSummary]) -> [SessionSummary] {
        var counts: [String: Int] = [:]
        counts.reserveCapacity(pending.count)
        for req in pending.values {
            if let sid = req.sessionId { counts[sid, default: 0] += 1 }
        }
        var out = list
        for i in out.indices {
            out[i].pendingCount = counts[out[i].id] ?? 0
        }
        return out
    }

    private func scheduleChunkFlush() {
        guard !chunkFlushScheduled else { return }
        chunkFlushScheduled = true
        #if os(iOS)
        let delayMs = IOSPowerPolicy.shared.streamFlushIntervalMs
        #else
        let delayMs = 8
        #endif
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
            self?.flushAllBufferedChunks()
        }
    }

    func flushBufferedChunks(for sid: String) {
        guard let batch = bufferedChunks.removeValue(forKey: sid), !batch.isEmpty, let store = stores[sid] else { return }
        store.ingestBatch(batch, live: true)
    }

    func flushAllBufferedChunks() {
        chunkFlushScheduled = false
        guard !bufferedChunks.isEmpty else { return }
        let batches = bufferedChunks
        bufferedChunks.removeAll(keepingCapacity: true)
        for (sid, batch) in batches {
            guard let store = stores[sid], !batch.isEmpty else { continue }
            if store.attaching {
                bufferedChunks[sid, default: []].insert(contentsOf: batch, at: 0)
            } else {
                store.ingestBatch(batch, live: true)
            }
        }
    }

    func pendingFor(_ sessionId: String) -> [PendingRequest] {
        pending.values.filter { $0.sessionId == sessionId }.sorted { $0.key < $1.key }
    }
}
