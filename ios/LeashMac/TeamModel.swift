import Observation
import SwiftUI

// The Team view's data: who is on the team, the work items they pass around, and what happened. The shape is generic
// (an extension of the bridge will fill it: members, items, events); nothing here knows a forge, a label or a role
// name. Until the bridge sends one, the board is the sample in SampleTeam.swift.

/// One teammate: an agent the bridge runs, or you.
struct TeamMember: Identifiable, Hashable {
    static let you = "you"
    /// The bridge's agent id ("claude", "codex", "agy"), or "you".
    let id: String
    var name: String
    /// What it does on this team, in the extension's words ("Backend", "Review").
    var role: String
    var isYou: Bool { id == Self.you }
}

/// What a teammate is doing right now.
enum TeamActivity: Hashable {
    /// A turn is running on a work item (its ref, "#44"), with this many subagents.
    case working(ref: String?, subagents: Int)
    /// An agent held up until you answer one of its requests.
    case waitingForYou(ref: String?)
    /// You: requests waiting for an answer.
    case needsYou(count: Int)
    /// Nothing running; this many items are its to pick up.
    case idle(queued: Int)
    case offline

    var wantsYou: Bool {
        switch self {
        case .waitingForYou: true
        case .needsYou(let n): n > 0
        default: false
        }
    }
}

/// An issue or pull request the team works on.
struct TeamItem: Identifiable, Hashable {
    enum Kind: Hashable { case issue, pull }
    enum State: Hashable { case open, merged, closed }

    let id: String
    /// How people write it: "#44".
    var ref: String
    var kind: Kind
    var title: String
    /// Where it stands, in the extension's words ("Review · changes requested").
    var stage: String
    var state: State = .open
    /// The teammate it belongs to.
    var owner: String?
    /// Who has to act next ("you" too), and who is held up meanwhile: together they draw an arrow in Now.
    var waitingOn: String?
    var heldUp: String?
    /// What the arrow says ("Handoff", "Review"), and since when it has been waiting.
    var waitLabel: String?
    var waitingSince: Date?
    var updatedAt: Date
    var url: URL?
}

/// Something that happened on the board.
struct TeamEvent: Identifiable, Hashable {
    enum Style: Hashable {
        /// Words a teammate wrote (a handoff note, a review): a bubble.
        case message
        /// Something it did (claimed, opened a PR, merged): a centred line.
        case status
    }

    let id: String
    var at: Date
    var style: Style
    /// Who did it ("you" too); nil when the extension could not tell.
    var actor: String?
    /// Who a message is for, when it names someone.
    var to: String?
    var item: String?
    /// The message itself, or what was done ("claimed", "opened PR #44").
    var text: String
    /// A message asking you to decide (approve a merge): it carries the buttons until answered.
    var asksYou = false
    var answered: String?
}

/// An arrow in Now: one teammate held up by another.
struct TeamEdge: Identifiable, Hashable {
    let from: String
    let to: String
    var label: String
    var ref: String
    var since: Date?
    /// Items between the same two (the label names the newest).
    var count: Int
    var id: String { from + ">" + to }
}

struct TeamBoard: Hashable {
    var members: [TeamMember] = []
    var activity: [String: TeamActivity] = [:]
    var items: [TeamItem] = []
    var events: [TeamEvent] = []
    var updatedAt = Date()

    static let empty = TeamBoard()

    func member(_ id: String?) -> TeamMember? { members.first { $0.id == id } }
    func item(_ id: String?) -> TeamItem? { items.first { $0.id == id } }
    func activity(of id: String) -> TeamActivity { activity[id] ?? .offline }

    /// Open items whose next step is someone else's, one arrow per pair (the newest names it).
    var edges: [TeamEdge] {
        var out: [String: TeamEdge] = [:]
        for i in items.sorted(by: { ($0.waitingSince ?? $0.updatedAt) > ($1.waitingSince ?? $1.updatedAt) }) {
            guard i.state == .open, let from = i.heldUp, let to = i.waitingOn, from != to,
                  member(from) != nil, member(to) != nil else { continue }
            let key = from + ">" + to
            if out[key] != nil { out[key]!.count += 1; continue }
            out[key] = TeamEdge(from: from, to: to, label: i.waitLabel ?? i.stage, ref: i.ref, since: i.waitingSince, count: 1)
        }
        return out.values.sorted { $0.id < $1.id }
    }

