import Foundation
import Observation
import SwiftUI

// MARK: - Transcript items (reference types so streaming only re-renders one row)

@Observable
final class MessageItem: Identifiable {
    enum Role { case user, agent, thought }
    let id = UUID()
    let role: Role
    var text: String
    var images: [ImageSource] = []
    /// attached files (resource_link / resource blocks); Claude Code's replay writes them as "[@name](file://…)" text instead
    var files: [FileRef] = []
    var messageId: String?
    var synthetic = false
    /// On-device Chinese translation for completed Gemini `.thought` messages (Apple Translation framework).
    var translatedText: String?
    var isTranslating = false
    @ObservationIgnored var translatedSource: String?
    var hasVisibleContent: Bool {
        if !images.isEmpty || !files.isEmpty { return true }
        return text.contains { !$0.isWhitespace && !$0.isNewline }
    }
    init(role: Role, text: String, messageId: String?) {
        self.role = role; self.text = text; self.messageId = messageId
    }
}

enum ToolContent: Identifiable {
    case text(String)
    case diff(path: String, old: String?, new: String)
    case terminal(String)
    case image(ImageSource)
    var id: String {
        switch self {
        case .text(let s): return "t\(s.hashValue)"
        case .diff(let p, let o, let n): return "d\(p)\(o?.hashValue ?? 0)\(n.hashValue)"
        case .terminal(let t): return "x\(t)"
        case .image(let s): return "i\(s.hashValue)"
        }
    }
}

@Observable
final class ToolItem: Identifiable {
    let id = UUID()
    let toolCallId: String
    var title: String = "Tool"
    var kind: String = "other"
    var status: String = ""
    var content: [ToolContent] = []
    var locations: [String] = []
    var rawInput: JSON?
    var rawOutput: JSON?
    var autoApproved = false
    var name: String?
    /// cached +/- line counts over all its diff blocks (computing diffs in view bodies is expensive)
    var diffAdds = 0
    var diffDels = 0
    init(toolCallId: String) { self.toolCallId = toolCallId }

    var isStepsTool: Bool { (name ?? "").lowercased().contains("update_steps") || (name ?? "").lowercased().contains("update_plan") || (name ?? "").lowercased().contains("todo") }

    /// Lenient parser for agy's update_steps payload: finds the list of steps and their status.
    var checklist: [ChecklistStep] {
        guard let r = rawInput else { return [] }
        var arr: [JSON]? = nil
        for k in ["steps", "Steps", "items", "Items", "todos", "Todos", "tasks", "Tasks", "plan", "Plan"] { if let a = r[k]?.array { arr = a; break } }
        if arr == nil, let o = r.object { arr = o.values.first(where: { $0.array != nil })?.array }
        if arr == nil, let s = r["steps"]?.string ?? r["Steps"]?.string, let d = s.data(using: .utf8), let j = try? JSON.decode(d) { arr = j.array }
        return (arr ?? []).enumerated().compactMap { i, e in
            if let s = e.string { return ChecklistStep(index: i, title: s, status: "pending") }
            var title: String? = nil
            for k in ["title", "Title", "name", "Name", "description", "Description", "step", "Step", "content", "Content", "text", "summary", "Summary"] {
                if let s = e[k]?.string, !s.isEmpty { title = s; break }
            }
            guard let title else { return nil }
            var status = "pending"
            for k in ["status", "Status", "state", "State"] { if let s = e[k]?.string { status = ChecklistStep.normalize(s); break } }
            if e["done"]?.bool == true || e["completed"]?.bool == true || e["Done"]?.bool == true { status = "completed" }
            return ChecklistStep(index: i, title: title, status: status)
        }
    }

    func apply(_ u: JSON) {
        if let n = u["name"]?.string { name = n }
        if let t = u["title"]?.string, !t.isEmpty { title = t }
        if name == "ask_question", let q = (u["args"] ?? u["rawInput"])?["questions"]?[0]?["question"]?.string { title = String(localized: "Asked: \(q)") }
        else if let t = u["args"]?["toolSummary"]?.string, !t.isEmpty { title = t }
        else if title == "Tool", let n = u["name"]?.string { title = n.replacingOccurrences(of: "_", with: " ").capitalized }
        if rawInput == nil, let a = u["args"], !a.isNull { rawInput = a }
        if let k = u["kind"]?.string { kind = k }
        if let s = u["status"]?.string { status = s }
        if let c = u["content"]?.array {
            content = c.compactMap(ToolItem.parseContent)
            let blocks = diffs
            if !blocks.isEmpty {
                // Claude Code's final update sends one block per hunk, each with its context lines on both sides
                var add = 0, del = 0
                for d in blocks { let s = LineDiff.cached(old: d.old, new: d.new).stats; add += s.add; del += s.del }
                diffAdds = add; diffDels = del
            }
        }
        if let l = u["locations"]?.array {
            locations = l.compactMap { loc in
                guard let p = loc["path"]?.string else { return nil }
                if let line = loc["line"]?.int { return "\(p):\(line)" }
                return p
            }
        }
        if let r = u["rawInput"], !r.isNull { rawInput = r }
        if let r = u["rawOutput"], !r.isNull { rawOutput = r }
    }

    static func parseContent(_ c: JSON) -> ToolContent? {
        switch c["type"]?.string {
        case "diff":
            return .diff(path: c["path"]?.string ?? "", old: c["oldText"]?.string, new: c["newText"]?.string ?? "")
        case "terminal":
            return .terminal(c["terminalId"]?.string ?? "")
        case "content":
            let b = c["content"]
            if b?["type"]?.string == "text", let t = b?["text"]?.string { return .text(ToolItem.stripCommandPreamble(t)) }
            if let b, b["type"]?.string == "image", let image = ImageSource(block: b) { return .image(image) }
            if let t = b?["resource"]?["text"]?.string { return .text(t) }
            return nil
        default: return nil
        }
    }

