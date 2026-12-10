import Observation
import SwiftUI

// The Team board's data: the agents, the threads they hold, and what needs you. A thread is one piece of work (an
// issue, a review finding, a feature) that agents pass between them; whoever holds it now has it in their lane. Each
// agent that works on a thread has its own conversation; handing a thread over has the agent that holds it write a
// handoff note, pauses its conversation, and starts (or continues) the other one's. The shape is generic: nothing
// here knows a forge, a label or a role. The board is the bridge's (team.mjs, as AppModel.teamBoard); a bridge
// without threads gets the sample in SampleTeam.swift.

/// One agent on the team.
struct TeamMember: Identifiable, Hashable {
    /// The bridge's agent id ("claude", "codex", "agy").
    let id: String
    var name: String
    /// What it usually does, in the extension's words: a suggestion, never a rule (empty: not known).
    var role: String
    /// Where it starts a thread it is given without a folder.
    var home: String? = nil
    /// Runs on another computer (machine != "local").
    var isRemote: Bool = false
}

/// What an agent is doing right now.
enum TeamPresence: Hashable {
    case working
    case idle
    /// Stopped on a permission prompt only you can answer.
    case waitingForYou
    /// Idle until a scheduled run (a daily review).
    case nextRun(Date)
    case offline
}

/// A hand-over an agent asked for that waits for you.
struct TeamApproval: Hashable {
    enum Reason: Hashable {
        /// Too many automatic hand-overs in a row (TeamBoard.autoLimit).
        case limit
        /// The agent it goes to is not running.
        case offline
        /// The agent it goes to works on another computer, and the folder there is not known yet.
        case folder
    }

    var from: String
    var to: String
    var note: String
    var question: String
    var reason: Reason
}

/// What a thread's holder asked for in the turn it is in; it happens when the turn ends.
enum TeamNext: Hashable {
    case handOver(to: String)
    case finish
}

enum TeamFlag: Hashable {
    /// Bounced between reviewer and author three times or more.
    case looping
    /// Held far longer than usual.
    case stalled
}

/// One piece of work passed between agents.
struct TeamThread: Identifiable, Hashable {
    enum Handoff: Hashable {
        /// The agent that held it is writing its handoff note for the next one.
        case writing(from: String, question: String)
    }

    let id: String
    /// "#44" when it is an issue or a pull request.
    var ref: String?
    var title: String
    /// Who has it now; nil: nobody yet (it waits in Needs you).
    var holder: String?
    /// The agent its flow usually gives it to.
    var usual: String?
    /// What the holder is doing with it, in words ("Fixing findings").
    var step: String
    /// Review rounds (author → reviewer → back counts one).
    var round = 1
    /// The agent it last came from.
    var from: String?
    var heldSince: Date
    /// You moved it off its flow's agent; Hand Back returns it there.
    var borrowedFrom: String?
    var handoff: Handoff?
    /// An open question its holder raised (prefills a hand-over).
    var ask: String?
    /// Everyone who has worked on it, in order of joining.
    var participants: [String] = []
    var entries: [TeamEntry] = []
    var merged = false
    /// Why the last hand-over or message did not go through (the thread stayed where it was).
    var error: String? = nil
    /// Each participant's conversation in the thread (agent id -> session id).
    var sessions: [String: String] = [:]
    /// Its holder is in the middle of a turn.
    var running = false
    /// Conversations a participant moved on from (a fresh start), oldest first: agent id -> session ids.
    var earlier: [String: [String]] = [:]
    /// Long holds count as stalled (the sample's flows). A bridge thread is often held while its agent waits for you,
    /// so holding time says nothing there.
    var stalls = true
    /// A schedule started it (TeamSchedules.swift).
    var scheduled = false
    /// A hand-over its holder asked for that waits for you.
    var approval: TeamApproval? = nil
    /// What its holder asked for in the turn it is in.
    var next: TeamNext? = nil
    /// Hand-overs the agents made on their own in a row since you last stepped in.
    var auto = 0
    /// Its holder stopped while nobody drives it (it moved on its own, or a schedule started it).
    var waiting = false

