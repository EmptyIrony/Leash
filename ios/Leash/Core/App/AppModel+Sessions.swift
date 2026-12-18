import Foundation
import SwiftUI

extension AppModel {
    // MARK: sessions
    func refreshSessions() async {
        guard agentReady else { return }
        sessionsLoading = true
        defer { sessionsLoading = false }
        listVersion += 1
        let version = listVersion
        do {
            var all: [SessionSummary] = []
            var failed = Set<String>()
            var cursor: String? = nil
            var pages = 0
            repeat {
                var params: [String: JSON] = [:]
                if let cursor { params["cursor"] = .string(cursor) }
                let r = try await link.call("session/list", .object(params))
                all += (r["sessions"]?.array ?? []).compactMap(AppModel.summary)
                failed.formUnion((r["_leash"]?["errors"]?.object ?? [:]).keys)
                cursor = r["nextCursor"]?.string
                pages += 1
            } while cursor != nil && pages < 10
            // a newer one was asked for or pushed meanwhile: this answer would take its rows away again
            if version == listVersion { applySessions(all, failed: failed) }
        } catch {
            if version == listVersion { sessionsError = error.localizedDescription }
        }
    }

    /// The bridge's whole list, asked for or pushed. Agents in `failed` could not be asked this time: their rows stay.
    func applySessions(_ all: [SessionSummary], failed: Set<String>) {
        let ids = Set(all.map(\.id))
        let kept = sessions.filter { failed.contains($0.agent) && !ids.contains($0.id) }
        var next = (all + kept).sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        for i in next.indices where running.contains(next[i].id) { next[i].running = true }
        next = withPendingCounts(next)
        // the first load just appears; on iOS later ones move rows to their new places (macOS NSOutlineView overlaps rows under SwiftUI spring diffs)
        #if os(macOS)
        if next != sessions { sessions = next }
        #else
        if sessions.isEmpty { sessions = next } else if next != sessions { withAnimation(Motion.layout) { sessions = next } }
        #endif
        sessionsError = nil
        // the chat on screen was opened before the list knew its turn had ended (back from the background, a launch):
        // it was read all the same. A hand-made unread mark stays.
        if chatInView, openRequest == nil, let sid = visibleSessionId,
           let row = sessions.first(where: { $0.id == sid }), !row.markedUnread, isUnread(row) { markSeen(sid) }
    }

    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static let isoNoFrac = ISO8601DateFormatter()