    /// agy prefixes command output with "Created At / Completed At / Command exited… / Command output:".
    static func stripCommandPreamble(_ t: String) -> String {
        guard t.hasPrefix("Created At:"), let r = t.range(of: "Command output:\n") else { return t }
        let exit = t.range(of: "Command exited with code [0-9]+", options: .regularExpression).map { String(t[$0]) }
        let body = String(t[r.upperBound...]).replacingOccurrences(of: "\r\n", with: "\n")
        if let exit, !exit.hasSuffix(" 0") { return "[" + exit + "]\n" + body }
        return body
    }

    var firstDiff: (path: String, old: String?, new: String)? {
        for c in content { if case .diff(let p, let o, let n) = c { return (p, o, n) } }
        return nil
    }

    var diffs: [(path: String, old: String?, new: String)] {
        content.compactMap { if case .diff(let p, let o, let n) = $0 { return (p, o, n) }; return nil }
    }

    var images: [ImageSource] {
        content.compactMap { if case .image(let s) = $0 { return s }; return nil }
    }

    /// The file an edit / delete / move changed: its diff's, else its first location without the line.
    var editedPath: String? {
        if let p = firstDiff?.path, !p.isEmpty { return p }
        guard let l = locations.first else { return nil }
        if let r = l.range(of: ":\\d+$", options: .regularExpression) { return String(l[..<r.lowerBound]) }
        return l
    }

    var commandPreview: String? {
        guard let r = rawInput else { return nil }
        for k in ["command", "CommandLine", "cmd", "commandLine", "code", "query", "url", "path", "file_path", "AbsolutePath", "pattern"] {
            if let s = r[k]?.string, !s.isEmpty { return s }
        }
        return nil
    }
}

struct ChecklistStep: Identifiable, Hashable {
    var id: Int { index }
    let index: Int
    let title: String
    let status: String   // pending | in_progress | completed
    static func normalize(_ s: String) -> String {
        let l = s.lowercased()
        if ["completed", "complete", "done", "finished", "success", "succeeded"].contains(where: { l.contains($0) }) { return "completed" }
        if ["progress", "running", "active", "current", "doing", "started"].contains(where: { l.contains($0) }) { return "in_progress" }
        return "pending"
    }
}

struct PlanEntry: Identifiable, Hashable {
    let id = UUID()
    let content: String
    let status: String
    let priority: String
}

@Observable
final class PlanItem: Identifiable {
    let id = UUID()
    var entries: [PlanEntry] = []
    var markdown: String?
    var path: String?
}

@Observable
final class NoticeItem: Identifiable {
    let id = UUID()
    let severity: String
    let title: String
    let detail: String?
    init(severity: String, title: String, detail: String?) { self.severity = severity; self.title = title; self.detail = detail }

    convenience init(update u: JSON) {
        let severity = u["severity"]?.string ?? "info"
        // the bridge's mark where it left older history out; its own words are English only
        if u["_meta"]?["leash"]?["historyTruncated"]?.bool == true {
            self.init(severity: severity, title: String(localized: "Earlier history not shown"),
                      detail: String(localized: "Open the conversation on the computer to see all of it."))
        } else {
            self.init(severity: severity, title: u["title"]?.string ?? String(localized: "Notice"), detail: u["description"]?.string)
        }
    }
}

/// Per-turn numbers the bridge measures: tokens, speed, duration.
struct TurnStats: Identifiable {
    let id = UUID()
    let inputTokens: Int?
    let outputTokens: Int?
    let thoughtTokens: Int?
    let cachedTokens: Int?
    let durationMs: Int?
    let ttftMs: Int?
    let tokensPerSecond: Double?
    let model: String?
    let effort: String?
    let stopReason: String?

    init(_ u: JSON) {
        let us = u["usage"]
        inputTokens = us?["inputTokens"]?.int
        outputTokens = us?["outputTokens"]?.int
        thoughtTokens = us?["thoughtTokens"]?.int
        cachedTokens = us?["cachedReadTokens"]?.int
        durationMs = u["durationMs"]?.int
        ttftMs = u["ttftMs"]?.int
        tokensPerSecond = u["tokensPerSecond"]?.double
        model = u["model"]?.string
        effort = u["effort"]?.string
        stopReason = u["stopReason"]?.string
    }
}

/// A subagent the agent launched (Claude Code's Agent tool), run as a child session (ACP subagents RFD). The bridge
/// files the child's updates under the root conversation tagged `_meta.leash.subagent`; they land in `entries`.
@Observable
final class SubagentItem: Identifiable {
    let id = UUID()
    let sessionId: String
    var title: String?
    /// The subagent_update `description`: claude-agent-acp puts the agent type there ("Explore", "claude", …).
    var agentType: String?
    /// running | idle | requires_action | unknown (a session is idle until reported otherwise; unknown until any report)
    var state = "unknown"
    var stopReason: String?
    var model: String?
    /// The child's own transcript: the parent's prompt (as a .user message), thoughts, tools, notes, its reply, nested subagents.
    var entries: [ChatEntry] = []
    /// Measured only while watching live (a replay has no timestamps).
    var startedAt: Date?
    var endedAt: Date?
    @ObservationIgnored var planItem: PlanItem?
    /// Messages this child sent to its own children: their chunks are not part of its prompt.
    @ObservationIgnored var outgoing: Set<String> = []
    init(sessionId: String) { self.sessionId = sessionId }

