import Observation
import SwiftUI

// The Team board's data: the agents, the threads they hold, and what needs you. A thread is one piece of work (an
// issue, a review finding, a feature) that agents pass between them; whoever holds it now has it in their lane. Each
// agent that works on a thread has its own conversation; handing a thread over has the agent that holds it write a
// handoff note, pauses its conversation, and starts (or continues) the other one's. The shape is generic: nothing
// here knows a forge, a label or a role. Until the bridge sends a board, it is the sample in SampleTeam.swift.

/// One agent on the team.
struct TeamMember: Identifiable, Hashable {
    /// The bridge's agent id ("claude", "codex", "agy").
    let id: String
    var name: String
    /// What it usually does, in the extension's words: a suggestion, never a rule.
    var role: String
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

    var label: String { ref.map { $0 + " " + title } ?? title }

    func flag(now: Date) -> TeamFlag? {
        if round >= 3 { return .looping }
        if now.timeIntervalSince(heldSince) > 45 * 60 { return .stalled }
        return nil
    }
}

/// A line of a thread's timeline.
struct TeamEntry: Identifiable, Hashable {
    enum Kind: Hashable {
        /// Something you wrote.
        case you(String)
        /// Something an agent wrote; work: a summary of what it did meanwhile ("4 min · 6 files"); note: its handoff note.
        case agent(String, text: String, work: String?, note: Bool)
        /// You handed it over (from nil: you gave it out).
        case handoff(from: String?, to: String, question: String)
        /// A review round began, with what the reviewer sent back.
        case round(Int, String)
        /// Something that happened (a PR opened, a merge, a prompt answered).
        case event(String?, String)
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
}

struct TeamBoard: Hashable {
    var members: [TeamMember] = []
    var states: [String: TeamPresence] = [:]
    var threads: [TeamThread] = []
    var prompts: [TeamPrompt] = []
    var mergedToday = 0
    var updatedAt = Date()

    func member(_ id: String?) -> TeamMember? { members.first { $0.id == id } }
    func name(_ id: String?) -> String { member(id)?.name ?? id ?? "" }
    func thread(_ id: String?) -> TeamThread? { threads.first { $0.id == id } }

    func presence(of id: String) -> TeamPresence {
        if prompts.contains(where: { $0.agent == id }) { return .waitingForYou }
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
    var open: [TeamThread] { threads.filter { !$0.merged } }
    var needsYouCount: Int { prompts.count + unassigned.count }
}

/// A hand-over waiting for its confirmation.
struct TeamHandover: Identifiable, Hashable {
    let thread: String
    let to: String
    var id: String { thread + ">" + to }
}

/// The Team board's model. For now it plays the sample while a Team view is on screen; every action changes only
/// the sample. The bridge's board replaces it once extensions can send one.
@Observable
@MainActor
final class TeamModel {
    static let shared = TeamModel()

    private(set) var board: TeamBoard
    private(set) var isSample = true

    @ObservationIgnored private var script: Task<Void, Never>?
    @ObservationIgnored private var viewers = 0
    /// The sample's next scripted step (it pauses while no Team view is on screen).
    @ObservationIgnored private var nextStep = 0

    init() { board = SampleTeam.board(now: Date()) }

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
        withAnimation(Motion.layout) { board = SampleTeam.board(now: Date()) }
        nextStep = 0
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
                    step.apply(&self.board, Date())
                    self.board.updatedAt = Date()
                }
                self.nextStep += 1
            }
            self?.script = nil
        }
    }

    // MARK: Actions (on the sample: only this board changes)

    /// Gives a thread to another agent. If someone held it, that agent first writes a handoff note (its conversation
    /// pauses meanwhile); then the other one picks it up with the note and your question.
    func handOver(_ id: String, to agent: String, question: String) {
        guard let i = index(id), board.threads[i].holder != agent, board.threads[i].handoff == nil else { return }
        let t = board.threads[i]
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = t.holder
        withAnimation(Motion.layout) {
            board.threads[i].entries.append(entry(.handoff(from: source, to: agent, question: q)))
            if !t.participants.contains(agent) { board.threads[i].participants.append(agent) }
            board.threads[i].holder = agent
            board.threads[i].from = source
            board.threads[i].heldSince = Date()
            board.threads[i].ask = nil
            if let source {
                // home again: no longer borrowed; otherwise it stays borrowed from where its flow had it
                let home = t.borrowedFrom ?? source
                board.threads[i].borrowedFrom = agent == home ? nil : home
                board.threads[i].handoff = .writing(from: source, question: q)
                board.states[source] = .working
                if board.states[agent] != .working { board.states[agent] = .idle }
            } else {
                board.threads[i].step = q.isEmpty ? String(localized: "Picking up") : q
                board.states[agent] = .working
            }
            board.updatedAt = Date()
        }
        guard let source else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard let self, let i = self.index(id), case .writing(let from, let q)? = self.board.threads[i].handoff else { return }
            withAnimation(Motion.layout) {
                let thread = self.board.threads[i]
                self.board.threads[i].handoff = nil
                self.board.threads[i].entries.append(self.entry(.agent(from, text: SampleTeam.handoffNote(thread, from: from, question: q, names: self.board), work: nil, note: true)))
                self.board.threads[i].step = q.isEmpty ? String(localized: "Picking up") : q
                self.board.states[agent] = .working
                self.board.states[from] = self.board.lane(from).isEmpty ? .idle : .working
                self.board.updatedAt = Date()
            }
        }
    }

    /// A message from you in a thread: to its holder it continues that agent's work; to anyone else it hands the
    /// thread over, with the message as the question.
    func send(_ text: String, in id: String, to agent: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let i = index(id) else { return }
        guard board.threads[i].holder == agent else { handOver(id, to: agent, question: t); return }
        withAnimation(Motion.layout) {
            board.threads[i].entries.append(entry(.you(t)))
            board.states[agent] = .working
            board.updatedAt = Date()
        }
    }

    func answer(_ promptID: String, allow: Bool) {
        guard let p = board.prompts.first(where: { $0.id == promptID }) else { return }
        withAnimation(Motion.layout) {
            board.prompts.removeAll { $0.id == promptID }
            if let i = index(p.thread) {
                board.threads[i].entries.append(entry(.event(nil, allow ? String(localized: "You allowed: \(p.text)") : String(localized: "You denied: \(p.text)"))))
            }
            board.states[p.agent] = allow ? .working : .idle
            board.updatedAt = Date()
        }
    }

    private func index(_ id: String?) -> Int? { board.threads.firstIndex { $0.id == id } }
    private func entry(_ kind: TeamEntry.Kind) -> TeamEntry { TeamEntry(id: UUID().uuidString, at: Date(), kind: kind) }
}
