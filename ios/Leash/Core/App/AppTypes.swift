import Foundation

extension AgentUpdate {
    var isInProgress: Bool { state == .updating || state == .restarting }
    /// When it got to `state` (the bridge's clock).
    var date: Date { Date(timeIntervalSince1970: at / 1000) }
}

struct AgentInfo: Identifiable, Hashable {
    let id: String
    var label: String
    /// `down`, `starting`, `ready` (AgentState's raw value)
    var state: String
    /// Why it is down; the screens word it (AgentProblem.text).
    var error: AgentProblem? = nil
    var home: String?
    var name: String?
    var imageInput: Bool
    /// Supports mid-turn step-boundary steering ("Send Next") without cancelling in-flight tools.
    var steering = false
    /// Antigravity's "Turbo": the bridge approves every permission prompt. Claude Code has its own modes for that.
    var turbo = false
    /// /btw side questions (Claude Code: a throwaway fork on its host).
    var btw = false
    /// Takes the "phone" MCP server the bridge serves (Phone Use): the agent can operate the iPhone.
    var phoneUse = false
    /// Global Orchestrator toggle (Antigravity only; nil on agents without Orchestrator).
    var orchestrator: Bool? = nil
    /// How this agent undoes a turn (in place, or a branch); nil if it cannot.
    var undo: UndoMode? = nil
    /// Whether the agent supports ACP `session/fork` for branching a conversation.
    var fork = false
    /// Whether the bridge supports native CLI self-update (`bridge/updateAgent`) for this harness.
    var canUpdate = false
    /// Latest update lifecycle state reported by the bridge.
    var update: AgentUpdate? = nil
    var canUndo: Bool { undo != nil }
    var isReady: Bool { state == "ready" }
    var isUpdating: Bool { update?.isInProgress == true }
}

extension AgentInfo {
    /// The bridge's AgentSummary (ready, bridge/agents, the `agent` push) as the screens keep it.
    init(_ a: AgentSummary) {
        self.init(id: a.id, label: a.label, state: a.state.rawValue, error: a.error, home: a.home, name: a.name, imageInput: a.imageInput,
                  steering: a.steering, turbo: a.turbo, btw: a.btw, phoneUse: a.phoneUse, orchestrator: a.orchestrator, undo: a.undo,
                  fork: a.fork, canUpdate: a.canUpdate, update: a.update)
    }
}

extension AgentProblem {
    /// Why an agent is down, in words, then its own text (stderr lines, the bridge's setup hint) as it is.
    var text: String {
        let head: String
        switch kind {
        case .notInstalled: head = String(localized: "Not installed on the computer")
        case .startFailed: head = String(localized: "Could not start")
        case .exited:
            if let signal { head = String(localized: "Stopped by \(signal)") }
            else if let code { head = String(localized: "Exited with code \(Int(code))") }
            else { head = String(localized: "Exited") }
        }
        let lines = [head] + (install ?? []).map(\.text) + [detail].compactMap { $0 }.filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }
}

extension AgentInstall {
    /// One way to get a missing agent going; `run` (a shell command) is shown as it is.
    var text: String {
        switch missing {
        case .agyCli:
            return String(localized: "Install the Antigravity CLI and open a new terminal so PATH is refreshed, or set \"command\" to its full path.")
        case .jsRuntime:
            return String(localized: "This adapter runs on Bun, which this bridge build lacks: install Bun (https://bun.sh) or set LEASH_BUN.")
        case .claudeAdapter:
            return String(localized: "Claude Code adapter not found. Install it on the computer (needs the claude CLI, logged in): \(run ?? "")")
        case .codexAdapter:
            return String(localized: "Codex adapter not found. Install it on the computer (uses your Codex sign-in; without one, run codex login): \(run ?? "")")
        case .command:
            return String(localized: "Command \"\(command ?? "")\" not found: fix \"command\" in \(configPath ?? "")")
        }
    }
}

