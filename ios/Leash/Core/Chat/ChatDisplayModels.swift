import Foundation

// MARK: - Display model: one collapsible activity group per agent turn

struct ActivityGroup: Identifiable {
    let id: UUID
    var steps: [ChatEntry] = []          // thoughts, tools, interim agent notes (.message with role .agent)
    var stats: TurnStats?
    var turnModel: String?
    var live = false
    var answerFollows = false            // a message streams right after this (live) group
    var planEntries: [PlanEntry] = []
    /// A live group with nothing in it yet: the step above the user's message the agent is still at (ChatStore+Carried.swift)...
    var carried: CarriedStep?
    /// ...and the group that step is listed in.
    var carriedGroup: UUID?
    /// Above a message sent into the running turn: one of its steps still runs, so it is not done.
    var working = false

    var tools: [ToolItem] { steps.compactMap { if case .tool(let t) = $0 { return t }; return nil } }
    var subagents: [SubagentItem] { steps.compactMap { if case .subagent(let s) = $0 { return s }; return nil } }
    var visibleTools: [ToolItem] { tools.filter { !$0.isStepsTool } }

    var hasVisibleSteps: Bool {
        steps.contains {
            switch $0 {
            case .tool(let t): return !t.isStepsTool
            case .subagent: return true
            case .message(let m): return (m.role == .agent || m.role == .thought) && m.hasVisibleContent
            default: return false
            }
        }
    }

    var checklist: [ChecklistStep] {
        for s in steps.reversed() {
            if let c = Self.checklistSteps(from: s), !c.isEmpty { return c }
        }
        return planEntries.enumerated().map { ChecklistStep(index: $0.offset, title: $0.element.content, status: ChecklistStep.normalize($0.element.status)) }
    }

    static func checklistSteps(from entry: ChatEntry) -> [ChecklistStep]? {
        switch entry {
        case .tool(let t) where t.isStepsTool:
            let c = t.checklist
            return c.isEmpty ? nil : c
        case .plan(let p) where !p.entries.isEmpty:
            return p.entries.enumerated().map {
                ChecklistStep(index: $0.offset, title: $0.element.content, status: ChecklistStep.normalize($0.element.status))
            }
        default:
            return nil
        }
    }

    /// Hide stale unfinished plans on past turns (e.g. a 0/6 plan left behind after steering mid-turn or stopping).
    var visibleChecklist: [ChecklistStep] {
        let c = checklist
        if c.isEmpty || live { return c }
        return c.allSatisfy { $0.status == "completed" || $0.status == "skipped" } ? c : []
    }

    var failedCount: Int { visibleTools.filter { $0.status == "failed" }.count }

    /// "Explored 12 files, ran 6 commands, edited 3 files"
    var summary: String {
        let t = visibleTools
        var clauses: [String] = []
        let explored = t.filter { $0.kind == "read" || $0.kind == "search" }.count
        let ran = t.filter { $0.kind == "execute" }.count
        let edits = t.filter { ["edit", "delete", "move"].contains($0.kind) }
        let editedPaths = Set(edits.compactMap { $0.firstDiff?.path ?? $0.locations.first })
        let edited = editedPaths.isEmpty ? edits.count : editedPaths.count
        let browsed = t.filter { $0.kind == "fetch" }.count
        let other = t.count - explored - ran - edits.count - browsed
        let agents = subagents.count
        if agents > 0 { clauses.append(agents == 1 ? String(localized: "ran 1 agent") : String(localized: "ran \(agents) agents")) }
        if explored > 0 { clauses.append(explored == 1 ? String(localized: "explored 1 file") : String(localized: "explored \(explored) files")) }
        if ran > 0 { clauses.append(ran == 1 ? String(localized: "ran 1 command") : String(localized: "ran \(ran) commands")) }
        if edited > 0 { clauses.append(edited == 1 ? String(localized: "edited 1 file") : String(localized: "edited \(edited) files")) }
        if browsed > 0 { clauses.append(browsed == 1 ? String(localized: "browsed 1 page") : String(localized: "browsed \(browsed) pages")) }
        if other > 0 { clauses.append(other == 1 ? String(localized: "used 1 tool") : String(localized: "used \(other) tools")) }
        if clauses.isEmpty { return hasVisibleSteps ? String(localized: "Thought it through") : "" }
        let sep = String(localized: "summary.separator", defaultValue: ", ")
        let more = clauses.count - 3
        let shown = clauses.prefix(3).joined(separator: sep) + (more > 0 ? String(localized: " +\(more) more") : "")
        return shown.prefix(1).uppercased() + shown.dropFirst()
    }