    var label: String { ref.map { $0 + " " + title } ?? title }

    func flag(now: Date) -> TeamFlag? {
        if round >= 3 { return .looping }
        if stalls && now.timeIntervalSince(heldSince) > 45 * 60 { return .stalled }
        return nil
    }
}

/// A line of a thread's timeline.
struct TeamEntry: Identifiable, Hashable {
    enum Kind: Hashable {
        /// Something you wrote, with the files you attached (on the holder's computer) and how many pictures.
        case you(String, files: [FileRef] = [], imageCount: Int = 0)
        /// Something an agent wrote; work: a summary of what it did meanwhile ("4 min · 6 files"); note: its handoff note.
        case agent(String, text: String, work: String?, note: Bool)
        /// You handed it over (from nil: you gave it out).
        case handoff(from: String?, to: String, question: String)
        /// An agent handed it on itself (to itself: a new conversation of its own).
        case passed(from: String, to: String, question: String)
        /// A review round began, with what the reviewer sent back.
        case round(Int, String)
        /// Something that happened (a PR opened, a merge, a prompt answered).
        case event(String?, String)
        /// Something that went wrong (a hand-over that failed).
        case problem(String)
        /// You moved it to a new conversation of the same agent (a clean context), with what it should do.
        case restart(String, question: String)
    }

    let id: String
    var at: Date
    var kind: Kind
}

/// A permission prompt an agent is stopped on.
struct TeamPrompt: Identifiable, Hashable {
    let id: String
    var agent: String
    var thread: String?
    /// What it wants to do ("run npm install howler").
    var text: String
    var since: Date
    /// The conversation it stopped in, and whether Allow/Deny answers it (an elicitation is answered there).
    var sessionId: String? = nil
    var conversation: String? = nil
    var isPermission = true
}

struct TeamBoard: Hashable {
    var members: [TeamMember] = []
    var states: [String: TeamPresence] = [:]
    var threads: [TeamThread] = []
    var prompts: [TeamPrompt] = []
    var doneToday = 0
    /// Threads done today (reopenable).
    var done: [TeamThread] = []
    var schedules: [TeamSchedule] = []
    /// Automatic hand-overs in a row before the next one waits for you (0: every one does).
    var autoLimit = 6
    /// Your standing instructions per agent id: sent as your words with its work in every thread.
    var standing: [String: String] = [:]
    var updatedAt = Date()

    /// An agent's schedules, earliest in the day first.
    func schedules(of agent: String) -> [TeamSchedule] {
        schedules.filter { $0.agent == agent }.sorted { ($0.hour, $0.minute, $0.title) < ($1.hour, $1.minute, $1.title) }
    }

    func member(_ id: String?) -> TeamMember? { members.first { $0.id == id } }
    func name(_ id: String?) -> String { member(id)?.name ?? id ?? "" }
    func thread(_ id: String?) -> TeamThread? { threads.first { $0.id == id } ?? done.first { $0.id == id } }

    /// The thread (open or done) that owns this agent conversation (current or retired).
    func thread(forSession sid: String) -> TeamThread? {
        let match: (TeamThread) -> Bool = { t in
            t.sessions.values.contains(sid) || t.earlier.values.contains(where: { $0.contains(sid) })
        }
        return threads.first(where: match) ?? done.first(where: match)
    }

    /// Conversation IDs belonging to currently open threads (used to declutter the sidebar).
    var activeSessionIds: Set<String> {
        var ids = Set<String>()
        for t in open {
            for sid in t.sessions.values { ids.insert(sid) }
            for list in t.earlier.values { for sid in list { ids.insert(sid) } }
        }
        return ids
    }

