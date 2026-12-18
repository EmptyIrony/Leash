import Foundation

struct AgentUpdateStatus: Hashable {
    var state: String
    var message: String?
    var version: String?
    var previousVersion: String?
    var at: Date?

    var isInProgress: Bool { state == "updating" || state == "restarting" }

    static func parse(_ j: JSON?) -> AgentUpdateStatus? {
        guard let j, !j.isNull, let state = j["state"]?.string, !state.isEmpty else { return nil }
        return AgentUpdateStatus(
            state: state,
            message: j["message"]?.string,
            version: j["version"]?.string,
            previousVersion: j["previousVersion"]?.string,
            at: j["at"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
        )
    }
}

struct AgentInfo: Identifiable, Hashable {
    let id: String
    var label: String
    var state: String
    var error: String?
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
    /// Undo mode supported by this agent ("rewind" for in-place rewind, "fork" for per-turn branch, nil if unsupported).
    var undo: String? = nil
    /// Whether the agent supports ACP `session/fork` for branching a conversation.
    var fork = false
    /// Whether the bridge supports native CLI self-update (`bridge/updateAgent`) for this harness.
    var canUpdate = false
    /// Latest update lifecycle state reported by the bridge.
    var update: AgentUpdateStatus? = nil
    var canUndo: Bool { undo != nil }
    var isReady: Bool { state == "ready" }
    var isUpdating: Bool { update?.isInProgress == true }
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