extension AgentUpdate {
    /// Why a native update failed (its `detail`, the CLI's own words, goes under it).
    var failureText: String {
        switch failure {
        case .cliNotFound: return String(localized: "Update failed: the CLI is not on the computer")
        case .timedOut: return String(localized: "Update failed: it took too long")
        case .restartFailed: return String(localized: "Updated, but it did not start again")
        case .restartTimedOut: return String(localized: "Updated, but restarting took too long")
        case .commandFailed, .error, nil: return String(localized: "Update failed")
        }
    }
}

struct SessionSummary: Identifiable, Hashable {
    var id: String
    var agent: String = "agy"
    var cwd: String
    var title: String?
    var updatedAt: Date?
    var running: Bool
    var pendingCount: Int
    /// open in another client right now ("cli", "claude-desktop", …); such sessions can't be opened here
    var lockedBy: String? = nil
    /// how the bridge's last turn here ended, and when (newer bridges; the Live Activity fills in a turn it missed)
    var lastStopReason: String? = nil
    var turnEndedAt: Date? = nil
    /// When it was last read on any device (the bridge's clock, as turnEndedAt), and whether it was marked unread by
    /// hand: the bridge keeps both (bridge/read), so the unread dot is the same on the phone and the Mac.
    var seenAt: Date? = nil
    var markedUnread: Bool = false
    /// The Team thread it belongs to (its id and title), when it is one agent's conversation in a thread.
    var threadId: String? = nil
    var thread: String? = nil

    var displayTitle: String {
        if let t = title, !t.isEmpty { return t }
        return String(localized: "Conversation \(String(id.prefix(8)))")
    }
    var folderName: String { (cwd as NSString).lastPathComponent }
}

extension SessionSummary {
    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static let isoNoFrac = ISO8601DateFormatter()

    private static func date(_ ms: Double?) -> Date? { ms.map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// A listed conversation (the `sessions` push, session/list) as the screens keep it.
    init(_ e: SessionEntry) {
        self.init(id: e.sessionId, agent: e.agent, cwd: e.cwd ?? "", title: e.title,
                  updatedAt: e.updatedAt.flatMap { Self.iso.date(from: $0) ?? Self.isoNoFrac.date(from: $0) },
                  running: e.running || e.subagents > 0, pendingCount: e.pending, lockedBy: e.lockedBy, lastStopReason: e.stopReason,
                  turnEndedAt: Self.date(e.turnEndedAt), seenAt: Self.date(e.seenAt), markedUnread: e.markedUnread,
                  threadId: e.thread?.id, thread: e.thread?.title)
    }
}

/// The subagent a request came from (the bridge files it under the root conversation).
struct SubagentRef: Hashable {
    let sessionId: String
    let title: String?
    let agentType: String?
    var label: String { [title, agentType == title ? nil : agentType].compactMap { $0 }.joined(separator: " · ") }
}

struct PendingRequest: Identifiable, Hashable {
    let key: String
    var agentId: String = "agy"
    let method: String
    let sessionId: String?
    let params: JSON
    var subagent: SubagentRef?
    /// when the agent asked (newer bridges)
    var createdAt: Date? = nil
    var id: String { key }
    var isPermission: Bool { method == "session/request_permission" }
    var toolTitle: String { params["toolCall"]?["title"]?.string ?? params["message"]?.string ?? String(localized: "Needs your input") }
}

extension PendingRequest {
    /// A request from the bridge (`AgentRequest`), with its loose ACP `params`.
    init(_ r: AgentRequest, params: JSON) {
        self.init(key: r.key, agentId: r.agentId, method: r.method.rawValue, sessionId: r.sessionId, params: params)
        subagent = r.subagent.map { SubagentRef(sessionId: $0.sessionId, title: $0.title, agentType: $0.description) }
        createdAt = Date(timeIntervalSince1970: r.createdAt / 1000)
    }
}

struct BrowseResult {
    let path: String
    let parent: String?
    let isGit: Bool
    let dirs: [String]
    let files: [String]
}

/// A conversation to bring on screen (a Bark tap, the Live Activity): RootView routes to it.
struct OpenRequest: Equatable {
    let id = UUID()
    let sessionId: String
    /// a Team thread to show instead (Mac: a Team notification's click, leash://thread)
    var threadId: String? = nil
}