    func presence(of id: String) -> TeamPresence {
        if prompts.contains(where: { $0.agent == id }) { return .waitingForYou }
        // idle until its next scheduled run
        if states[id] == .idle, let next = schedules.filter({ $0.agent == id && $0.enabled }).compactMap(\.next).min() { return .nextRun(next) }
        return states[id] ?? .offline
    }

    /// What an agent holds: flagged first, then the longest held.
    func lane(_ agent: String, now: Date = Date()) -> [TeamThread] {
        threads.filter { !$0.merged && $0.holder == agent }.sorted { a, b in
            let fa = a.flag(now: now) != nil, fb = b.flag(now: now) != nil
            return fa != fb ? fa : a.heldSince < b.heldSince
        }
    }

    var unassigned: [TeamThread] { threads.filter { !$0.merged && $0.holder == nil } }
    /// Hand-overs agents asked for that wait for you.
    var approvals: [TeamThread] { threads.filter { !$0.merged && $0.approval != nil } }
    /// Threads whose holder stopped while nobody drives them.
    var stopped: [TeamThread] { threads.filter { !$0.merged && $0.waiting && !$0.running && $0.approval == nil && $0.holder != nil } }
    var open: [TeamThread] { threads.filter { !$0.merged } }
    var needsYouCount: Int { prompts.count + unassigned.count + approvals.count + stopped.count }
}

/// A thread pushed onto a navigation stack (the iPhone's Team tab; the Mac's thread inspector).
struct TeamThreadRoute: Hashable { let id: String }

/// "12m", "1h": minutes at least, one unit.
func heldText(_ since: Date, now: Date) -> String {
    let s = max(60, Int64(now.timeIntervalSince(since)))
    return Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 1))
}

/// A hand-over waiting for its confirmation.
struct TeamHandover: Identifiable, Hashable {
    let thread: String
    let to: String
    /// A new conversation even if "to" has one (to its holder: start over with a clean context).
    var fresh = false
    var id: String { thread + ">" + to + (fresh ? "+" : "") }
}

/// The Team board's model: the bridge's board when it keeps threads, the sample (played while a Team view is on screen)
/// when it does not. Actions go to the bridge; on the sample they change only the sample.
@Observable
@MainActor
final class TeamModel {
    static let shared = TeamModel()

    private var app: AppModel { .shared }
    private var sample: TeamBoard

    /// The bridge has no threads (an older one, or none connected), or you asked for the sample (View > Sample Team
    /// Board, for trying the board without agents): the board is the sample.
    var isSample: Bool { forcesSample || !app.teamSupported }

    /// Temporary, until real boards are common: shows the sample even with a bridge that keeps threads.
    var forcesSample = UserDefaults.standard.bool(forKey: "teamSample") {
        didSet { UserDefaults.standard.set(forcesSample, forKey: "teamSample") }
    }

    /// User-defined role notes per agent (shown under the agent's name on the board).
    var customRoles: [String: String] = (UserDefaults.standard.dictionary(forKey: "teamMemberRoles") as? [String: String]) ?? [:] {
        didSet { UserDefaults.standard.set(customRoles, forKey: "teamMemberRoles") }
    }

    func role(for m: TeamMember) -> String {
        if let custom = customRoles[m.id]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty { return custom }
        return m.role
    }

    func setRole(_ text: String, for agentId: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { customRoles.removeValue(forKey: agentId) } else { customRoles[agentId] = trimmed }
    }

    var board: TeamBoard {
        guard !isSample else { var b = sample; b.done = b.threads.filter(\.merged); return b }
        return TeamModel.live(app.teamBoard, app: app)
    }

    @ObservationIgnored private var script: Task<Void, Never>?
    @ObservationIgnored private var viewers = 0
    /// The sample's next scripted step (it pauses while no Team view is on screen).
    @ObservationIgnored private var nextStep = 0
    /// The sample's agents on another computer whose folder you named once (asked like the bridge asks).
    @ObservationIgnored private var sampleFolders: Set<String> = []
    /// What a sample hand-over that is stopped puts back.
    @ObservationIgnored private var sampleUndo: [String: TeamThread] = [:]

