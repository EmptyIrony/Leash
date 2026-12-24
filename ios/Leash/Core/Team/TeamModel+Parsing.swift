import Foundation
import SwiftUI

extension BoardSnapshot {
    /// Whose conversation it is: a thread's, now or before a fresh start.
    func agent(ofSession sid: String) -> String? {
        for t in threads + done {
            if let agent = t.sessions.first(where: { $0.value == sid })?.key { return agent }
            if let r = t.retired.first(where: { $0.sessionId == sid }) { return r.agent }
        }
        return nil
    }
}

extension TeamModel {
    // MARK: The bridge's board

    /// The bridge's board (BoardSnapshot, BridgeProtocol.swift) as the views draw it, with every prompt an agent is
    /// stopped on joined in (those are the app's, not the board's).
    static func live(_ snapshot: BoardSnapshot?, app: AppModel) -> TeamBoard {
        var b = TeamBoard()
        guard let snapshot else { return b }
        for m in snapshot.members {
            b.members.append(TeamMember(id: m.id, name: m.label, role: "", home: m.home, isRemote: m.remote))
            b.states[m.id] = !m.ready ? .offline : m.working ? .working : .idle
        }
        b.threads = snapshot.threads.map { thread($0) }
        b.done = snapshot.done.map { var t = thread($0); t.merged = true; return t }
        // every prompt an agent is stopped on, in a thread or not
        let threadOf = { (agent: String, sid: String?) -> String? in
            guard let sid else { return nil }
            return b.threads.first { $0.sessions[agent] == sid }?.id
        }
        b.prompts = app.pending.values.sorted { $0.key < $1.key }.map { p in
            TeamPrompt(id: p.key, agent: p.agentId, thread: threadOf(p.agentId, p.sessionId), text: p.toolTitle, since: p.createdAt ?? Date(),
                       sessionId: p.sessionId, conversation: app.sessions.first { $0.id == p.sessionId }?.displayTitle, isPermission: p.isPermission)
        }
        b.doneToday = snapshot.doneToday
        b.schedules = snapshot.schedules.map { schedule($0) }
        b.autoLimit = snapshot.autoLimit
        b.standing = snapshot.standing
        b.updatedAt = date(snapshot.updatedAt)
        return b
    }

