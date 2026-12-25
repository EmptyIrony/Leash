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
    /// Earliest bridge event seq of this message (used to target "Undo to this point" unambiguously).
    var firstSeq: Int?
    var synthetic = false
    /// A user message's own id, made by the app that sent it.
    var promptId: String?
    /// A project sent it (a brief, task news for the coordinator, …), not the user from here: how it is shown differs.
    var project: ProjectNote?
    /// On-device Chinese translation for Gemini `.thought` messages (Apple Translation framework).
    var translatedText: String?
    var isTranslating = false
    var translatedSource: String?
    var hasVisibleContent: Bool {
        if !images.isEmpty || !files.isEmpty { return true }
        return text.contains { !$0.isWhitespace && !$0.isNewline }
    }

    /// Display text for a `.thought` message when Chinese translation is enabled.
    /// If an earlier completed paragraph prefix (`translatedSource`) has already been translated while newer
    /// paragraphs continue streaming into `text`, preserves the translated prefix and appends the untranslated
    /// streaming suffix with zero flicker.
    func displayedThoughtText(translate: Bool) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard translate, let translated = translatedText, !translated.isEmpty else { return trimmed }
        guard let source = translatedSource, !source.isEmpty else { return translated }
        if trimmed == source { return translated }
        if trimmed.hasPrefix(source) {
            let suffix = trimmed[source.endIndex...]
            if suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return translated }
            return translated + String(suffix)
        }
        return trimmed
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
    /// When it began, measured only while watching live (a replay has no timestamps).
    var startedAt: Date?
    var title: String = "Tool"
    var kind: String = "other"
    var status: String = ""
    var content: [ToolContent] = []
    var locations: [String] = []
    var rawInput: JSON?
    var rawOutput: JSON?
    var autoApproved = false
    var name: String?
    // The bridge's notes on the tool (`_meta.leash.tool`, over everything the agent sent for it): its diffs' +/- line
    // counts, the file it changed, whether it wrote that file from nothing, whether it ran a git commit.
    var diffAdds = 0
    var diffDels = 0
    var editedPath: String?
    var created = false
    var commit = false
    init(toolCallId: String) { self.toolCallId = toolCallId }

    var isUnfinished: Bool { status == "in_progress" || status == "pending" || status.isEmpty }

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

    func apply(_ u: JSON) { apply(u, leash: LeashMeta.orNil(u)) }

    /// One of the tool's events, with the `_meta.leash` its store already read (`LeashMeta.of`).
    func apply(_ u: JSON, leash: LeashMeta?) {
        if let n = u["name"]?.string { name = n }
        if let t = u["title"]?.string, !t.isEmpty { title = t }
        if name == "ask_question", let q = (u["args"] ?? u["rawInput"])?["questions"]?[0]?["question"]?.string { title = String(localized: "Asked: \(q)") }
        else if let t = u["args"]?["toolSummary"]?.string, !t.isEmpty { title = t }
        else if title == "Tool", let n = u["name"]?.string { title = n.replacingOccurrences(of: "_", with: " ").capitalized }
        if rawInput == nil, let a = u["args"], !a.isNull { rawInput = a }
        if let k = u["kind"]?.string { kind = k }
        if let s = u["status"]?.string { status = s }
        if let c = u["content"]?.array { content = c.compactMap(ToolItem.parseContent) }
        if let n = leash?.tool {
            diffAdds = n.adds
            diffDels = n.dels
            editedPath = n.editedPath
            created = n.created
            commit = n.commit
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
            if b?["type"]?.string == "text", let t = b?["text"]?.string { return .text(t) }
            if let b, b["type"]?.string == "image", let image = ImageSource(block: b) { return .image(image) }
            if let t = b?["resource"]?["text"]?.string { return .text(t) }
            return nil
        default: return nil
        }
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

/// A notice the bridge put in the log (`BridgeNotice`), worded here by its kind.
@Observable
final class NoticeItem: Identifiable {
    let id = UUID()
    /// info | warning | error
    let severity: String
    /// nil: one this build could not read (shown as a plain notice)
    let kind: NoticeKind?
    let title: String
    let detail: String?
    /// The context was compacted: drawn as a line across the conversation.
    let compaction: ContextCompaction?
    init(severity: String, kind: NoticeKind?, title: String, detail: String?, compaction: ContextCompaction? = nil) {
        self.severity = severity; self.kind = kind; self.title = title; self.detail = detail; self.compaction = compaction
    }

    convenience init(update u: JSON) {
        guard let n = try? u.decoded(as: BridgeNotice.self, what: "notice") else {
            self.init(severity: u["severity"]?.string ?? "error", kind: nil, title: String(localized: "Notice"), detail: u["description"]?.string)
            return
        }
        switch n.notice {
        case .historyTruncated:
            self.init(severity: n.severity.rawValue, kind: n.notice, title: String(localized: "Earlier history not shown"),
                      detail: String(localized: "Open the conversation on the computer to see all of it."))
        case .promptFailed:
            self.init(severity: n.severity.rawValue, kind: n.notice, title: String(localized: "Prompt failed"), detail: n.description)
        case .subagentFailed:
            self.init(severity: n.severity.rawValue, kind: n.notice, title: String(localized: "Subagent failed"), detail: n.description)
        case .contextCompacted:
            let title: String, detail: String?
            switch n.compaction?.cause {
            case .idle:
                title = String(localized: "Context compacted before its cache expired")
                detail = String(localized: "The conversation sat idle, so what came before is now a summary and your next message costs less. Details may be missing.")
            case .automatic:
                title = String(localized: "Context was full and has been compacted")
                detail = nil
            case .manual, nil:
                title = String(localized: "Context compacted")
                detail = nil
            }
            self.init(severity: n.severity.rawValue, kind: n.notice, title: title, detail: detail, compaction: n.compaction)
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
    let cachedWriteTokens: Int?
    let durationMs: Int?
    let generationMs: Int?
    let ttftMs: Int?
    let tokensPerSecond: Double?
    let model: String?
    let effort: String?
    let stopReason: String?
    let costUsd: Double?

    init(_ u: JSON) {
        let us = u["usage"]
        inputTokens = us?["inputTokens"]?.int
        outputTokens = us?["outputTokens"]?.int
        thoughtTokens = us?["thoughtTokens"]?.int
        cachedTokens = us?["cachedReadTokens"]?.int
        cachedWriteTokens = us?["cachedWriteTokens"]?.int
        durationMs = u["durationMs"]?.int
        generationMs = u["generationMs"]?.int
        ttftMs = u["ttftMs"]?.int
        tokensPerSecond = u["tokensPerSecond"]?.double
        model = u["model"]?.string
        effort = u["effort"]?.string
        stopReason = u["stopReason"]?.string
        costUsd = u["costUsd"]?.double
    }

    var cacheHitRate: Double? {
        let inp = inputTokens ?? 0
        let read = cachedTokens ?? 0
        let write = cachedWriteTokens ?? 0
        let total = inp + read + write
        guard total > 0 else { return nil }
        return Double(read) / Double(total)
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
    /// Per-subagent tool index so child toolCallIds never collide with root or sibling subagents.
    @ObservationIgnored var toolIndex: [String: ToolItem] = [:]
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