    /// What the agent is doing right now (for the live sub-line).
    var liveAction: String {
        if let carried { return carried.action }
        if let last = steps.last {
            switch last {
            case .tool(let t) where t.status == "in_progress" || t.status == "pending" || t.status.isEmpty:
                switch t.kind {
                case "execute":
                    let cmd = t.commandPreview ?? t.title
                    return String(localized: "Running \(cmd)…")
                case "read":
                    let f = t.locations.first.map { ($0 as NSString).lastPathComponent } ?? String(localized: "file")
                    return String(localized: "Reading \(f)…")
                case "search": return String(localized: "Searching…")
                case "edit", "delete", "move":
                    let f = (t.firstDiff?.path ?? t.locations.first).map { ($0 as NSString).lastPathComponent } ?? String(localized: "file")
                    return String(localized: "Editing \(f)…")
                case "fetch": return String(localized: "Browsing…")
                default: return t.title + "…"
                }
            case .message(let m) where m.role == .thought:
                return String(localized: "Thinking…")
            case .subagent(let s) where s.isRunning:
                return s.displayTitle + ": " + (s.needsAction ? String(localized: "Needs approval") : s.activity.liveAction)
            default: break
            }
        }
        if let cur = checklist.first(where: { $0.status == "in_progress" }) { return cur.title }
        return String(localized: "Thinking…")
    }
}

/// What a finished turn did to files: its edit, delete and move tools (its subagents' too) by file, newest change last.
/// Counts add up the edits' own diffs, so a line written and then rewritten counts twice; a change made through a
/// shell command isn't seen.
struct TurnChanges: Identifiable {
    struct File: Identifiable {
        var id: String { path }
        let path: String
        var tools: [ToolItem]
        var adds = 0
        var dels = 0
        /// its first change wrote it from nothing
        var created = false
        /// its last change deleted it
        var deleted = false
        func relative(to cwd: String?) -> String {
            guard let cwd, !cwd.isEmpty else { return path }
            let base = cwd.hasSuffix("/") ? cwd : cwd + "/"
            return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
        }
    }
    let id: UUID
    let files: [File]
    let adds: Int
    let dels: Int
    /// The newest turn that changed files, with no commit run since: it can ask the agent to commit them.
    var canCommit = false

    init?(_ g: ActivityGroup) {
        var order: [String] = []
        var byPath: [String: File] = [:]
        // a failed, refused or never-finished edit changed nothing
        for t in Self.tools(g.steps) where ["edit", "delete", "move"].contains(t.kind) && !["failed", "pending", "in_progress"].contains(t.status) {
            guard let p = t.editedPath else { continue }
            if byPath[p] == nil {
                order.append(p)
                byPath[p] = File(path: p, tools: [], created: t.created)
            }
            byPath[p]!.tools.append(t)
            byPath[p]!.adds += t.diffAdds
            byPath[p]!.dels += t.diffDels
            byPath[p]!.deleted = t.kind == "delete"
        }
        guard !order.isEmpty else { return nil }
        id = g.id.derived(4)
        files = order.compactMap { byPath[$0] }
        adds = files.reduce(0) { $0 + $1.adds }
        dels = files.reduce(0) { $0 + $1.dels }
    }

    /// Every tool of these steps, a subagent's (and its subagents') included.
    static func tools(_ steps: [ChatEntry]) -> [ToolItem] {
        steps.flatMap { e -> [ToolItem] in
            switch e {
            case .tool(let t): return [t]
            case .subagent(let s): return tools(s.entries)
            default: return []
            }
        }
    }

    /// The steps ran a git commit that finished (the agent's own, or one it was asked for): the bridge's note on each tool.
    static func ranCommit(_ steps: [ChatEntry]) -> Bool {
        tools(steps).contains { $0.commit }
    }
}

/// A run of tools/subagents between thoughts or agent messages ("Explored 3 files, ran 2 commands").
struct StepSegment: Identifiable {
    let id: UUID
    let steps: [ChatEntry]
    var liveLine: String?                // the current action, on the run still going

    var summary: String { ActivityGroup(id: id, steps: steps).summary }
    var failedCount: Int { ActivityGroup(id: id, steps: steps).failedCount }
}

extension UUID {
    /// A second stable id from an entry's own, for a row built around it (a group, a segment), so the two never
    /// collide in one ForEach.
    func derived(_ salt: UInt8) -> UUID {
        var u = uuid
        u.15 ^= salt
        return UUID(uuid: u)
    }
}

/// A point-in-time plan/checklist snapshot emitted inline during a live turn whenever the agent creates or refreshes its plan.
struct LiveChecklist: Identifiable, Equatable {
    let id: UUID
    var steps: [ChecklistStep]
    var isLatest: Bool
}