    private static func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }

    private static func schedule(_ s: BoardSchedule) -> TeamSchedule {
        let hm = s.time.split(separator: ":").compactMap { Int($0) }
        return TeamSchedule(id: s.id, agent: s.agent, title: s.title, text: s.text, folder: s.cwd,
                            hour: hm.first ?? 0, minute: hm.count > 1 ? hm[1] : 0, days: s.days,
                            enabled: s.enabled, next: s.next.map { date($0) }, lastRun: s.lastRunAt.map { date($0) },
                            lastThread: s.lastThreadId, error: s.error?.text, starting: s.starting)
    }

    private static func thread(_ t: BoardThread) -> TeamThread {
        var th = TeamThread(id: t.id, ref: nil, title: t.title, holder: t.holder, usual: t.usual,
                            step: t.step, from: t.from, heldSince: date(t.heldSince),
                            borrowedFrom: t.borrowedFrom)
        if let h = t.handoff { th.handoff = .writing(from: h.from, question: h.question) }
        th.participants = t.participants
        th.sessions = t.sessions
        th.error = t.error?.text
        th.running = t.running
        th.stalls = false
        th.scheduled = t.schedule != nil
        if let a = t.approval {
            let reason: TeamApproval.Reason
            switch a.reason {
            case .limit: reason = .limit
            case .offline: reason = .offline
            case .folder: reason = .folder
            }
            th.approval = TeamApproval(from: a.from, to: a.to, note: a.note, question: a.question, reason: reason)
        }
        if let n = t.next {
            switch n.kind {
            case .finish: th.next = .finish
            case .handOver: if let to = n.to { th.next = .handOver(to: to) }
            }
        }
        th.auto = t.auto
        th.waiting = t.waiting
        for r in t.retired { th.earlier[r.agent, default: []].append(r.sessionId) }
        th.entries = t.entries.compactMap { e in
            guard let kind = entryKind(e) else { return nil }
            return TeamEntry(id: e.id, at: date(e.at), kind: kind)
        }
        return th
    }

    private static func entryKind(_ e: BoardEntry) -> TeamEntry.Kind? {
        switch e.kind {
        case .you:
            let files = (e.files ?? []).compactMap { f in FileRef.path(fromURI: f.uri).map { FileRef(name: f.name, path: $0, size: f.size) } }
            return .you(e.text ?? "", files: files, imageCount: e.images ?? 0)
        case .agent:
            guard let a = e.agent else { return nil }
            var work: String?
            if let w = e.work {
                let took = Duration.seconds(max(1, Int64(w.ms / 1000))).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 1))
                let tools = w.tools
                work = tools > 0 ? String(localized: "Worked \(took) · \(tools) tool calls") : String(localized: "Worked \(took)")
            }
            return .agent(a, text: e.text ?? "", work: work, note: e.note == true)
        case .handoff:
            guard let to = e.to else { return nil }
            let question = e.question ?? ""
            if e.auto == true, let from = e.from { return .passed(from: from, to: to, question: question) }
            if e.fresh == true { return .restart(to, question: question) }
            return .handoff(from: e.from, to: to, question: question)
        case .event:
            if e.error == true { return .problem(e.text ?? "") }
            guard let event = e.event else { return .event(e.agent, e.text ?? "") }
            switch event {
            case .done: return .event(e.agent, String(localized: "Marked as done"))
            case .reopened: return .event(e.agent, String(localized: "Reopened"))
            case .stopped: return .event(e.agent, String(localized: "Stopped"))
            case .approved: return .event(nil, String(localized: "You approved the hand-over"))
            case .declined:
                let to = e.detail ?? ""
                return .event(nil, String(localized: "You kept it here instead of handing it to \(to)"))
            case .finished:
                let how = e.detail ?? ""
                return .event(e.agent, how.isEmpty ? String(localized: "Marked it as done") : String(localized: "Marked it as done: \(how)"))
            }
        }
    }

    // MARK: The sample (only it changes)

    func sampleHandOver(_ id: String, to agent: String, question q: String, folder: String?, fresh: Bool) throws {
        guard let i = index(id), sample.threads[i].holder != agent || fresh, sample.threads[i].handoff == nil else { return }
        let t = sample.threads[i]
        let source = t.holder
        // like the bridge: an agent on another computer needs the folder there the first time
        if SampleTeam.remote.contains(agent), !t.participants.contains(agent), !sampleFolders.contains(agent) {
            guard let folder, !folder.isEmpty else {
                throw BridgeError(code: BridgeError.needsFolder, message: "works on another computer: say which folder there has this project",
                                  problem: CallProblem(.needsFolder, agent: agent), agentName: sample.name(agent))
            }
            sampleFolders.insert(agent)
        }
        sampleUndo[id] = t
        withAnimation(Motion.layout) {
            sample.threads[i].entries.append(entry(fresh && source == agent ? .restart(agent, question: q) : .handoff(from: source, to: agent, question: q)))
            if !t.participants.contains(agent) { sample.threads[i].participants.append(agent) }
            sample.threads[i].holder = agent
            sample.threads[i].from = source
            sample.threads[i].heldSince = Date()
            sample.threads[i].ask = nil
            if let source {
                // home again: no longer borrowed; otherwise it stays borrowed from where its flow had it
                let home = t.borrowedFrom ?? source
                sample.threads[i].borrowedFrom = agent == home ? nil : home
                sample.threads[i].handoff = .writing(from: source, question: q)
                sample.states[source] = .working
                if sample.states[agent] != .working { sample.states[agent] = .idle }
            } else {
                sample.threads[i].step = q.isEmpty ? String(localized: "Picking up") : q
                sample.states[agent] = .working
            }
            sample.updatedAt = Date()
        }
        guard source != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard let self, let i = self.index(id), case .writing(let from, let q)? = self.sample.threads[i].handoff else { return }
            withAnimation(Motion.layout) {
                let thread = self.sample.threads[i]
                self.sample.threads[i].handoff = nil
                self.sample.threads[i].entries.append(self.entry(.agent(from, text: SampleTeam.handoffNote(thread, from: from, question: q, names: self.sample), work: nil, note: true)))
                self.sample.threads[i].step = q.isEmpty ? String(localized: "Picking up") : q
                self.sample.states[agent] = .working
                self.sample.states[from] = self.sample.lane(from).isEmpty ? .idle : .working
                self.sample.updatedAt = Date()
            }
            self.sampleUndo[id] = nil
            self.sampleReply(id, agent: agent, text: "看完了交接文档，接着做。" + (q.isEmpty ? "" : "先看你说的：" + q), after: 2.5)
        }
    }

    func sampleCancel(_ id: String) {
        guard let i = index(id), sample.threads[i].handoff != nil, var back = sampleUndo.removeValue(forKey: id) else { return }
        withAnimation(Motion.layout) {
            back.entries = sample.threads[i].entries + [entry(.problem(String(localized: "You stopped the hand-over.")))]
            back.error = String(localized: "You stopped the hand-over.")
            sample.threads[i] = back
            sample.updatedAt = Date()
        }
    }

    func sampleSaveSchedule(_ d: TeamSchedule) {
        var s = d
        if s.title.isEmpty { s.title = s.text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) } ?? "" }
        s.next = s.enabled ? TeamSchedule.firstRun(hour: s.hour, minute: s.minute, days: s.days) : nil
        withAnimation(Motion.layout) {
            if let i = sample.schedules.firstIndex(where: { $0.id == d.id }) {
                s.lastRun = sample.schedules[i].lastRun
                sample.schedules[i] = s
            } else {
                sample.schedules.append(TeamSchedule(id: UUID().uuidString, agent: s.agent, title: s.title, text: s.text, folder: s.folder,
                                                     hour: s.hour, minute: s.minute, days: s.days, enabled: s.enabled, next: s.next))
            }
        }
    }

    @discardableResult
    func sampleStart(agent: String, text: String, conversation: String?, scheduled: Bool = false) -> String {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = conversation ?? words.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) } ?? ""
        var t = TeamThread(id: UUID().uuidString, title: title, holder: agent, usual: agent, step: words.isEmpty ? "" : String(words.prefix(80)), heldSince: Date())
        t.participants = [agent]
        t.scheduled = scheduled
        t.running = true
        if !words.isEmpty { t.entries = [entry(.you(words))] }
        withAnimation(Motion.layout) {
            sample.threads.append(t)
            sample.states[agent] = .working
            sample.updatedAt = Date()
        }
        sampleReply(t.id, agent: agent, text: "好的，开始做了。", after: 2)
        return t.id
    }

    /// The holder answering on the sample a moment later.
    func sampleReply(_ id: String, agent: String, text: String, after seconds: Double) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, let i = self.index(id), self.sample.threads[i].holder == agent, self.sample.threads[i].handoff == nil else { return }
            withAnimation(Motion.layout) {
                self.sample.threads[i].entries.append(self.entry(.agent(agent, text: text, work: String(localized: "Worked \("1m")"), note: false)))
                self.sample.threads[i].step = text
                self.sample.updatedAt = Date()
            }
        }
    }

    func sampleSend(_ t: String, files: [FileRef] = [], imageCount: Int = 0, in id: String) {
        guard let i = index(id), let holder = sample.threads[i].holder else { return }
        withAnimation(Motion.layout) {
            sample.threads[i].entries.append(entry(.you(t, files: files, imageCount: imageCount)))
            sample.threads[i].error = nil
            sample.states[holder] = .working
            sample.updatedAt = Date()
        }
        sampleReply(id, agent: holder, text: "收到，按你说的改。", after: 2)
    }

    func sampleAnswer(_ promptID: String, allow: Bool) {
        guard let p = sample.prompts.first(where: { $0.id == promptID }) else { return }
        withAnimation(Motion.layout) {
            sample.prompts.removeAll { $0.id == promptID }
            if let i = index(p.thread) {
                sample.threads[i].entries.append(entry(.event(nil, allow ? String(localized: "You allowed: \(p.text)") : String(localized: "You denied: \(p.text)"))))
            }
            sample.states[p.agent] = allow ? .working : .idle
            sample.updatedAt = Date()
        }
    }

    func index(_ id: String?) -> Int? { sample.threads.firstIndex { $0.id == id } }
    func entry(_ kind: TeamEntry.Kind) -> TeamEntry { TeamEntry(id: UUID().uuidString, at: Date(), kind: kind) }
}

extension BridgeError {
    /// team/handOver: the agent works on another computer and the bridge does not know which folder there has the
    /// project yet.
    static let needsFolder = -32047
}
