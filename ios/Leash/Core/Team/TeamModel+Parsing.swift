import Foundation
import SwiftUI

extension TeamModel {
    // MARK: The bridge's board

    static func live(_ j: JSON?, app: AppModel) -> TeamBoard {
        var b = TeamBoard()
        guard let j else { return b }
        let date = { (v: JSON?) in Date(timeIntervalSince1970: (v?.double ?? 0) / 1000) }
        for m in j["members"]?.array ?? [] {
            guard let id = m["id"]?.string else { continue }
            let remote = m["machine"]?.string?.hasPrefix("remote:") == true
            b.members.append(TeamMember(id: id, name: m["label"]?.string ?? id, role: "", home: m["home"]?.string, isRemote: remote))
            b.states[id] = m["state"]?.string != "ready" ? .offline : m["working"]?.bool == true ? .working : .idle
        }
        b.threads = (j["threads"]?.array ?? []).compactMap { thread($0) }
        b.done = (j["done"]?.array ?? []).compactMap { thread($0) }.map { var t = $0; t.merged = true; return t }
        // every prompt an agent is stopped on, in a thread or not
        let threadOf = { (agent: String, sid: String?) -> String? in
            guard let sid else { return nil }
            return b.threads.first { $0.sessions[agent] == sid }?.id
        }
        b.prompts = app.pending.values.sorted { $0.key < $1.key }.map { p in
            TeamPrompt(id: p.key, agent: p.agentId, thread: threadOf(p.agentId, p.sessionId), text: p.toolTitle, since: p.createdAt ?? Date(),
                       sessionId: p.sessionId, conversation: app.sessions.first { $0.id == p.sessionId }?.displayTitle, isPermission: p.isPermission)
        }
        b.doneToday = j["doneToday"]?.int ?? 0
        b.schedules = (j["schedules"]?.array ?? []).compactMap { schedule($0) }
        b.autoLimit = j["autoLimit"]?.int ?? 6
        b.standing = (j["standing"]?.object ?? [:]).compactMapValues(\.string)
        b.updatedAt = date(j["updatedAt"])
        return b
    }

    private static func schedule(_ s: JSON) -> TeamSchedule? {
        let date = { (v: JSON?) in v?.double.map { Date(timeIntervalSince1970: $0 / 1000) } }
        guard let id = s["id"]?.string, let agent = s["agent"]?.string else { return nil }
        let hm = (s["time"]?.string ?? "").split(separator: ":").compactMap { Int($0) }
        return TeamSchedule(id: id, agent: agent, title: s["title"]?.string ?? "", text: s["text"]?.string ?? "", folder: s["cwd"]?.string ?? "",
                            hour: hm.first ?? 0, minute: hm.count > 1 ? hm[1] : 0, days: s["days"]?.array?.compactMap(\.int),
                            enabled: s["enabled"]?.bool != false, next: date(s["next"]), lastRun: date(s["lastRunAt"]),
                            lastThread: s["lastThreadId"]?.string, error: s["error"]?["text"]?.string, starting: s["starting"]?.bool == true)
    }

    private static func thread(_ t: JSON) -> TeamThread? {
        let date = { (v: JSON?) in Date(timeIntervalSince1970: (v?.double ?? 0) / 1000) }
        guard let id = t["id"]?.string else { return nil }
        var th = TeamThread(id: id, ref: nil, title: t["title"]?.string ?? "", holder: t["holder"]?.string, usual: t["usual"]?.string,
                            step: t["step"]?.string ?? "", from: t["from"]?.string, heldSince: date(t["heldSince"]),
                            borrowedFrom: t["borrowedFrom"]?.string)
        if let h = t["handoff"], let from = h["from"]?.string { th.handoff = .writing(from: from, question: h["question"]?.string ?? "") }
        th.participants = (t["participants"]?.array ?? []).compactMap(\.string)
        th.sessions = (t["sessions"]?.object ?? [:]).compactMapValues(\.string)
        th.error = t["error"]?["text"]?.string
        th.running = t["running"]?.bool == true
        th.stalls = false
        th.scheduled = t["schedule"]?["id"]?.string != nil
        if let a = t["approval"], let from = a["from"]?.string, let to = a["to"]?.string {
            let reason: TeamApproval.Reason
            switch a["reason"]?.string {
            case "offline": reason = .offline
            case "folder": reason = .folder
            default: reason = .limit
            }
            th.approval = TeamApproval(from: from, to: to, note: a["note"]?.string ?? "", question: a["question"]?.string ?? "", reason: reason)
        }
        if let n = t["next"], n.object != nil {
            if n["finish"]?.bool == true { th.next = .finish } else if let to = n["to"]?.string { th.next = .handOver(to: to) }
        }
        th.auto = t["auto"]?.int ?? 0
        th.waiting = t["waiting"]?.bool == true
        for r in t["retired"]?.array ?? [] {
            if let a = r["agent"]?.string, let s = r["sessionId"]?.string { th.earlier[a, default: []].append(s) }
        }
        th.entries = (t["entries"]?.array ?? []).compactMap { e in
            guard let eid = e["id"]?.string, let kind = entryKind(e) else { return nil }
            return TeamEntry(id: eid, at: date(e["at"]), kind: kind)
        }
        return th
    }

    private static func entryKind(_ e: JSON) -> TeamEntry.Kind? {
        switch e["kind"]?.string {
        case "you":
            let files = (e["files"]?.array ?? []).compactMap { FileRef(block: $0) }
            return .you(e["text"]?.string ?? "", files: files, imageCount: e["images"]?.int ?? 0)
        case "agent":
            guard let a = e["agent"]?.string else { return nil }
            var work: String?
            if let w = e["work"], let ms = w["ms"]?.double {
                let took = Duration.seconds(max(1, Int64(ms / 1000))).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 1))
                let tools = w["tools"]?.int ?? 0
                work = tools > 0 ? String(localized: "Worked \(took) · \(tools) tool calls") : String(localized: "Worked \(took)")
            }
            return .agent(a, text: e["text"]?.string ?? "", work: work, note: e["note"]?.bool == true)
        case "handoff":
            guard let to = e["to"]?.string else { return nil }
            if e["auto"]?.bool == true, let from = e["from"]?.string { return .passed(from: from, to: to, question: e["question"]?.string ?? "") }
            if e["fresh"]?.bool == true { return .restart(to, question: e["question"]?.string ?? "") }
            return .handoff(from: e["from"]?.string, to: to, question: e["question"]?.string ?? "")
        case "event":
            let text = e["text"]?.string ?? ""
            if e["error"]?.bool == true { return .problem(text) }
            switch text {
            case "done": return .event(e["agent"]?.string, String(localized: "Marked as done"))
            case "reopened": return .event(e["agent"]?.string, String(localized: "Reopened"))
            case "stopped": return .event(e["agent"]?.string, String(localized: "Stopped"))
            case "approved": return .event(nil, String(localized: "You approved the hand-over"))
            case "declined": return .event(nil, String(localized: "You kept it here instead of handing it to \(e["detail"]?.string ?? "")"))
            case "finished":
                let how = e["detail"]?.string ?? ""
                return .event(e["agent"]?.string, how.isEmpty ? String(localized: "Marked it as done") : String(localized: "Marked it as done: \(how)"))
            default: return .event(e["agent"]?.string, text)
            }
        default: return nil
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
                throw BridgeError(code: BridgeError.needsFolder, message: sample.name(agent) + " works on another computer: say which folder there has this project")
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
