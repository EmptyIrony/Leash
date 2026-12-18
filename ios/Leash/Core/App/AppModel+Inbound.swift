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
            deskAttended = info.desk
            // after deskAttended: whether this device alerts depends on it
            TeamAlerts.shared.update()
            #if os(iOS)
            announcePhoneUse()
            #else
            // A Mac often only watches: threads, schedules, turns started on the phone. Asking at the first send (as
            // the iPhone does) could mean never asking, so it asks once it is connected.
            notifier.askPermission()
            #endif
            syncKeepRunning()
            Task { await refreshSessions() }
            Task { await refreshQuota() }
            for s in stores.values where s.attached || s.pendingAttach { Task { await attach(s) } }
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
            guard let sid = m["sessionId"]?.string, let store = stores[sid] else { return }
            if let ep = m["epoch"]?.string, store.epoch != nil, ep != store.epoch {
                flushBufferedChunks(for: sid)
                Task { await attach(store) }   // agent restarted; resync
                return
            }
            let seq = m["seq"]?.int ?? 0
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
            if let k = m["key"]?.string { pending.removeValue(forKey: k); notifier.remove(request: k) }
            refreshPendingCounts()
        case "turn":
            guard let sid = m["sessionId"]?.string else { return }
            flushBufferedChunks(for: sid)
            // `running`: a prompt is in flight; with subagents still working the turn isn't over (the list, the
            // Live Activity and notifications wait for them), though the conversation takes a new message as usual
            let isRunning = m["running"]?.bool == true
            let isBusy = isRunning || (m["subagents"]?.int ?? 0) > 0
            let wasBusy = running.contains(sid)
            let began = turnStarts[sid] ?? stores[sid]?.turnStartedAt
            if isBusy { running.insert(sid) } else { running.remove(sid) }
            if wasBusy && !isBusy && !sceneActive {
                turnEndedOffScreen(sid, agent: m["agentId"]?.string, stopReason: m["stopReason"]?.string, began: began)
            }
            syncKeepRunning()
            let startedAt = m["startedAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
            if isBusy { turnStarts[sid] = startedAt ?? turnStarts[sid] ?? Date() } else { turnStarts[sid] = nil }
            if let s = stores[sid] {
                s.liveTelemetry.bytesPerToken = LiveTurnTelemetry.bytesPerToken(from: m["bytesPerToken"])
                if let ms = m["startedAt"]?.double { s.turnStartedAt = Date(timeIntervalSince1970: ms / 1000) }
                else if isRunning && !s.running { s.turnStartedAt = Date() }
                if isRunning && !s.running { s.lastStopReason = nil }
                s.running = isRunning
                if !isRunning { s.lastStopReason = m["stopReason"]?.string }
            }
            if let i = sessions.firstIndex(where: { $0.id == sid }) {
                var row = sessions[i]
                row.running = isBusy
                // as session/list would say it: the unread dot appears without waiting for the next refresh
                if wasBusy && !isBusy {
                    row.turnEndedAt = m["turnEndedAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
                    row.lastStopReason = m["stopReason"]?.string
                }
                if row != sessions[i] { withAnimation(Motion.layout) { sessions[i] = row } }
            }
            if wasBusy && !isBusy && chatInView && visibleSessionId == sid { markSeen(sid) }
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
        case "team":
            let before = AppModel.threadSessions(teamBoard)
            applyTeamBoard(m["board"])
            TeamAlerts.shared.update()
            // a conversation joined or left a thread: the list marks it
            if AppModel.threadSessions(teamBoard) != before { Task { await refreshSessions() } }
        case "queue":
            if let sid = m["sessionId"]?.string, let s = stores[sid] { s.queued = QueuedMessage.list(m["items"]) }
        case "shell":
            if let sid = m["sessionId"]?.string, let s = stores[sid] { s.shellRunning = m["running"]?.bool == true }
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
            if let s = stores[sid], !s.running { s.lockedBy = by; s.attached = false; s.pendingAttach = false }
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
                if visibleSessionId == sid { Task { await attach(s) } }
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
            usageVersion += 1
        case "session_rewound":
            guard let sid = decodeOrReport(m, as: SessionRewoundPush.self, what: "session_rewound push")?.sessionId,
                  let store = stores[sid] else { return }
            flushBufferedChunks(for: sid)
            Task { await attach(store) }
        case "session_created":
            if decodeOrReport(m, as: SessionCreatedPush.self, what: "session_created push") != nil { Task { await refreshSessions() } }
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

    func addPending(_ p: JSON, notify: Bool) {
        guard let key = p["key"]?.string, let method = p["method"]?.string else { return }
        var req = PendingRequest(key: key, agentId: p["agentId"]?.string ?? String(key.split(separator: ":").first ?? "agy"), method: method, sessionId: p["sessionId"]?.string, params: p["params"] ?? .null)
        req.createdAt = p["createdAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
        if let sub = p["subagent"], let sid = sub["sessionId"]?.string {
            req.subagent = SubagentRef(sessionId: sid, title: sub["title"]?.string, agentType: sub["description"]?.string)
        }
        pending[key] = req
        refreshPendingCounts()
        if notify {
            lastAttention = req
            if req.sessionId != visibleSessionId { Haptics.warning() }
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
