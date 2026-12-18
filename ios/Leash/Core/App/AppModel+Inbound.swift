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
            applyAgent(m["agent"])
            bridgeHome = m["bridge"]?["home"]?.string
            bridgeHostname = m["bridge"]?["hostname"]?.string
            bridgePlatform = m["bridge"]?["platform"]?.string
            agents = (m["agents"]?.array ?? []).compactMap(AppModel.agentInfo)
            for a in m["agents"]?.array ?? [] { if let id = a["id"]?.string { applyQuota(a["quota"], agent: id) } }
            if agents.isEmpty { applyQuota(m["quota"], agent: "agy") }
            pending = [:]
            for p in m["pending"]?.array ?? [] { addPending(p, notify: false) }
            running = Set((m["running"]?.array ?? []).compactMap { $0.string })
            turnStarts = turnStarts.filter { running.contains($0.key) }
            for (sid, s) in stores where !s.attached && !running.contains(sid) { s.running = false }
            teamSupported = m["bridge"]?["team"]?.bool == true
            usageSupported = m["bridge"]?["usage"]?.bool == true
            teamBoard = m["team"]
            deskAttended = m["desk"]?.bool == true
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
            if let id = m["agentId"]?.string, let i = agents.firstIndex(where: { $0.id == id }) {
                agents[i].state = m["state"]?.string ?? agents[i].state
                agents[i].error = m["error"]?.string
                if let info = m["info"], !info.isNull {
                    agents[i].name = info["agentInfo"]?["title"]?.string ?? info["agentInfo"]?["name"]?.string
                    agents[i].imageInput = info["agentCapabilities"]?["promptCapabilities"]?["image"]?.bool ?? false
                }
                agents[i].steering = m["steering"]?.bool ?? false
                agents[i].turbo = m["turbo"]?.bool ?? false
                agents[i].btw = m["btw"]?.bool ?? false
                agents[i].phoneUse = m["phoneUse"]?.bool ?? false
                agents[i].undo = m["undo"]?.string
                agents[i].fork = m["fork"]?.bool ?? false
                if let canUpdate = m["canUpdate"]?.bool { agents[i].canUpdate = canUpdate }
                if m["update"] != nil { agents[i].update = AgentUpdateStatus.parse(m["update"]) }
                if let orch = m["orchestrator"]?.bool { agents[i].orchestrator = orch }
            }
            if m["agentId"]?.string == nil || m["agentId"]?.string == "agy" { applyAgent(m) }
            if agentState == "ready" || m["state"]?.string == "ready" {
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
            guard let sid = m["sessionId"]?.string else { return }
            if let i = sessions.firstIndex(where: { $0.id == sid }), let t = m["title"]?.string, sessions[i].title != t {
                withAnimation(Motion.layout) { sessions[i].title = t }
            }
            if let s = stores[sid], let t = m["title"]?.string { s.title = t }
            if running.contains(sid) { syncKeepRunning() }
        case "read":
            applyRead(m)
        case "desk":
            deskAttended = m["attended"]?.bool == true
        case "team":
            let before = AppModel.threadSessions(teamBoard)
            withAnimation(Motion.layout) { teamBoard = m["board"] }
            TeamAlerts.shared.update()
            // a conversation joined or left a thread: the list marks it
            if AppModel.threadSessions(teamBoard) != before { Task { await refreshSessions() } }
        case "queue":
            if let sid = m["sessionId"]?.string, let s = stores[sid] { s.queued = QueuedMessage.list(m["items"]) }
        case "shell":
            if let sid = m["sessionId"]?.string, let s = stores[sid] { s.shellRunning = m["running"]?.bool == true }
        case "session_flags":
            if let sid = m["sessionId"]?.string, let s = stores[sid] { s.autoApprove = m["autoApprove"]?.bool ?? false }
        case "agent_flags":
            if let id = m["agentId"]?.string, let i = agents.firstIndex(where: { $0.id == id }), let orch = m["orchestrator"]?.bool {
                agents[i].orchestrator = orch
            }
        case "agent_update":
            if let id = m["agentId"]?.string, let i = agents.firstIndex(where: { $0.id == id }) {
                agents[i].update = AgentUpdateStatus.parse(m["update"])
            }
        case "session_locked":
            // opened in Claude Code on the computer: the bridge dropped its copy; Retry reloads once it is closed there
            guard let sid = m["sessionId"]?.string else { return }
            let by = m["lockedBy"]?.string ?? "other"
            if let s = stores[sid], !s.running { s.lockedBy = by; s.attached = false; s.pendingAttach = false }
            if let i = sessions.firstIndex(where: { $0.id == sid }), sessions[i].lockedBy != by {
                withAnimation(Motion.layout) { sessions[i].lockedBy = by }
            }
        case "session_unlocked":
            // closed / finished on the computer: reload the transcript if this conversation is on screen
            guard let sid = m["sessionId"]?.string else { return }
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
            guard let sid = m["sessionId"]?.string, let store = stores[sid] else { return }
            flushBufferedChunks(for: sid)
            Task { await attach(store) }
        case "session_created":
            Task { await refreshSessions() }
        case "sessions":
            // the bridge sends its whole list when it changed (a conversation started on the computer, say)
            listVersion += 1   // an answer still on its way is older than this
            applySessions((m["sessions"]?.array ?? []).compactMap(AppModel.summary),
                          failed: Set((m["errors"]?.object ?? [:]).keys))
        default:
            break
        }
    }

    static func agentInfo(_ a: JSON) -> AgentInfo? {
        guard let id = a["id"]?.string else { return nil }
        let info = a["info"]
        return AgentInfo(id: id, label: a["label"]?.string ?? id, state: a["state"]?.string ?? "down", error: a["error"]?.string,
                         home: a["home"]?.string,
                         name: info?["agentInfo"]?["title"]?.string ?? info?["agentInfo"]?["name"]?.string,
                         imageInput: info?["agentCapabilities"]?["promptCapabilities"]?["image"]?.bool ?? false,
                         steering: a["steering"]?.bool ?? false,
                         turbo: a["turbo"]?.bool ?? false,
                         btw: a["btw"]?.bool ?? false,
                         phoneUse: a["phoneUse"]?.bool ?? false,
                         orchestrator: a["orchestrator"]?.bool,
                         undo: a["undo"]?.string,
                         fork: a["fork"]?.bool ?? false,
                         canUpdate: a["canUpdate"]?.bool ?? false,
                         update: AgentUpdateStatus.parse(a["update"]))
    }

    func applyAgent(_ a: JSON?) {
        guard let a else { return }
        agentState = a["state"]?.string ?? agentState
        agentError = a["error"]?.string
        if let info = a["info"], !info.isNull {
            agentName = info["agentInfo"]?["title"]?.string ?? info["agentInfo"]?["name"]?.string
            imageInput = info["agentCapabilities"]?["promptCapabilities"]?["image"]?.bool ?? false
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