    var isRunning: Bool { state == "running" || state == "requires_action" }
    var needsAction: Bool { state == "requires_action" }
    var displayTitle: String { (title?.isEmpty == false ? title : nil) ?? agentType ?? String(localized: "Agent") }

    /// The child's work as one activity group (no user prompt), for the live line and the step count.
    var activity: ActivityGroup {
        ActivityGroup(id: id, steps: entries.filter { if case .message(let m) = $0 { return m.role != .user }; if case .tool = $0 { return true }; if case .subagent = $0 { return true }; return false })
    }
    var stepCount: Int { let a = activity; return a.visibleTools.count + a.subagents.count }

    /// "Explore · Fable 5.2 · Running git status…" while it runs, "Explore · 42 steps · 1m 3s" once done.
    var secondaryLine: String {
        var parts: [String] = []
        if let t = agentType, !t.isEmpty, t != title { parts.append(t) }
        if isRunning {
            if let m = model { parts.append(m) }
            parts.append(needsAction ? String(localized: "Needs approval") : activity.liveAction)
        } else {
            let n = stepCount
            parts.append(n == 1 ? String(localized: "1 step") : String(localized: "\(n) steps"))
            if let a = startedAt, let b = endedAt { parts.append(durationText(b.timeIntervalSince(a).rounded())) }
            if stopReason == "cancelled" { parts.append(String(localized: "Stopped")) }
        }
        return parts.joined(separator: " · ")
    }

    /// This child and every subagent nested in it (their requests show in its view).
    var lineage: Set<String> {
        var ids: Set<String> = [sessionId]
        for e in entries { if case .subagent(let s) = e { ids.formUnion(s.lineage) } }
        return ids
    }

    /// subagent_update: patch semantics (an absent key leaves the value, null clears it).
    func applyAnnouncement(_ u: JSON, live: Bool) {
        if let t = u["title"] { title = t.string }
        if let d = u["description"] { agentType = d.string }
        if let st = u["state"], let s = st["state"]?.string {
            let wasRunning = isRunning
            state = s
            stopReason = st["stopReason"]?.string
            if live, wasRunning, !isRunning { endedAt = Date() }
            if live, !wasRunning, isRunning { startedAt = Date(); endedAt = nil }
        }
    }

    func appendText(role: MessageItem.Role, block: JSON, messageId: String?) {
        if case .message(let last)? = entries.last, last.role == role, last.messageId == messageId,
           ChatStore.merge(block, type: block["type"]?.string, into: last, synthetic: false) { return }
        if let item = ChatStore.newMessage(role: role, block: block, messageId: messageId) { entries.append(.message(item)) }
    }

    /// session_message: the parent's prompt to this child becomes its first (user) message; other directions are skipped.
    func applySessionMessage(_ u: JSON) {
        guard let mid = u["messageId"]?.string else { return }
        if let from = u["senderSessionId"]?.string, from == sessionId { outgoing.insert(mid); return }
        guard u["recipientSessionId"]?.string == sessionId || u["recipientSessionId"] == nil else { return }
        guard let blocks = u["content"]?.array else { return }
        let text = blocks.compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }.joined(separator: "\n")
        let images = blocks.compactMap { $0["type"]?.string == "image" ? ImageSource(block: $0) : nil }
        if let m = prompt(mid) { m.text = text; m.images = images; return }
        // in order: the parent can message the same child again later
        let item = MessageItem(role: .user, text: text, messageId: mid)
        item.images = images
        entries.append(.message(item))
    }

    func applySessionMessageChunk(_ u: JSON) {
        guard let mid = u["messageId"]?.string, !outgoing.contains(mid), let block = u["content"] else { return }
        if let m = prompt(mid) { _ = ChatStore.merge(block, type: block["type"]?.string, into: m, synthetic: false); return }
        if let m = ChatStore.newMessage(role: .user, block: block, messageId: mid) { entries.append(.message(m)) }
    }

    private func prompt(_ mid: String) -> MessageItem? {
        for e in entries { if case .message(let m) = e, m.role == .user, m.messageId == mid { return m } }
        return nil
    }
}

enum ChatEntry: Identifiable {
    case message(MessageItem)
    case tool(ToolItem)
    case plan(PlanItem)
    case notice(NoticeItem)
    case stats(TurnStats)
    case subagent(SubagentItem)
    var id: UUID {
        switch self {
        case .message(let m): return m.id
        case .tool(let t): return t.id
        case .plan(let p): return p.id
        case .notice(let n): return n.id
        case .stats(let s): return s.id
        case .subagent(let s): return s.id
        }
    }
}

// MARK: - Display model: one collapsible activity group per agent turn

struct ActivityGroup: Identifiable {
    let id: UUID
    var steps: [ChatEntry] = []          // thoughts, tools, interim agent notes (.message with role .agent)
    var stats: TurnStats?
    var live = false
    var answerFollows = false            // a message streams right after this (live) group
    var planEntries: [PlanEntry] = []

    var tools: [ToolItem] { steps.compactMap { if case .tool(let t) = $0 { return t }; return nil } }
    var subagents: [SubagentItem] { steps.compactMap { if case .subagent(let s) = $0 { return s }; return nil } }
    var visibleTools: [ToolItem] { tools.filter { !$0.isStepsTool } }

    var hasVisibleSteps: Bool {
        steps.contains {
            switch $0 {
            case .tool(let t): return !t.isStepsTool
            case .subagent: return true
            case .message(let m): return m.role == .agent || (m.role == .thought && m.hasVisibleContent)
            default: return false
            }
        }
    }