    init() { sample = SampleTeam.board(now: Date()) }

    func appeared() {
        viewers += 1
        if viewers == 1 { play() }
    }

    func disappeared() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { script?.cancel(); script = nil }
    }

    /// The sample from the top: its starting board, then a minute of the team at work.
    func replay() {
        script?.cancel(); script = nil
        withAnimation(Motion.layout) { sample = SampleTeam.board(now: Date()) }
        nextStep = 0
        sampleFolders = []
        sampleUndo = [:]
        if viewers > 0 { play() }
    }

    private func play() {
        guard isSample, script == nil, nextStep < SampleTeam.steps.count else { return }
        script = Task { [weak self] in
            while let self, self.nextStep < SampleTeam.steps.count {
                let step = SampleTeam.steps[self.nextStep]
                try? await Task.sleep(for: .seconds(step.after))
                if Task.isCancelled { return }
                withAnimation(Motion.layout) {
                    step.apply(&self.sample, Date())
                    self.sample.updatedAt = Date()
                }
                self.nextStep += 1
            }
            self?.script = nil
        }
    }

    // MARK: Actions

    /// Gives a thread to another agent. If someone holds it, that agent first writes a handoff note (its conversation
    /// rests meanwhile); then the other one picks it up with the note and your question. folder: where the other agent
    /// works, when it is on another computer and the bridge does not know yet (it throws BridgeError.needsFolder).
    /// images (JPEG) and attachments (resource_link blocks from AppModel.upload) go to the other agent with the note.
    func handOver(_ id: String, to agent: String, question: String, folder: String? = nil, fresh: Bool = false,
                  images: [Data] = [], attachments: [JSON] = []) async throws {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSample else { try sampleHandOver(id, to: agent, question: q, folder: folder, fresh: fresh); return }
        var p: [String: JSON] = ["threadId": .string(id), "to": .string(agent), "question": .string(q)]
        if let folder, !folder.isEmpty { p["cwd"] = .string(folder) }
        if fresh { p["fresh"] = true }
        Self.addExtras(&p, images: images, attachments: attachments)
        _ = try await app.teamCall("team/handOver", p)
    }

    /// Something you say in a thread, to whoever holds it: text, pictures (JPEG) and files already uploaded to its
    /// computer (resource_link blocks from AppModel.upload).
    func send(_ text: String, images: [Data] = [], attachments: [JSON] = [], in id: String) async throws {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty || !images.isEmpty || !attachments.isEmpty else { return }
        guard !isSample else {
            sampleSend(t, files: attachments.compactMap { FileRef(block: $0) }, imageCount: images.count, in: id)
            return
        }
        var p: [String: JSON] = ["threadId": .string(id), "text": .string(t)]
        Self.addExtras(&p, images: images, attachments: attachments)
        _ = try await app.teamCall("team/send", p)
    }

    private static func addExtras(_ p: inout [String: JSON], images: [Data], attachments: [JSON]) {
        if !images.isEmpty {
            p["images"] = .array(images.map { .object(["mimeType": "image/jpeg", "data": .string($0.base64EncodedString())]) })
        }
        if !attachments.isEmpty { p["attachments"] = .array(attachments) }
    }

    /// A new thread: a new conversation of agent's in folder, started with text; or, with sessionId, a conversation
    /// you already have. Without a title it is named after text's first line or the conversation. Returns the new
    /// thread's id when known.
    @discardableResult
    func start(agent: String, folder: String?, title: String? = nil, text: String, sessionId: String? = nil) async throws -> String? {
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !isSample else {
            let conversation = sessionId.flatMap { s in app.sessions.first { $0.id == s }?.displayTitle }
            return sampleStart(agent: agent, text: text, conversation: name.isEmpty ? conversation : name)
        }
        var p: [String: JSON] = ["agent": .string(agent), "text": .string(text)]
        if !name.isEmpty { p["title"] = .string(name) }
        if let folder, !folder.isEmpty { p["cwd"] = .string(folder) }
        if let sessionId { p["sessionId"] = .string(sessionId) }
        let res = try await app.teamCall("team/start", p)
        return res["thread"]?["id"]?.string
    }

    /// Promotes a standalone conversation into a thread (if not already in one) and hands it over to another agent.
    func promoteAndHandOver(sessionId: String, fromAgent: String, to target: String, question: String, folder: String? = nil) async throws -> String {
        let tid: String
        if let existing = board.thread(forSession: sessionId) {
            tid = existing.id
        } else {
            guard let created = try await start(agent: fromAgent, folder: nil, text: "", sessionId: sessionId) else {
                throw BridgeError(code: -1, message: String(localized: "Couldn’t start a thread from this conversation."))
            }
            tid = created
        }
        try await handOver(tid, to: target, question: question, folder: folder)
        return tid
    }

    // MARK: Schedules

    /// Makes a schedule (draft.id empty) or changes one.
    func saveSchedule(_ draft: TeamSchedule) async throws {
        guard !isSample else { sampleSaveSchedule(draft); return }
        var p: [String: JSON] = ["agent": .string(draft.agent), "text": .string(draft.text), "title": .string(draft.title), "cwd": .string(draft.folder),
                                 "time": .string(String(format: "%02d:%02d", draft.hour, draft.minute)),
                                 "days": draft.days.map { d in JSON.array(d.map { JSON.number(Double($0)) }) } ?? JSON.null, "enabled": .bool(draft.enabled)]
        if !draft.id.isEmpty { p["id"] = .string(draft.id) }
        _ = try await app.teamCall("team/schedule", p)
    }

    func setSchedule(_ id: String, enabled: Bool) async throws {
        guard !isSample else {
            withAnimation(Motion.layout) {
                guard let i = sample.schedules.firstIndex(where: { $0.id == id }) else { return }
                sample.schedules[i].enabled = enabled
                let s = sample.schedules[i]
                sample.schedules[i].next = enabled ? TeamSchedule.firstRun(hour: s.hour, minute: s.minute, days: s.days) : nil
            }
            return
        }
        _ = try await app.teamCall("team/schedule", ["id": .string(id), "enabled": .bool(enabled)])
    }

    func removeSchedule(_ id: String) async throws {
        guard !isSample else { withAnimation(Motion.layout) { sample.schedules.removeAll { $0.id == id } }; return }
        _ = try await app.teamCall("team/unschedule", ["id": .string(id)])
    }

    /// An extra run now; the day's own run still comes.
    func runSchedule(_ id: String) async throws {
        guard !isSample else {
            guard let s = sample.schedules.first(where: { $0.id == id }) else { return }
            sampleStart(agent: s.agent, text: s.text, conversation: s.title + " · " + Date().formatted(date: .numeric, time: .omitted), scheduled: true)
            return
        }
        _ = try await app.teamCall("team/runSchedule", ["id": .string(id)])
    }

    /// Lets a hand-over an agent asked for go ahead: to the agent it named, or to another one. folder: as with handOver,
    /// for an agent on another computer (throws BridgeError.needsFolder). The automatic hand-overs count from zero again.
    func approve(_ id: String, to agent: String? = nil, folder: String? = nil) async throws {
        guard !isSample else { return }
        var p: [String: JSON] = ["threadId": .string(id)]
        if let agent { p["to"] = .string(agent) }
        if let folder, !folder.isEmpty { p["cwd"] = .string(folder) }
        _ = try await app.teamCall("team/approve", p)
    }

    /// The hand-over an agent asked for does not happen: it keeps the thread, and you drive it.
    func decline(_ id: String) async throws {
        guard !isSample else { return }
        _ = try await app.teamCall("team/decline", ["threadId": .string(id)])
    }

    /// How many hand-overs agents make on their own in a row before you approve the next (0: every one).
    func setAutoLimit(_ n: Int) async throws {
        guard !isSample else { return }
        _ = try await app.teamCall("team/settings", ["autoLimit": .number(Double(n))])
    }

    /// Standing instructions for some agents (empty text removes an agent's); the others keep theirs.
    func setStanding(_ changes: [String: String]) async throws {
        guard !isSample, !changes.isEmpty else { return }
        _ = try await app.teamCall("team/settings", ["standing": .object(changes.mapValues { .string($0) })])
    }

    func cancelHandOver(_ id: String) async throws {
        guard !isSample else { sampleCancel(id); return }
        _ = try await app.teamCall("team/cancelHandOver", ["threadId": .string(id)])
    }

    func markDone(_ id: String) async throws {
        guard !isSample else {
            withAnimation(Motion.layout) { sample.edit(id) { $0.merged = true }; sample.doneToday += 1 }
            return
        }
        _ = try await app.teamCall("team/done", ["threadId": .string(id)])
    }

    /// Back on the board (marked done by mistake).
    func reopen(_ id: String) async throws {
        guard !isSample else {
            withAnimation(Motion.layout) { sample.edit(id) { $0.merged = false }; sample.doneToday = max(0, sample.doneToday - 1) }
            return
        }
        _ = try await app.teamCall("team/reopen", ["threadId": .string(id)])
    }

    /// Allow or Deny on a permission prompt (by the agent's own allow-once / reject-once option).
    func answer(_ promptID: String, allow: Bool) {
        guard !isSample else { sampleAnswer(promptID, allow: allow); return }
        guard let p = app.pending[promptID] else { return }
        let options = p.params["options"]?.array ?? []
        let kinds = allow ? ["allow_once", "allow_always"] : ["reject_once", "reject_always"]
        let pick = kinds.lazy.compactMap { k in options.first { $0["kind"]?.string == k } }.first
        app.answerPermission(p, optionId: pick?["optionId"]?.string, kind: pick?["kind"]?.string ?? "")
    }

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

    private func sampleHandOver(_ id: String, to agent: String, question q: String, folder: String?, fresh: Bool) throws {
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

    private func sampleCancel(_ id: String) {
        guard let i = index(id), sample.threads[i].handoff != nil, var back = sampleUndo.removeValue(forKey: id) else { return }
        withAnimation(Motion.layout) {
            back.entries = sample.threads[i].entries + [entry(.problem(String(localized: "You stopped the hand-over.")))]
            back.error = String(localized: "You stopped the hand-over.")
            sample.threads[i] = back
            sample.updatedAt = Date()
        }
    }

    private func sampleSaveSchedule(_ d: TeamSchedule) {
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
    private func sampleStart(agent: String, text: String, conversation: String?, scheduled: Bool = false) -> String {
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
    private func sampleReply(_ id: String, agent: String, text: String, after seconds: Double) {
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

    private func sampleSend(_ t: String, files: [FileRef] = [], imageCount: Int = 0, in id: String) {
        guard let i = index(id), let holder = sample.threads[i].holder else { return }
        withAnimation(Motion.layout) {
            sample.threads[i].entries.append(entry(.you(t, files: files, imageCount: imageCount)))
            sample.threads[i].error = nil
            sample.states[holder] = .working
            sample.updatedAt = Date()
        }
        sampleReply(id, agent: holder, text: "收到，按你说的改。", after: 2)
    }

    private func sampleAnswer(_ promptID: String, allow: Bool) {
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

    private func index(_ id: String?) -> Int? { sample.threads.firstIndex { $0.id == id } }
    private func entry(_ kind: TeamEntry.Kind) -> TeamEntry { TeamEntry(id: UUID().uuidString, at: Date(), kind: kind) }
}

extension BridgeError {
    /// team/handOver: the agent works on another computer and the bridge does not know which folder there has the
    /// project yet.
    static let needsFolder = -32047
}
