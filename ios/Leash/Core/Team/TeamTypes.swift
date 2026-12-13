import Foundation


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