    static func summary(_ j: JSON) -> SessionSummary? {
        guard let id = j["sessionId"]?.string else { return nil }
        let d = j["updatedAt"]?.string.flatMap { iso.date(from: $0) ?? isoNoFrac.date(from: $0) }
        return SessionSummary(id: id, agent: j["_leash"]?["agent"]?.string ?? "agy", cwd: j["cwd"]?.string ?? "", title: j["title"]?.string, updatedAt: d,
                              running: j["_leash"]?["running"]?.bool == true || (j["_leash"]?["subagents"]?.int ?? 0) > 0,
                              pendingCount: j["_leash"]?["pending"]?.int ?? 0,
                              lockedBy: j["_leash"]?["lockedBy"]?.string,
                              lastStopReason: j["_leash"]?["stopReason"]?.string,
                              turnEndedAt: j["_leash"]?["turnEndedAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) },
                              seenAt: j["_leash"]?["seenAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) },
                              markedUnread: j["_leash"]?["markedUnread"]?.bool == true,
                              threadId: j["_leash"]?["thread"]?["id"]?.string,
                              thread: j["_leash"]?["thread"]?["title"]?.string)
    }

    /// Every conversation in a Team thread ("agent session").
    static func threadSessions(_ board: BoardSnapshot?) -> Set<String> {
        var out = Set<String>()
        for t in board?.threads ?? [] {
            for (agent, sid) in t.sessions { out.insert(agent + " " + sid) }
        }
        return out
    }

    /// A Team call (team/board, team/handOver, …) with its params (BridgeProtocol.swift's Team*Params); the board that
    /// follows comes as {op: "team"}.
    func teamCall(_ method: String, _ params: JSON) async throws -> JSON {
        try await link.call(method, params)
    }

    /// A board from the bridge (`ready`'s team, {op: "team"}, team/board), read strictly: one that does not match
    /// BoardSnapshot empties the board and says why (TeamModel.boardError) instead of drawing part of it.
    func applyTeamBoard(_ j: JSON?) {
        do {
            let board = try j.decodedIfPresent(as: BoardSnapshot.self, what: "team board")
            teamBoardError = nil
            if board != teamBoard { withAnimation(Motion.layout) { teamBoard = board } }
        } catch {
            teamBoard = nil
            teamBoardError = error.localizedDescription
        }
    }

    /// Asks the bridge for its board now (pull to refresh on the iPhone's Team tab).
    func refreshTeamBoard() async {
        guard teamSupported, isConnected, let b = try? await teamCall("team/board", .object([:])) else { return }
        applyTeamBoard(b)
        TeamAlerts.shared.update()
    }

    /// Keeps `text` as the conversation's draft; blank text removes it.
    func setDraft(_ text: String, for sessionId: String) {
        let next: String? = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        if drafts[sessionId] != next { drafts[sessionId] = next }
    }

    /// A turn the bridge ran here ended after the conversation was last read on any device, or it was marked unread.
    /// Both times are the bridge's clock.
    func isUnread(_ s: SessionSummary) -> Bool {
        if s.markedUnread { return true }
        guard !s.running, let end = s.turnEndedAt else { return false }
        return end > (s.seenAt ?? .distantPast)
    }

    /// The conversation is on screen (or the user marked it read): read on every device. Shown at once here; the
    /// bridge stamps the time and tells the others ({op: "read"}).
    func markSeen(_ sessionId: String) {
        guard let i = sessions.firstIndex(where: { $0.id == sessionId }), isUnread(sessions[i]) else { return }
        var row = sessions[i]
        row.markedUnread = false
        if let end = row.turnEndedAt { row.seenAt = max(row.seenAt ?? end, end) }
        sessions[i] = row
        sendRead(sessionId, unread: false)
    }

    func setUnread(_ sessionId: String, _ unread: Bool) {
        guard unread else { markSeen(sessionId); return }
        if let i = sessions.firstIndex(where: { $0.id == sessionId }) { sessions[i].markedUnread = true }
        sendRead(sessionId, unread: true)
    }

    private func sendRead(_ sessionId: String, unread: Bool) {
        Task { _ = try? await link.call("bridge/read", ["sessionId": .string(sessionId), "unread": .bool(unread)], timeout: 10) }
    }

    /// Another device (or this one, echoed) read a conversation or marked it unread.
    func applyRead(_ m: JSON) {
        guard let sid = m["sessionId"]?.string, let i = sessions.firstIndex(where: { $0.id == sid }) else { return }
        var row = sessions[i]
        row.seenAt = m["seenAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
        row.markedUnread = m["markedUnread"]?.bool == true
        if row != sessions[i] { withAnimation(Motion.quick) { sessions[i] = row } }
    }

    /// The store for a conversation only if one exists (no side effects).
    func existingStore(_ id: String) -> ChatStore? { stores[id] }

    func store(for id: String) -> ChatStore {
        if let s = stores[id] {
            if !s.attached && !running.contains(id) { s.running = false }
            return s
        }
        let s = ChatStore(sessionId: id)
        if let sum = sessions.first(where: { $0.id == id }) { s.cwd = sum.cwd; s.title = sum.title; s.agent = sum.agent }
        else if let p = pending.values.first(where: { $0.sessionId == id }) { s.agent = p.agentId }
        s.running = running.contains(id)
        stores[id] = s
        return s
    }

    /// Applies the events and seq watermark from a `bridge/attach` response.
    /// For incremental catch-up (`reset == false`), missed events are ingested BEFORE flushing any live buffered
    /// chunks that arrived mid-RPC, and `lastSeq` never regresses behind a higher live seq.
    func applyAttachPayload(_ r: JSON, to s: ChatStore) {
        let events = r["events"]?.array ?? []
        let isReset = r["reset"]?.bool == true
        // a replay or catch-up lands in one frame: implicit animations (live step list, rows) stay out of it
        var replay = Transaction()
        replay.disablesAnimations = true
        withTransaction(replay) {
            if isReset {
                bufferedChunks.removeValue(forKey: s.sessionId)
                s.reset(events: events)
                s.hasMoreHistory = r["hasMore"]?.bool ?? false
                s.oldestHistoryCursor = r["oldestCursor"]?.int
                s.loadingMoreHistory = false
            } else {
                for e in events { s.ingest(seq: e["seq"]?.int ?? 0, update: e["update"] ?? .null) }   // catch-up: not live
                flushBufferedChunks(for: s.sessionId)
            }
        }
        s.epoch = r["epoch"]?.string
        if let seq = r["lastSeq"]?.int {
            s.lastSeq = isReset ? seq : max(s.lastSeq, seq)
        }
    }

    func attach(_ s: ChatStore) async {
        guard isReady(s.agent) else { s.pendingAttach = true; return }
        if s.attaching { s.reattachNeeded = true; return }
        s.attaching = true
        s.loading = s.entries.isEmpty
        s.loadError = nil   // Try Again shows progress, not the old failure
        defer {
            s.loading = false
            s.attaching = false
            if s.attached { flushBufferedChunks(for: s.sessionId) }
            if s.reattachNeeded { s.reattachNeeded = false; Task { await attach(s) } }
        }
        // only a bubble that existed before this request can be judged by its result (a send during a re-attach can't)
        let echoAtStart = s.pendingEcho?.id
        let wasRunning = s.running
        let prevEpoch = s.epoch
        do {
            flushBufferedChunks(for: s.sessionId)
            var params: [String: JSON] = ["sessionId": .string(s.sessionId), "sinceSeq": JSON(s.lastSeq), "agent": .string(s.agent), "paged": .bool(true)]
            if let e = s.epoch { params["epoch"] = .string(e) }
            if let c = s.cwd { params["cwd"] = .string(c) }
            let r = try await link.call("bridge/attach", .object(params), timeout: 120)
            applyAttachPayload(r, to: s)
            s.cwd = r["cwd"]?.string ?? s.cwd
            if let t = r["title"]?.string { s.title = t }
            s.running = r["running"]?.bool ?? false
            if !s.running {
                if let reason = r["lastStopReason"]?.string {
                    s.lastStopReason = reason
                } else if wasRunning, let prevEpoch, prevEpoch != s.epoch {
                    // The bridge restarted while this turn was running (and lost in-memory state, e.g. SIGKILL).
                    s.lastStopReason = "agent_exited"
                }
            }
            if let ms = r["turnStartedAt"]?.double { s.turnStartedAt = Date(timeIntervalSince1970: ms / 1000) }
            s.liveTelemetry.bytesPerToken = LiveTurnTelemetry.bytesPerToken(from: r["bytesPerToken"])
            // only a real change touches the shared set: the sidebar reads it and redraws on any write
            let busy = s.running || (r["subagents"]?.int ?? 0) > 0
            if busy != running.contains(s.sessionId) { if busy { running.insert(s.sessionId) } else { running.remove(s.sessionId) } }
            s.setConfigOptions(r["configOptions"])
            s.setModes(r["modes"])
            s.setCommands(r["availableCommands"])
            s.autoApprove = r["autoApprove"]?.bool ?? false
            notePhoneUse(s.sessionId, r["phoneUse"]?.bool ?? false)
            syncKeepRunning()
            s.queued = QueuedMessage.list(r["queue"])
            for p in r["pending"]?.array ?? [] { addPending(p, notify: false) }
            s.attached = true
            s.pendingAttach = false
            s.lockedBy = nil
            attachCount += 1
            // idle and the catch-up held no echo of it: the prompt never reached the bridge (connection dropped)
            if !s.running, let echoAtStart, s.pendingEcho?.id == echoAtStart { withAnimation(Motion.layout) { s.pendingEcho = nil } }
        } catch let e as BridgeError where e.code == BridgeError.lockedElsewhere {
            s.lockedBy = e.holder ?? "other"
            s.attached = false
            s.pendingAttach = false
            if let echoAtStart, s.pendingEcho?.id == echoAtStart { withAnimation(Motion.layout) { s.pendingEcho = nil } }
        } catch {
            s.loadError = error.localizedDescription
        }
        if let i = sessions.firstIndex(where: { $0.id == s.sessionId }), sessions[i].lockedBy != s.lockedBy {
            withAnimation(Motion.layout) { sessions[i].lockedBy = s.lockedBy }
        }
    }

    /// Loads the next older compacted history segment above the current transcript via `bridge/history`.
    func loadMoreHistory(_ s: ChatStore) async {
        guard s.attached, s.hasMoreHistory, !s.loadingMoreHistory, let cursor = s.oldestHistoryCursor else { return }
        let epochAtStart = s.epoch
        s.loadingMoreHistory = true
        defer { s.loadingMoreHistory = false }
        var params: [String: JSON] = [
            "sessionId": .string(s.sessionId),
            "agent": .string(s.agent),
            "before": JSON(cursor),
        ]
        if let e = epochAtStart { params["epoch"] = .string(e) }
        do {
            let r = try await link.call("bridge/history", .object(params), timeout: 60)
            guard s.epoch == epochAtStart else { return }
            let events = r["events"]?.array ?? []
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                s.prependHistory(events: events)
                s.hasMoreHistory = r["hasMore"]?.bool ?? false
                s.oldestHistoryCursor = r["oldestCursor"]?.int
            }
        } catch let e as BridgeError where e.code == -32024 {
            if s.epoch == epochAtStart {
                await attach(s)
            }
        } catch {
            // Keep hasMoreHistory intact so scrolling up again or tapping retries cleanly.
        }
    }

    /// A view showing `s` appeared: it stays attached (live updates) and counts as on screen while any such view is.
    func watch(_ s: ChatStore) {
        watchers[s.sessionId, default: 0] += 1
        visibleSessionId = s.sessionId
        if chatInView { markSeen(s.sessionId) }   // otherwise when the app comes forward (scenePhaseChanged)
    }

    /// The last view of `s` going away detaches it. A push from the chat to a subagent (or back) disappears one view
    /// as the other appears, in either order: the short wait lets the next one claim the conversation first.
    func unwatch(_ s: ChatStore) {
        let n = max(0, (watchers[s.sessionId] ?? 1) - 1)
        watchers[s.sessionId] = n
        guard n == 0 else { return }
        if chatInView { markSeen(s.sessionId) }   // a turn that ended while it was open was seen
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard (watchers[s.sessionId] ?? 0) == 0 else { return }
            if visibleSessionId == s.sessionId { visibleSessionId = nil }
            detach(s)
        }
    }

    func detach(_ s: ChatStore) {
        // keep the store cached (cheap) but stop live updates for sessions we left
        s.attached = false
        s.pendingAttach = false
        Task { _ = try? await link.call("bridge/detach", ["sessionId": .string(s.sessionId), "agent": .string(s.agent)]) }
    }

    /// `phoneUse`: the agent of this conversation can operate this iPhone (PhoneUse.swift); decided here, for good.
    func newSession(cwd: String, agent: String = "agy", phoneUse: Bool = false) async throws -> String {
        var params: [String: JSON] = ["cwd": .string(cwd), "agent": .string(agent)]
        if phoneUse { params["phoneUse"] = .bool(true) }
        let r = try await link.call("session/new", .object(params), timeout: 120)
        guard let id = r["sessionId"]?.string else { throw BridgeError(code: -3, message: "agent returned no session id") }
        if r["phoneUse"]?.bool == true { notePhoneUse(id, true) }
        let s = store(for: id)
        s.cwd = cwd
        s.agent = agent
        s.epoch = r["epoch"]?.string
        s.lastSeq = r["lastSeq"]?.int ?? 0
        s.setConfigOptions(r["configOptions"])
        s.setModes(r["modes"])
        s.attached = true
        // a list that arrived meanwhile may have it already
        if !sessions.contains(where: { $0.id == id }) {
            withAnimation(Motion.layout) {
                sessions.insert(SessionSummary(id: id, agent: agent, cwd: cwd, title: nil, updatedAt: Date(), running: false, pendingCount: 0), at: 0)
            }
        }
        return id
    }
}