enum DisplayItem: Identifiable {
    case user(MessageItem)
    case activity(ActivityGroup)
    case segment(StepSegment)
    case checklist(LiveChecklist)
    case thought(MessageItem)
    case answer(MessageItem)
    case stats(TurnStats)
    case notice(NoticeItem)
    case planDoc(PlanItem)
    case changes(TurnChanges)
    var id: UUID {
        switch self {
        case .user(let m), .thought(let m), .answer(let m): return m.id
        case .activity(let g): return g.id
        case .segment(let s): return s.id
        case .checklist(let c): return c.id
        case .stats(let s): return s.id
        case .notice(let n): return n.id
        case .planDoc(let p): return p.id
        case .changes(let c): return c.id
        }
    }
}

// MARK: - Session config (model / thinking level ...)

struct ConfigChoice: Identifiable, Hashable {
    var id: String { value }
    let value: String
    let name: String
    let description: String?
    let group: String?
}

struct ConfigOption: Identifiable, Hashable {
    let id: String
    let name: String
    let category: String?
    let type: String
    let current: JSON
    let choices: [ConfigChoice]

    init?(_ j: JSON) {
        guard let id = j["id"]?.string else { return nil }
        self.id = id
        name = j["name"]?.string ?? id
        category = j["category"]?.string
        type = j["type"]?.string ?? "select"
        current = j["currentValue"] ?? .null
        var out: [ConfigChoice] = []
        for o in j["options"]?.array ?? [] {
            if let group = o["group"]?.string ?? o["name"]?.string, let sub = o["options"]?.array {
                for s in sub {
                    if let v = s["value"]?.string { out.append(ConfigChoice(value: v, name: s["name"]?.string ?? v, description: s["description"]?.string, group: group)) }
                }
            } else if let v = o["value"]?.string {
                out.append(ConfigChoice(value: v, name: o["name"]?.string ?? v, description: o["description"]?.string, group: nil))
            }
        }
        choices = out
    }

    func with(current v: JSON) -> ConfigOption {
        ConfigOption(id: id, name: name, category: category, type: type, current: v, choices: choices)
    }

    init(id: String, name: String, category: String?, type: String, current: JSON, choices: [ConfigChoice]) {
        self.id = id; self.name = name; self.category = category; self.type = type; self.current = current; self.choices = choices
    }

    var currentName: String {
        let v = current.string ?? ""
        return choices.first { $0.value == v }?.name ?? v
    }
}

struct SessionMode: Identifiable, Hashable {
    let id: String
    let name: String
}

/// A message of the user's the bridge has not confirmed (Outbox), drawn after the transcript. Its echo takes its place
/// (same text, images and files, so the swap is invisible).
struct OutgoingMessage: Identifiable, Hashable {
    enum Note {
        /// On its way.
        case sending
        /// No link: it goes out by itself later.
        case waiting
        /// It does not go out by itself any more.
        case notSent
        /// Nobody can say whether it was sent.
        case unsure
    }

    let id: String
    let item: MessageItem
    let writtenAt: Date
    var note: Note
    /// It starts a turn the transcript has nothing of yet.
    var opensTurn = false

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.item === b.item && a.note == b.note && a.opensTurn == b.opensTurn }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(note); h.combine(opensTurn) }
}

/// A message waiting on the bridge until the running turn ends; not in the transcript yet.
struct QueuedMessage: Identifiable, Hashable {
    let id: String
    let text: String
    let imageCount: Int
    var fileCount: Int = 0
    /// The id its app gave it.
    var promptId: String?
}

extension QueuedMessage {
    /// A queue item from the bridge (`queue` push, `bridge/attach`).
    init(_ q: QueuedPrompt) {
        self.init(id: q.id, text: q.text, imageCount: q.imageCount, fileCount: q.fileCount, promptId: q.promptId)
    }
}

/// A queued message just removed from the queue tray: for a few seconds its row offers Undo (AppModel.removeQueued).
struct RemovedQueued: Equatable {
    let message: QueuedMessage
    /// Where it was in the queue.
    let index: Int
    /// Tells a later removal of the same message apart.
    let token = UUID()
}

/// A slash command the agent advertises (available_commands_update), or one Leash runs itself (/btw).
struct AgentCommand: Identifiable, Hashable {
    var id: String { name }
    /// without the slash
    let name: String
    let description: String
    /// what it takes after the name ("pr-number"), when the agent says
    let hint: String?
}

/// A /btw side question: answered from the conversation's context by a throwaway fork; never part of the transcript.
struct SideQuestion: Identifiable, Equatable {
    let id = UUID()
    let question: String
    var answer: String?
    var error: String?
    var pending: Bool { answer == nil && error == nil }
}
