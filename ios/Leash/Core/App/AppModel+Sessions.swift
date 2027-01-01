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
            // the bridge merges every agent's list into one answer (it never pages)
            let list = try await link.call("session/list", .object([:])).decoded(as: SessionList.self, what: "session list")
            // a newer one was asked for or pushed meanwhile: this answer would take its rows away again
            if version == listVersion { applySessions(list.sessions.map { SessionSummary($0) }, failed: Set(list.failed)) }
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
        settleAgents()
        for r in next {
            guard let s = stores[r.id] else { continue }
            if s.cwd == nil || (r.isLocalWorkspace && s.cwd != r.cwd), !r.cwd.isEmpty { s.cwd = r.cwd }
            if (s.title?.isEmpty ?? true), let t = r.title, !t.isEmpty { s.title = t }
        }
        // the chat on screen was opened before the list knew its turn had ended (back from the background, a launch):
        // it was read all the same. A hand-made unread mark stays.
        if chatInView, openRequest == nil {
            for row in sessions where isOnScreen(row.id) && !row.markedUnread && isUnread(row) { markSeen(row.id) }
        }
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
        // an approval is never made late: when the connection takes it, the user decides again
        if ["team/board", "team/approve", "team/decline"].contains(method) { return try await link.call(method, params) }
        return try await link.callOnce(method, params)
    }

    /// A board from the bridge (`ready`'s team, {op: "team"}, team/board), read strictly: one that does not match
    /// BoardSnapshot empties the board and says why (TeamModel.boardError) instead of drawing part of it.
    func applyTeamBoard(_ j: JSON?) {
        do {
            let board = try j.decodedIfPresent(as: BoardSnapshot.self, what: "team board")
            teamBoardError = nil
            if board != teamBoard { withAnimation(Motion.layout) { teamBoard = board } }
            settleAgents()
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
        let next: String? = ComposerLogic.hasText(text) ? text : nil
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
        Task { _ = try? await link.call("bridge/read", JSON(encoding: ReadParams(sessionId: sessionId, unread: unread)), timeout: 10) }
    }

    /// Another device (or this one, echoed) read a conversation or marked it unread.
    func applyRead(_ r: SessionRead) {
        guard let i = sessions.firstIndex(where: { $0.id == r.sessionId }) else { return }
        var row = sessions[i]
        row.seenAt = r.seenAt.map { Date(timeIntervalSince1970: $0 / 1000) }
        row.markedUnread = r.markedUnread
        if row != sessions[i] { withAnimation(Motion.quick) { sessions[i] = row } }
    }

    /// Whose conversation it is, by what the bridge has said so far. The list alone does not do: it comes after the boards,
    /// and leaves out a conversation closed without a message (a new project's coordinator).
    func knownAgent(of id: String) -> String? {
        sessions.first(where: { $0.id == id })?.agent
            ?? projectsBoard?.agent(ofSession: id)
            ?? teamBoard?.agent(ofSession: id)
            ?? pending.values.first(where: { $0.sessionId == id })?.agentId
    }

    /// Stores made before the bridge had said whose they are take their agent now (a conversation never changes it); the
    /// transcript stays. One that waited for the wrong agent, or asked it in vain, attaches again.
    func settleAgents() {
        for (id, s) in stores {
            guard let agent = knownAgent(of: id), agent != s.agent else { continue }
            s.agent = agent
            if s.attaching { s.reattachNeeded = true }
            else if s.pendingAttach || (s.loadError != nil && isOnScreen(id)) { Task { await attach(s) } }
        }
    }

    /// The store for a conversation only if one exists (no side effects).
    func existingStore(_ id: String) -> ChatStore? { stores[id] }

    func store(for id: String) -> ChatStore {
        if let s = stores[id] {
            if !s.attached && !running.contains(id) { s.running = false }
            return s
        }
        let s = ChatStore(sessionId: id)
        if let sum = sessions.first(where: { $0.id == id }) { s.cwd = sum.cwd; s.title = sum.title }
        if let agent = knownAgent(of: id) { s.agent = agent }
        s.running = running.contains(id)
        s.onPromptSeen = { [weak self, weak s] id in if let s { self?.promptSeen(id, s) } }
        stores[id] = s
        refreshOutgoing(s)
        return s
    }

    /// Applies the events and seq watermark from a `bridge/attach` response.
    /// For incremental catch-up (`reset == false`), missed events are ingested BEFORE flushing any live buffered
    /// chunks that arrived mid-RPC, and `lastSeq` never regresses behind a higher live seq.
    func applyAttachPayload(_ r: AttachResult, events: [JSON], to s: ChatStore) {
        let isReset = r.reset
        // a replay or catch-up lands in one frame: implicit animations (live step list, rows) stay out of it
        var replay = Transaction()
        replay.disablesAnimations = true
        withTransaction(replay) {
            if isReset {
                bufferedChunks.removeValue(forKey: s.sessionId)
                s.reset(events: events)
                s.hasMoreHistory = r.hasMore ?? false
                s.oldestHistoryCursor = r.oldestCursor
                s.loadingMoreHistory = false
            } else {
                for e in events { s.ingest(seq: e["seq"]?.int ?? 0, update: e["update"] ?? .null) }   // catch-up: not live
                flushBufferedChunks(for: s.sessionId)
            }
        }
        s.epoch = r.epoch
        s.lastSeq = isReset ? r.lastSeq : max(s.lastSeq, r.lastSeq)
    }

    /// The keys of a `bridge/attach` result that are loose ACP JSON beside `AttachResult` (bridge-rs protocol/conversation.rs).
    nonisolated static let attachContentKeys: Set<String> = ["events", "configOptions", "modes", "availableCommands", "promptSuggestions", "pending", "_dbg"]

    func attach(_ s: ChatStore) async {
        guard isReady(s.agent) else { s.pendingAttach = true; return }
        if s.attaching { s.reattachNeeded = true; return }
        s.attaching = true
        s.loading = s.entries.isEmpty
        s.loadError = nil   // Try Again shows progress, not the old failure
        var statuses: [PromptStatus] = []
        defer {
            s.loading = false
            s.attaching = false
            if s.attached { flushBufferedChunks(for: s.sessionId) }
            if s.reattachNeeded { s.reattachNeeded = false; Task { await attach(s) } }
            else {
                attached(s, outbox: statuses)
                // left before the answer came: that must not leave it attached (or waiting to be) with nobody there
                if s.leftWhileAttaching {
                    s.leftWhileAttaching = false
                    if s.attached || s.pendingAttach, !isOnScreen(s.sessionId), !borrowed.contains(s.sessionId), !keepsLink(s) { detach(s) }
                }
            }
        }
        let wasRunning = s.running
        let prevEpoch = s.epoch
        let askedAt = Date()
        do {
            flushBufferedChunks(for: s.sessionId)
            let asked = outbox.toAskAbout(in: s.sessionId)
            let params = AttachParams(sessionId: s.sessionId, sinceSeq: s.lastSeq, epoch: s.epoch, cwd: s.cwd, paged: true, pageBytes: pageSize.bytes,
                                      outbox: asked.isEmpty ? nil : asked, agent: s.agent)
            let r = try await link.call("bridge/attach", JSON(encoding: params), timeout: 120)
            // the typed rest without the transcript: a multi-megabyte snapshot is not re-encoded to decode it
            let a = try r.without(AppModel.attachContentKeys).decoded(as: AttachResult.self, what: "bridge/attach result")
            statuses = a.outbox ?? []
            applyAttachPayload(a, events: r["events"]?.array ?? [], to: s)
            // the agent of a conversation on a desktop runs in some folder of the bridge's computer: that is not its folder
            s.cwd = workspace(of: s.sessionId)?.root ?? a.cwd ?? s.cwd
            if let t = a.title { s.title = t }
            s.running = a.running
            if !s.running {
                if let reason = a.lastStopReason {
                    s.lastStopReason = reason
                } else if wasRunning, let prevEpoch, prevEpoch != s.epoch {
                    // The bridge restarted while this turn was running (and lost in-memory state, e.g. SIGKILL).
                    s.lastStopReason = "agent_exited"
                }
            }
            if let ms = a.turnStartedAt { s.turnStartedAt = Date(timeIntervalSince1970: ms / 1000) }
            s.turnStamp = a.turnStartedAt
            s.liveTelemetry.bytesPerToken = LiveTurnTelemetry.bytesPerToken(from: .number(a.bytesPerToken))
            // only a real change touches the shared set: the sidebar reads it and redraws on any write
            let busy = s.running || a.subagents > 0
            if busy != running.contains(s.sessionId) { if busy { running.insert(s.sessionId) } else { running.remove(s.sessionId) } }
            s.setConfigOptions(r["configOptions"])
            s.setModes(r["modes"])
            s.setCommands(r["availableCommands"])
            s.setPromptSuggestions(r["promptSuggestions"])
            s.autoApprove = a.autoApprove
            notePhoneUse(s.sessionId, a.phoneUse)
            syncKeepRunning()
            s.queued = a.queue.map { QueuedMessage($0) }
            s.promptCache = a.cache
            for p in r["pending"]?.array ?? [] { addPending(p, notify: false) }
            s.attached = true
            s.inSync = true
            s.pendingAttach = false
            s.lockedBy = nil
            attachCount += 1
        } catch let e as BridgeError where e.code == BridgeError.lockedElsewhere {
            s.lockedBy = e.holder ?? "other"
            s.attached = false
            s.pendingAttach = false
        } catch {
            s.loadError = error.localizedDescription
            pageMissed(error, since: askedAt)
            // with the next connection (one that was attached before is attached again anyway)
            if (error as? BridgeError)?.isConnectionLost == true, !s.attached { s.pendingAttach = true }
        }
        if let i = sessions.firstIndex(where: { $0.id == s.sessionId }), sessions[i].lockedBy != s.lockedBy {
            withAnimation(Motion.layout) { sessions[i].lockedBy = s.lockedBy }
        }
    }

    /// Loads the next older compacted history segment above the current transcript via `bridge/history`.
    func loadMoreHistory(_ s: ChatStore) async {
        guard s.attached, s.hasMoreHistory, !s.loadingMoreHistory, let cursor = s.oldestHistoryCursor else { return }
        let epochAtStart = s.epoch
        let askedAt = Date()
        s.loadingMoreHistory = true
        defer { s.loadingMoreHistory = false }
        let params = HistoryParams(sessionId: s.sessionId, before: cursor, maxBytes: pageSize.bytes, epoch: epochAtStart, agent: s.agent)
        do {
            let r = try await link.call("bridge/history", JSON(encoding: params), timeout: 60)
            guard s.epoch == epochAtStart else { return }
            let page = try r.without(["events"]).decoded(as: HistoryResult.self, what: "bridge/history result")
            let events = r["events"]?.array ?? []
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                s.prependHistory(events: events)
                s.hasMoreHistory = page.hasMore
                s.oldestHistoryCursor = page.oldestCursor
            }
        } catch let e as BridgeError where e.code == -32024 {
            if s.epoch == epochAtStart {
                await attach(s)
            }
        } catch let e as ProtocolError {
            // the bridge and the app are out of step: asking again would fail the same way
            sessionsError = e.localizedDescription
            s.hasMoreHistory = false
        } catch {
            // Keep hasMoreHistory intact so scrolling up again or tapping retries cleanly.
            pageMissed(error, since: askedAt)
        }
    }

    /// A page of transcript did not come: the next one is smaller, if this one was too much for the link.
    private func pageMissed(_ error: Error, since asked: Date) {
        guard let e = error as? BridgeError, e.isConnectionLost || e.code == BridgeError.timeout.code else { return }
        pageSize.missed(after: Date().timeIntervalSince(asked), timedOut: !e.isConnectionLost)
    }

    /// A view shows this conversation. On a Mac several can be on screen at once: two windows, the split deck.
    func isOnScreen(_ sessionId: String?) -> Bool {
        guard let sessionId else { return false }
        return (watchers[sessionId] ?? 0) > 0
    }

    /// The conversations on screen were read.
    func markSeenOnScreen() {
        for sid in watchers.keys where isOnScreen(sid) { markSeen(sid) }
    }

    /// A view showing `s` appeared: it stays attached (live updates) and counts as on screen while any such view is.
    func watch(_ s: ChatStore) {
        watchers[s.sessionId, default: 0] += 1
        s.leftWhileAttaching = false
        if chatInView { markSeen(s.sessionId) }   // otherwise when the app comes forward (scenePhaseChanged)
    }

    /// The last view of `s` going away detaches it. A push from the chat to a subagent (or back) disappears one view
    /// as the other appears, in either order: the short wait lets the next one claim the conversation first.
    func unwatch(_ s: ChatStore) {
        let n = max(0, (watchers[s.sessionId] ?? 1) - 1)
        watchers[s.sessionId] = n
        guard n == 0 else { return }
        noteLeft(s)
        withdraw(s.givenBack, s)   // no composer to take it: it stays in the transcript
        if chatInView { markSeen(s.sessionId) }   // a turn that ended while it was open was seen
        leave(s)
    }

    /// Detaches `s` unless a view claims it in a moment, or once its waiting messages are out.
    func leave(_ s: ChatStore) {
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard (watchers[s.sessionId] ?? 0) == 0, !keepsLink(s) else { return }
            detach(s)
        }
    }

    func detach(_ s: ChatStore) {
        // the store stays, its transcript while it is among the last ones left (trimTranscripts), but no live updates
        if s.leftAt == 0 { noteLeft(s) }
        if s.attaching { s.leftWhileAttaching = true; s.reattachNeeded = false }
        s.attached = false
        s.inSync = false
        s.pendingAttach = false
        outbox.conversationLeft(s.sessionId)
        let p = DetachParams(sessionId: s.sessionId, agent: s.agent)
        Task {
            // opened again before this ran: its attach went out first, and this would take the live updates away from it
            guard !s.attached, !s.attaching else { return }
            _ = try? await link.call("bridge/detach", JSON(encoding: p))
        }
        trimTranscripts()
    }

    /// `phoneUse`: the agent of this conversation can operate this iPhone (PhoneUse.swift); decided here, for good.
    /// `workspace`: bind this conversation to a connected desktop peer's local project directory instead of the bridge host.
    func newSession(cwd: String, agent: String = "agy", phoneUse: Bool = false, workspace: SessionWorkspaceRef? = nil) async throws -> String {
        var params: [String: JSON] = ["cwd": .string(cwd), "agent": .string(agent)]
        if phoneUse { params["phoneUse"] = .bool(true) }
        if let workspace { params["workspace"] = try JSON(encoding: workspace) }
        let r = try await link.call("session/new", .object(params), timeout: 120)
        guard let id = r["sessionId"]?.string else { throw BridgeError(code: -3, message: "agent returned no session id") }
        if r["phoneUse"]?.bool == true { notePhoneUse(id, true) }
        let effectiveCwd = workspace?.root ?? cwd
        let s = store(for: id)
        s.cwd = effectiveCwd
        s.agent = agent
        s.epoch = r["epoch"]?.string
        s.lastSeq = r["lastSeq"]?.int ?? 0
        s.setConfigOptions(r["configOptions"])
        s.setModes(r["modes"])
        s.attached = true
        s.inSync = isConnected
        // a list that arrived meanwhile may have it already
        if !sessions.contains(where: { $0.id == id }) {
            withAnimation(Motion.layout) {
                sessions.insert(SessionSummary(id: id, agent: agent, cwd: effectiveCwd, title: nil, updatedAt: Date(), running: false, pendingCount: 0, workspace: workspace), at: 0)
            }
        }
        return id
    }
}