    /// Items a teammate has to act on.
    func queue(of id: String) -> [TeamItem] { items.filter { $0.state == .open && $0.waitingOn == id } }
}

/// The Team view's model. For now it plays the sample board while a Team view is on screen; the bridge's board
/// replaces it once extensions can send one.
@Observable
@MainActor
final class TeamModel {
    static let shared = TeamModel()

    private(set) var board = TeamBoard.empty
    /// Sample data: actions only change this board, they reach no agent.
    private(set) var isSample = true
    var selectedItem: String?
    /// The teammate whose activity the feed shows (nil: everyone).
    var focus: String?

    @ObservationIgnored private var script: Task<Void, Never>?
    @ObservationIgnored private var viewers = 0
    /// The sample's next scripted step (it pauses while no Team view is on screen).
    @ObservationIgnored private var nextStep = 0

    init() {
        board = SampleTeam.board(now: Date())
        selectedItem = "44"
    }

    func appeared() {
        viewers += 1
        if viewers == 1 { play() }
    }

    func disappeared() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { script?.cancel(); script = nil }
    }

    /// The sample from the top: its starting board, then a minute of the team at work, a step every few seconds.
    func replay() {
        script?.cancel(); script = nil
        withAnimation(Motion.layout) {
            board = SampleTeam.board(now: Date())
            selectedItem = "44"
        }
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

    func answer(_ eventID: String, approve: Bool) {
        guard let e = board.events.firstIndex(where: { $0.id == eventID }) else { return }
        let ev = board.events[e]
        withAnimation(Motion.layout) {
            board.events[e].answered = approve ? "approved" : "denied"
            board.events[e].asksYou = false
            post(.status, actor: TeamMember.you, item: ev.item, text: approve ? String(localized: "approved") : String(localized: "declined"))
            if let i = board.items.firstIndex(where: { $0.id == ev.item }) {
                board.items[i].waitingOn = approve ? ev.actor : board.items[i].owner
                board.items[i].heldUp = nil
                board.items[i].waitingSince = Date()
            }
            if case .needsYou(let n) = board.activity(of: TeamMember.you) { board.activity[TeamMember.you] = .needsYou(count: max(0, n - 1)) }
            if let a = ev.actor { board.activity[a] = approve ? TeamActivity.working(ref: board.item(ev.item)?.ref, subagents: 0) : TeamActivity.idle(queued: board.queue(of: a).count) }
        }
        guard approve, let actor = ev.actor, let itemID = ev.item else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard let self else { return }
            withAnimation(Motion.layout) {
                if let i = self.board.items.firstIndex(where: { $0.id == itemID }) {
                    self.board.items[i].state = .merged
                    self.board.items[i].stage = String(localized: "Merged")
                    self.board.items[i].waitingOn = nil
                    self.board.items[i].updatedAt = Date()
                }
                self.post(.status, actor: actor, item: itemID, text: String(localized: "merged"))
                self.board.activity[actor] = .idle(queued: self.board.queue(of: actor).count)
            }
        }
    }

    /// A message from you to one teammate, about an item or not. (With the bridge: continues that agent's
    /// conversation on the item, or starts one.)
    func send(_ text: String, to agent: String, about item: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        withAnimation(Motion.layout) {
            post(.message, actor: TeamMember.you, to: agent, item: item, text: t)
            board.activity[agent] = .working(ref: board.item(item)?.ref, subagents: 0)
        }
    }

    /// Start Work: a teammate takes an item. (With the bridge: a new conversation with the prompt.)
    func start(_ itemID: String, with agent: String) {
        guard let i = board.items.firstIndex(where: { $0.id == itemID }) else { return }
        withAnimation(Motion.layout) {
            board.items[i].owner = agent
            board.items[i].waitingOn = agent
            board.items[i].heldUp = nil
            board.items[i].updatedAt = Date()
            post(.status, actor: TeamMember.you, to: agent, item: itemID, text: String(localized: "started work for \(board.member(agent)?.name ?? agent)"))
            board.activity[agent] = .working(ref: board.items[i].ref, subagents: 0)
        }
    }

    private func post(_ style: TeamEvent.Style, actor: String?, to: String? = nil, item: String?, text: String) {
        board.events.append(TeamEvent(id: UUID().uuidString, at: Date(), style: style, actor: actor, to: to, item: item, text: text))
        board.updatedAt = Date()
    }
}