    var checklist: [ChecklistStep] {
        if let t = tools.last(where: { $0.isStepsTool }) { let c = t.checklist; if !c.isEmpty { return c } }
        return planEntries.enumerated().map { ChecklistStep(index: $0.offset, title: $0.element.content, status: ChecklistStep.normalize($0.element.status)) }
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
        if clauses.isEmpty { return steps.isEmpty ? "" : String(localized: "Thought it through") }
        let sep = String(localized: "summary.separator", defaultValue: ", ")
        let more = clauses.count - 3
        let shown = clauses.prefix(3).joined(separator: sep) + (more > 0 ? String(localized: " +\(more) more") : "")
        return shown.prefix(1).uppercased() + shown.dropFirst()
    }

    /// What the agent is doing right now (for the live sub-line).
    var liveAction: String {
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
                let blocks = t.diffs
                byPath[p] = File(path: p, tools: [], created: t.kind == "edit" && !blocks.isEmpty && blocks.allSatisfy { ($0.old ?? "").isEmpty })
            }
            byPath[p]!.tools.append(t)
            byPath[p]!.adds += t.diffAdds
            byPath[p]!.dels += t.diffDels
            byPath[p]!.deleted = t.kind == "delete"
        }
        guard !order.isEmpty else { return nil }
        id = g.id.derived(3)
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

    /// The steps ran a git commit (the agent's own, or one it was asked for).
    static func ranCommit(_ steps: [ChatEntry]) -> Bool {
        // "git commit", "git -C repo commit", "git -c k=v commit"; not "git commit-tree"
        tools(steps).contains { t in
            t.kind == "execute" && (t.commandPreview ?? t.title).range(of: #"\bgit(\s+-[cC]\s+\S+|\s+--?[a-z][\w-]*(=\S+)?)*\s+commit(\s|$)"#, options: .regularExpression) != nil
        }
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

enum DisplayItem: Identifiable {
    case user(MessageItem)
    case activity(ActivityGroup)
    case segment(StepSegment)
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

/// The user's message drawn in the transcript the moment it is sent, until the bridge's echo of it arrives
/// and takes its place (same text, images and files, so the swap is invisible).
struct PendingEcho: Identifiable {
    let id = UUID()
    let item: MessageItem
    let sentAt = Date()
}

/// A message waiting on the bridge until the running turn ends; not in the transcript yet.
struct QueuedMessage: Identifiable, Hashable {
    let id: String
    let text: String
    let imageCount: Int
    var fileCount: Int = 0

    static func list(_ j: JSON?) -> [QueuedMessage] {
        (j?.array ?? []).compactMap { q in
            guard let id = q["id"]?.string else { return nil }
            return QueuedMessage(id: id, text: q["text"]?.string ?? "", imageCount: q["imageCount"]?.int ?? 0, fileCount: q["fileCount"]?.int ?? 0)
        }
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

// MARK: - Per-session transcript store

@Observable
@MainActor
final class ChatStore {
    let sessionId: String
    var agent: String = "agy"
    var cwd: String?
    var title: String?
    var entries: [ChatEntry] = []
    var running = false
    /// A "!" shell command from any device is running on the agent's host.
    var shellRunning = false
    var lastStopReason: String?
    var configOptions: [ConfigOption] = []
    var modes: [SessionMode] = []
    var currentMode: String?
    var commands: [AgentCommand] = []
    var usage: (used: Int, size: Int)?
    var autoApprove = false
    var turnStartedAt: Date?
    var attached = false
    var loading = false
    /// What went wrong with what is in the composer: a send refused before any turn started (the draft is back),
    /// a file that couldn't be attached or uploaded, a change the agent refused. Shown in the composer until
    /// dismissed or the next send; a turn that fails once running is a transcript notice instead.
    var composerError: String?
    /// The conversation couldn't be loaded; shown in place of the transcript (or under it) with Try Again.
    var loadError: String?
    /// Set while another client (Claude Code terminal / desktop app) has this conversation open: "cli", "claude-desktop", …
    var lockedBy: String?
    /// Text the bridge refused to send (conversation locked) or a queued message taken back; the composer puts it back.
    var unsentDraft: String?
    var unsentImages: [Data]?
    /// Messages sent mid-turn that wait on the bridge for the turn to end (agents without steering, or "interrupt and send").
    var queued: [QueuedMessage] = []
    /// The queued message just removed, offered back until the undo window ends or the queue moves on.
    var removedQueued: RemovedQueued?
    /// Its content, from the bridge's answer to the removal (nil: it had already gone out, or the removal failed).
    @ObservationIgnored var removedPrompt: Task<[JSON]?, Never>?
    func forgetRemovedQueued() {
        removedQueued = nil
        removedPrompt = nil
    }
    /// /btw questions asked on this phone, oldest first; kept until closed (not synced to other devices).
    var sideQuestions: [SideQuestion] = []
    /// Claude Code's /resume list on the computer shows this conversation (nil: not known yet).
    var listedInCli: Bool?
    func resolveSideQuestion(_ id: UUID, answer: String?, error: String?) {
        guard let i = sideQuestions.firstIndex(where: { $0.id == id }) else { return }
        sideQuestions[i].answer = answer
        sideQuestions[i].error = error
    }
    /// optimistic user bubble shown until the bridge echoes the user message
    var pendingEcho: PendingEcho?
    /// bumps on structural transcript changes (entries added/reset, tool status/diff updates) — NOT on text streaming chunks
    var structureVersion = 0
    @ObservationIgnored private var cachedDisplayItems: [DisplayItem]?
    @ObservationIgnored private var cachedDisplayKey: DisplayCacheKey?

    private struct DisplayCacheKey: Equatable {
        let structureVersion: Int
        let running: Bool
        let pendingEchoID: UUID?
        let expandedGroups: Set<UUID>
    }

    var expandedGroups: Set<UUID> = []
    var expandedSteps: Set<UUID> = []
    /// Checklists open by default while their turn is live and collapse when it finishes; per-turn toggles override each state.
    var collapsedLiveChecklists: Set<UUID> = []
    var expandedDoneChecklists: Set<UUID> = []

    func isChecklistExpanded(groupID: UUID, live: Bool) -> Bool {
        live ? !collapsedLiveChecklists.contains(groupID) : expandedDoneChecklists.contains(groupID)
    }

    func toggleChecklist(groupID: UUID, live: Bool) {
        if live {
            if !collapsedLiveChecklists.insert(groupID).inserted { collapsedLiveChecklists.remove(groupID) }
        } else {
            if !expandedDoneChecklists.insert(groupID).inserted { expandedDoneChecklists.remove(groupID) }
        }
    }
    @ObservationIgnored let liveGroupID = UUID()
    @ObservationIgnored var epoch: String?
    @ObservationIgnored var attaching = false
    @ObservationIgnored var reattachNeeded = false
    @ObservationIgnored var lastSeq = 0
    @ObservationIgnored private var toolIndex: [String: ToolItem] = [:]
    @ObservationIgnored private var planItem: PlanItem?
    /// Every subagent of this conversation by child session id, nested ones included (observed: a pushed
    /// subagent view finds its item again after a reattach rebuilt the transcript).
    private(set) var subIndex: [String: SubagentItem] = [:]
    func subagent(_ sessionId: String) -> SubagentItem? { subIndex[sessionId] }
    /// Subagents the main agent launched that still work, in launch order (nested ones show in their parent's view).
    var runningSubagents: [SubagentItem] { entries.compactMap { if case .subagent(let s) = $0, s.isRunning { return s }; return nil } }
    /// The optimistic bubble's item after the echo adopted it, and how many of the echo's image blocks it already shows.
    @ObservationIgnored private weak var adoptedEcho: MessageItem?
    @ObservationIgnored private var echoImagesToSkip = 0

    init(sessionId: String) { self.sessionId = sessionId }

    /// Fold the flat transcript into: user message → activity group → final answer → stats.
    /// Memoized on structural state so high-frequency text streaming & typing never re-fold the full history.
    func displayItems() -> [DisplayItem] {
        let key = DisplayCacheKey(
            structureVersion: structureVersion,
            running: running,
            pendingEchoID: pendingEcho?.id,
            expandedGroups: expandedGroups
        )
        if let cached = cachedDisplayItems, cachedDisplayKey == key {
            return cached
        }
        let built = buildDisplayItems()
        cachedDisplayItems = built
        cachedDisplayKey = key
        return built
    }

    private func buildDisplayItems() -> [DisplayItem] {
        var out: [DisplayItem] = []
        var group: ActivityGroup? = nil
        var answer: MessageItem? = nil
        /// the newest turn's changes (by index in `out`), and whether a commit ran in or after that turn
        var latestChanges: Int?
        var committedSince = false

        func demoteAnswer() {
            if let a = answer {
                if group == nil { group = ActivityGroup(id: a.id.derived(1)) }   // the message keeps its own id
                group!.steps.append(.message(a))
                answer = nil
            }
        }
        func flush(stats: TurnStats? = nil) {
            var changes: TurnChanges? = nil
            if var g = group {
                g.stats = stats ?? g.stats
                g.answerFollows = answer?.hasVisibleContent == true
                if g.live && !g.answerFollows && !expandedGroups.contains(g.id) {
                    out.append(contentsOf: liveTimeline(g))
                } else {
                    out.append(.activity(g))
                }
                if !g.live {
                    changes = TurnChanges(g)
                    let committed = TurnChanges.ranCommit(g.steps)
                    if changes != nil { committedSince = committed } else if committed { committedSince = true }
                }
            }
            if let a = answer { out.append(.answer(a)) }
            // answer, then what changed, then the stats line
            if let c = changes { latestChanges = out.count; out.append(.changes(c)) }
            group = nil; answer = nil
        }

        for e in entries {
            switch e {
            case .message(let m):
                switch m.role {
                case .user: flush(); out.append(.user(m))
                case .agent: demoteAnswer(); answer = m
                case .thought:
                    demoteAnswer()
                    if group == nil { group = ActivityGroup(id: m.id) }
                    group!.steps.append(e)
                }
            case .tool(let t):
                demoteAnswer()
                if group == nil { group = ActivityGroup(id: t.id) }
                group!.steps.append(e)
            case .subagent(let s):
                demoteAnswer()
                if group == nil { group = ActivityGroup(id: s.id) }
                group!.steps.append(e)
            case .plan(let p):
                if group == nil { group = ActivityGroup(id: p.id) }
                group!.planEntries = p.entries
                if p.markdown != nil { out.append(.planDoc(p)) }
            case .stats(let s):
                let st = s
                flush(stats: st)
                out.append(.stats(s))
            case .notice(let n):
                flush(); out.append(.notice(n))
            }
        }
        // While the optimistic bubble waits for its echo, nothing in `entries` belongs to the new turn yet: a live
        // group now would sit above the bubble and then jump below it when the echo lands.
        if running && pendingEcho == nil {
            // the trailing group (or a fresh one) is live; an answer streaming at the end stays visible
            if group == nil {
                let lastIsUser: Bool = { if case .user? = out.last { return true }; return false }()
                if lastIsUser || out.isEmpty || answer != nil { group = ActivityGroup(id: liveGroupID) }
            }
            group?.live = true
        }
        flush()
        if let i = latestChanges, !committedSince, case .changes(var c) = out[i] { c.canCommit = true; out[i] = .changes(c) }
        // the optimistic bubble is drawn as the transcript's last user row, so the echo can adopt it in place
        if let p = pendingEcho { out.append(.user(p.item)) }
        return out
    }

    /// A live turn reads as it happens: the header, then thoughts and interim agent messages in full with each run
    /// of tools/subagents between them folded to one expandable segment line. As soon as visible answer prose starts
    /// streaming (or when the turn ends), it folds back into the single activity header above the answer.
    private func liveTimeline(_ g: ActivityGroup) -> [DisplayItem] {
        var items: [DisplayItem] = [.activity(g)]
        var run: [ChatEntry] = []
        func flushRun(last: Bool) {
            guard let first = run.first else { return }
            let active = last && !g.answerFollows
            let listed = !StepRowModel.build(run).isEmpty
            // a run with nothing to list (only the steps tool) shows only while it is the current live one
            guard active || listed else { run = []; return }
            let busy: Bool = {
                switch run.last {
                case .tool(let t)?: return t.status == "in_progress" || t.status == "pending" || t.status.isEmpty
                case .subagent(let s)?: return s.isRunning
                default: return false
                }
            }()
            let seg = StepSegment(id: first.id.derived(2), steps: run)
            let liveAction = ActivityGroup(id: seg.id, steps: run, planEntries: g.planEntries).liveAction
            items.append(.segment(StepSegment(id: seg.id, steps: run, liveLine: active ? (busy || !listed ? liveAction : seg.summary) : nil)))
            run = []
        }
        for s in g.steps {
            if case .message(let m) = s {
                if m.role == .agent {
                    flushRun(last: false)
                    items.append(.answer(m))
                } else if m.role == .thought {
                    if m.hasVisibleContent {
                        flushRun(last: false)
                        items.append(.thought(m))
                    }
                }
            } else {
                run.append(s)
            }
        }
        flushRun(last: true)
        return items
    }

    func reset(events: [JSON]) {
        entries = []
        toolIndex = [:]
        planItem = nil
        subIndex = [:]
        for e in events { apply(e["update"] ?? .null) }
        if pendingEcho != nil { withoutAnimation { pendingEcho = nil } }
        adoptedEcho = nil; echoImagesToSkip = 0
        cachedDisplayItems = nil
        structureVersion += 1
    }

    /// `live`: just arrived over the socket (not a reattach catch-up), so a new user message animates in.
    func ingest(seq: Int, update: JSON, live: Bool = false) {
        guard seq > lastSeq else { return }
        lastSeq = seq
        let beforeCount = entries.count
        let structural = apply(update, live: live)
        if structural || entries.count != beforeCount {
            structureVersion += 1
        }
    }

    /// Apply a coalesced burst of streaming text updates in a single pass.
    func ingestBatch(_ batch: [(seq: Int, update: JSON)], live: Bool) {
        var changedStructure = false
        let beforeCount = entries.count
        for item in batch {
            guard item.seq > lastSeq else { continue }
            lastSeq = item.seq
            if apply(item.update, live: live) { changedStructure = true }
        }
        if changedStructure || entries.count != beforeCount {
            structureVersion += 1
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    var modelOption: ConfigOption? { configOptions.first { $0.category == "model" || $0.id == "model" } }
    var effortOption: ConfigOption? { configOptions.first { $0.category == "thought_level" || $0.id == "thought_level" } }
    var modeOption: ConfigOption? { configOptions.first { $0.category == "mode" || $0.id == "mode" } }

    /// True when the active model on this conversation is Gemini (used to gate on-device thought translation).
    var isGemini: Bool {
        Self.isGeminiModel(agent: agent, modelValue: modelOption?.current.string, modelName: modelOption?.currentName)
    }

    /// True when a specific turn's model (falling back to the active model) is Gemini.
    func isGeminiTurn(_ group: ActivityGroup) -> Bool {
        if let m = group.stats?.model, !m.isEmpty {
            return Self.isGeminiModel(agent: agent, modelValue: m, modelName: m)
        }
        return isGemini
    }

    static func isGeminiModel(agent: String, modelValue: String?, modelName: String?) -> Bool {
        let a = agent.lowercased()
        if a == "claude" || a == "codex" { return false }
        let combined = [modelValue, modelName].compactMap { $0?.lowercased() }.joined(separator: " ")
        if combined.contains("claude") || combined.contains("gpt") || combined.contains("codex")
            || combined.contains("oss") || combined.contains("opus") || combined.contains("sonnet")
            || combined.contains("haiku") || combined.contains("fable") {
            return false
        }
        if a == "agy" || a.contains("gemini") { return true }
        return combined.contains("gemini")
    }

    /// Optimistically reflect a choice before the agent confirms it.
    func setLocalConfigValue(_ id: String, _ value: JSON) {
        configOptions = configOptions.map { o in o.id == id ? o.with(current: value) : o }
    }

    func setConfigOptions(_ j: JSON?) {
        guard let arr = j?.array else { return }
        configOptions = arr.compactMap(ConfigOption.init)
        #if os(macOS)
        MacModelCatalog.shared.learn(from: self)
        #endif
    }

    /// available_commands_update's list (also in bridge/attach's result, which outlives the event log's trim).
    func setCommands(_ j: JSON?) {
        guard let arr = j?.array else { return }
        var seen = Set<String>()   // a name listed twice (project and user command) keeps its first
        commands = arr.compactMap { c in
            guard let raw = c["name"]?.string else { return nil }
            let n = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
            guard !n.isEmpty, seen.insert(n).inserted else { return nil }
            return AgentCommand(name: n, description: c["description"]?.string ?? "", hint: c["input"]?["hint"]?.string)
        }
    }

    func setModes(_ j: JSON?) {
        guard let j, !j.isNull else { return }
        modes = (j["availableModes"]?.array ?? []).compactMap { m in
            guard let id = m["id"]?.string else { return nil }
            return SessionMode(id: id, name: m["name"]?.string ?? id)
        }
        currentMode = j["currentModeId"]?.string
        #if os(macOS)
        MacModelCatalog.shared.learn(from: self)
        #endif
    }

    /// Adds one more block of the same message to `last`; false when the block starts a row of its own.
    nonisolated static func merge(_ block: JSON, type: String?, into last: MessageItem, synthetic: Bool) -> Bool {
        if type == "text", let t = block["text"]?.string {
            // Synthetic user blocks are separate prompt parts: join with a newline.
            if synthetic && last.role == .user && !last.text.isEmpty { last.text += "\n" + t } else { last.text += t }
            return true
        }
        if type == "image", let image = ImageSource(block: block) {
            last.images.append(image); return true
        }
        if type == "resource_link" || type == "resource", let f = FileRef(block: block) {
            if !last.files.contains(f) { last.files.append(f) }
            return true
        }
        return false
    }

    /// `echo`: a user message the bridge recorded (not a "!" shell entry) — it replaces `pendingEcho`;
    /// `live`: a new row created by it animates in (Motion.sent on the row).
    /// Returns true when the transcript's visible structure changed (a new row or a blank thought gaining content).
    @discardableResult
    private func appendText(role: MessageItem.Role, block: JSON, messageId: String?, synthetic: Bool, echo: Bool = false, live: Bool = false) -> Bool {
        let type = block["type"]?.string
        // The echo's first block adopts the optimistic bubble (same MessageItem, so the same row identity: a rise
        // still in flight just finishes). The echo usually lands within that rise, since the bridge records it on receipt.
        if echo, let pending = pendingEcho {
            adopt(pending.item, block: block, type: type, messageId: messageId, synthetic: synthetic)
            return true
        }
        if case .message(let last)? = entries.last, last.role == role, last.messageId == messageId {
            // later image blocks of an adopted echo are already on screen
            if type == "image", last === adoptedEcho, echoImagesToSkip > 0 { echoImagesToSkip -= 1; return false }
            let tracksVisibility = role == .thought || role == .agent
            let wasVisible = tracksVisibility ? last.hasVisibleContent : true
            if Self.merge(block, type: type, into: last, synthetic: synthetic) {
                return tracksVisibility && !wasVisible && last.hasVisibleContent
            }
        }
        guard let item = Self.newMessage(role: role, block: block, messageId: messageId) else { return false }
        item.synthetic = synthetic
        if echo && live {
            #if os(macOS)
            entries.append(.message(item))
            #else
            // a message nobody here was waiting for (sent at turn end from the queue, or from another device)
            withAnimation(Motion.layout) { entries.append(.message(item)) }
            #endif
        } else {
            entries.append(.message(item))
        }
        return true
    }

    /// A row for a block that starts a message; nil for a block type a message can't show.
    nonisolated static func newMessage(role: MessageItem.Role, block: JSON, messageId: String?) -> MessageItem? {
        let type = block["type"]?.string
        let item = MessageItem(role: role, text: "", messageId: messageId)
        if type == "text" { item.text = block["text"]?.string ?? "" }
        else if type == "image", let image = ImageSource(block: block) { item.images.append(image) }
        else if type == "resource_link" || type == "resource", let f = FileRef(block: block) { item.files.append(f) }
        else if type == "resource" { item.text = block["resource"]?["text"]?.string ?? "" }   // embedded text without a file uri
        else { return nil }
        return item
    }

    /// The optimistic bubble's item becomes the transcript row; the echo's text replaces its text (identical unless
    /// messages held on the bridge went out ahead of it), images it already shows are skipped (the bubble keeps its own
    /// bytes, so the echo's references to them are never fetched), files dedupe.
    private func adopt(_ item: MessageItem, block: JSON, type: String?, messageId: String?, synthetic: Bool) {
        item.messageId = messageId
        item.synthetic = synthetic
        echoImagesToSkip = item.images.count
        if type == "text", let t = block["text"]?.string { item.text = t }
        else if type == "image", echoImagesToSkip > 0 { echoImagesToSkip -= 1 }
        else if type == "resource" && FileRef(block: block) == nil { item.text = block["resource"]?["text"]?.string ?? item.text }
        else { _ = Self.merge(block, type: type, into: item, synthetic: synthetic) }
        adoptedEcho = item
        #if os(macOS)
        // AppKit's MacTranscriptList glides smoothly to the new live row on display link; avoid a fighting SwiftUI spring.
        withoutAnimation {
            pendingEcho = nil
            entries.append(.message(item))
        }
        #else
        // the bubble itself doesn't change; only the turn's live row, now below it, fades in
        withAnimation(Motion.layout) {
            pendingEcho = nil
            entries.append(.message(item))
        }
        #endif
    }

    @discardableResult
    func apply(_ u: JSON, live: Bool = false) -> Bool {
        if let child = u["_meta"]?["leash"]?["subagent"]?.string { applyChild(child, u, live: live); return true }
        let synthetic = u["_meta"]?["leash"]?["synthetic"]?.bool == true
        switch u["sessionUpdate"]?.string {
        case "subagent_update":
            announce(u, in: nil, live: live)
            return true
        case "user_message_chunk":
            // The bridge records its own echo of every prompt as synthetic (hub.mjs #echo); only "!" shell entries
            // (synthetic + shell) are not the user's message.
            let shell = u["_meta"]?["leash"]?["shell"]?.bool == true
            appendText(role: .user, block: u["content"] ?? .null, messageId: u["messageId"]?.string, synthetic: synthetic, echo: !shell, live: live)
            return false
        case "agent_message_chunk":
            return appendText(role: .agent, block: u["content"] ?? .null, messageId: u["messageId"]?.string, synthetic: false)
        case "agent_thought_chunk":
            return appendText(role: .thought, block: u["content"] ?? .null, messageId: u["messageId"]?.string, synthetic: false)
        case "tool_call":
            guard let id = u["toolCallId"]?.string else { return false }
            if let existing = toolIndex[id] { existing.apply(u); return true }
            let t = ToolItem(toolCallId: id)
            t.apply(u)
            toolIndex[id] = t
            entries.append(.tool(t))
            return true
        case "tool_call_update":
            guard let id = u["toolCallId"]?.string else { return false }
            if let t = toolIndex[id] { t.apply(u) } else {
                let t = ToolItem(toolCallId: id); t.apply(u); toolIndex[id] = t; entries.append(.tool(t))
            }
            return true
        case "plan":
            let p = planItem ?? newPlan()
            p.entries = (u["entries"]?.array ?? []).map { PlanEntry(content: $0["content"]?.string ?? "", status: $0["status"]?.string ?? "pending", priority: $0["priority"]?.string ?? "medium") }
            return true
        case "plan_update":
            let p = planItem ?? newPlan()
            let plan = u["plan"]
            if plan?["type"]?.string == "markdown" {
                p.markdown = plan?["content"]?.string; p.path = plan?["path"]?.string
            } else {
                p.entries = (plan?["entries"]?.array ?? []).map { PlanEntry(content: $0["content"]?.string ?? "", status: $0["status"]?.string ?? "pending", priority: $0["priority"]?.string ?? "medium") }
            }
            return true
        case "plan_removed":
            if let p = planItem { entries.removeAll { if case .plan(let x) = $0 { return x === p }; return false }; planItem = nil }
            return true
        case "config_option_update":
            setConfigOptions(u["configOptions"])
            return false
        case "current_mode_update":
            currentMode = u["currentModeId"]?.string
            return false
        case "session_info_update":
            if let t = u["title"]?.string { title = t }
            return false
        case "available_commands_update":
            setCommands(u["availableCommands"])
            return false
        case "usage_update":
            if let used = u["used"]?.int, let size = u["size"]?.int { usage = (used, size) }
            return false
        case "leash_turn_stats":
            entries.append(.stats(TurnStats(u)))
            return true
        case "leash_auto_approved":
            if let id = u["toolCallId"]?.string, let t = toolIndex[id] { t.autoApproved = true }
            return true
        case "notice":
            entries.append(.notice(NoticeItem(update: u)))
            return true
        default:
            return false
        }
    }

    /// subagent_update on the root (`parent` nil) or on a child: announces a subagent where it was launched, or updates it.
    private func announce(_ u: JSON, in parent: SubagentItem?, live: Bool) {
        guard let cid = u["sessionId"]?.string else { return }
        let s: SubagentItem
        if let known = subIndex[cid] { s = known } else {
            s = SubagentItem(sessionId: cid)
            subIndex[cid] = s
            if let parent { parent.entries.append(.subagent(s)) } else { entries.append(.subagent(s)) }
        }
        s.applyAnnouncement(u, live: live)
    }

    /// An update from a subagent's own session goes into its transcript, never the root's state.
    private func applyChild(_ cid: String, _ u: JSON, live: Bool) {
        let s: SubagentItem
        if let known = subIndex[cid] { s = known } else {
            // a trimmed log can start after the announcement: the first update places it here
            s = SubagentItem(sessionId: cid)
            subIndex[cid] = s
            entries.append(.subagent(s))
        }
        switch u["sessionUpdate"]?.string {
        case "agent_message_chunk": s.appendText(role: .agent, block: u["content"] ?? .null, messageId: u["messageId"]?.string)
        case "agent_thought_chunk": s.appendText(role: .thought, block: u["content"] ?? .null, messageId: u["messageId"]?.string)
        case "user_message_chunk": s.appendText(role: .user, block: u["content"] ?? .null, messageId: u["messageId"]?.string)
        case "session_message": s.applySessionMessage(u)
        case "session_message_chunk": s.applySessionMessageChunk(u)
        case "tool_call", "tool_call_update":
            guard let id = u["toolCallId"]?.string else { return }
            if let t = toolIndex[id] { t.apply(u); return }
            let t = ToolItem(toolCallId: id)
            t.apply(u)
            toolIndex[id] = t
            s.entries.append(.tool(t))
        case "subagent_update":
            announce(u, in: s, live: live)
        case "config_option_update":
            if let m = (u["configOptions"]?.array ?? []).compactMap(ConfigOption.init).first(where: { $0.category == "model" || $0.id == "model" }) { s.model = m.currentName }
        case "plan":
            let p = s.planItem ?? { let p = PlanItem(); s.planItem = p; s.entries.append(.plan(p)); return p }()
            p.entries = (u["entries"]?.array ?? []).map { PlanEntry(content: $0["content"]?.string ?? "", status: $0["status"]?.string ?? "pending", priority: $0["priority"]?.string ?? "medium") }
        case "notice":
            s.entries.append(.notice(NoticeItem(update: u)))
        default:
            break
        }
    }

    private func newPlan() -> PlanItem {
        let p = PlanItem()
        planItem = p
        entries.append(.plan(p))
        return p
    }
}
