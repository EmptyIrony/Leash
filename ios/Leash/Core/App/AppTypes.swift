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

extension CallProblem {
    /// The bridge's failure of a call, worded from its kind; `agentName` is the app's name for its agent.
    func text(agentName: String?) -> String {
        let agent = agentName ?? self.agent ?? ""
        switch kind {
        case .unknownSession: return String(localized: "This conversation is no longer on the computer.")
        case .notAttached: return String(localized: "This conversation is not open on the bridge. Open it again and retry.")
        case .messageNotFound: return String(localized: "That message is no longer in the conversation.")
        case .imageNotAvailable: return String(localized: "This image is no longer available.")
        case .lockedElsewhere:
            let holder: String
            let e = self.holder?.entrypoint ?? ""
            switch e {
            case "cli": holder = String(localized: "Claude Code in a terminal")
            case "claude-desktop": holder = String(localized: "the Claude desktop app")
            case "": holder = String(localized: "another app")
            default: holder = e
            }
            return String(localized: "This conversation is busy in \(holder). Wait until it finishes.")
        case .changedElsewhere: return String(localized: "This conversation changed on another device. Reload it and try again.")
        case .agentWorking:
            if self.agent != nil { return String(localized: "\(agent) has a conversation running. Try again when it finishes.") }
            return String(localized: "The agent is working. Try again when the turn ends.")
        case .requestsPending: return String(localized: "Answer the waiting requests first.")
        case .shellRunning: return String(localized: "A shell command is already running in this conversation.")
        case .alreadySent: return String(localized: "The message was already sent.")
        case .reattach: return String(localized: "The conversation started over on the bridge. Open it again.")
        case .alreadyResolved: return String(localized: "This request was already answered.")
        case .agentNotReady:
            return ([String(localized: "\(agent) is not running.")] + [agentProblem?.text].compactMap { $0 }).joined(separator: "\n")
        case .agentRestarted: return String(localized: "The agent restarted. Try again.")
        case .agentExited: return String(localized: "The agent stopped. Try again once it is running.")
        case .timedOut: return String(localized: "The computer took too long to answer.")
        case .bridgeStopping: return String(localized: "The bridge is shutting down.")
        case .unsupported:
            switch feature {
            case .steering: return String(localized: "\(agent) cannot be steered while it works.")
            case .undoHere: return String(localized: "\(agent) cannot undo to this message.")
            case .fork: return String(localized: "\(agent) cannot fork conversations.")
            case .forkMidway: return String(localized: "\(agent) can only fork from the end of this conversation.")
            case .turbo: return String(localized: "\(agent) has no Turbo. Use its own permission modes.")
            case .orchestrator: return String(localized: "\(agent) has no Orchestrator setting.")
            case .sideQuestions: return String(localized: "\(agent) cannot answer side questions.")
            case .nativeUpdate: return String(localized: "\(agent) cannot update itself.")
            case .phoneUse, nil: return String(localized: "\(agent) cannot use Phone Use.")
            case .workspace: return String(localized: "\(agent) cannot use a remote workspace.")
            }
        case .cannotResume: return String(localized: "\(agent) cannot open earlier conversations.")
        case .unknownAgent: return String(localized: "The bridge has no agent called \(agent).")
        case .rewindRefused:
            switch rewind {
            case .busy: return String(localized: "The agent is busy. Wait until the turn finishes.")
            case .backgroundWork: return String(localized: "Background tasks or subagents are still running.")
            case .providerRefused: return String(localized: "The agent refused to rewind this conversation.")
            case .refused, nil: return String(localized: "The agent would not rewind.")
            }
        case .noCheckpoint: return String(localized: "No snapshot of the files was kept for this message, so its file changes cannot be undone.")
        case .outsideHome: return String(localized: "Only files in the home folder can be opened.")
        case .notAFile: return String(localized: "This is a folder, not a file.")
        case .fileTooLarge:
            return String(localized: "The file is too large (\(FileRef.sizeText(size ?? 0)); the limit is \(FileRef.sizeText(limit ?? 0))).")
        case .fileNotFound: return String(localized: "No such file: \(path ?? "")")
        case .fileUnreadable: return String(localized: "Could not read \(path ?? "") (\(io ?? "")).")
        case .uploadFailed: return String(localized: "The file did not arrive on the computer. Try again.")
        case .noThread: return String(localized: "This thread no longer exists.")
        case .alreadyInThread: return String(localized: "That conversation is already in a thread.")
        case .nobodyHolds: return String(localized: "Nobody holds this thread. Hand it to an agent.")
        case .handOverUnderway: return String(localized: "A hand-over of this thread is under way. Wait for it to finish.")
        case .threadDone: return String(localized: "This thread is done. Reopen it first.")
        case .alreadyHolds: return String(localized: "\(agent) holds it already.")
        case .needsFolder: return String(localized: "\(agent) works on another computer: say which folder there has this project.")
        case .noConversationYet: return String(localized: "\(agent) has no conversation in this thread yet.")
        case .noSchedule: return String(localized: "This schedule no longer exists.")
        case .scheduleStarting: return String(localized: "It is starting already.")
        case .nothingToApprove: return String(localized: "Nothing in this thread waits for approval.")
        case .noProject: return String(localized: "This project no longer exists.")
        case .noTask: return String(localized: "This task no longer exists.")
        case .noReport: return String(localized: "This report no longer exists.")
        case .projectArchived: return String(localized: "This project is archived. Restore it first.")
        case .contextChanged: return String(localized: "The notes changed while you were editing them.")
        case .taskBusy: return String(localized: "The task is starting or changing hands. Try again in a moment.")
        case .worktreeUnmerged: return String(localized: "The worktree has work that is not merged yet.")
        case .mergeConflict: return String(localized: "The branch does not merge cleanly. Nothing was changed.")
        case .commandRunning: return String(localized: "A command is still running in the worktree: \(command ?? ""). Stop it or wait for it.")
        case .workspaceOffline: return String(localized: "The desktop workspace computer is offline. Open Leash there with Local Workspace enabled.")
        case .workspaceFolderNotAllowed: return String(localized: "Leash on that computer does not let agents work in \(path ?? "") yet. Add the folder there in Settings › Local › Allowed Folders.")
        }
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
    /// The project whose coordinator or task it is.
    var project: SessionProjectRef? = nil
    /// Desktop local workspace binding when this conversation works on a desktop client's local folder.
    var workspace: SessionWorkspaceRef? = nil

    var isLocalWorkspace: Bool { workspace != nil }

    var displayTitle: String {
        if let t = title, !t.isEmpty { return t }
        return String(localized: "Conversation \(String(id.prefix(8)))")
    }
    var folderName: String {
        let trimmed = cwd.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        guard !trimmed.isEmpty else { return "" }
        return trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? trimmed
    }

    /// True when `path` is Leash's task worktree root (`~/.leash/worktrees`) or inside it.
    static func isTaskWorktreePath(_ path: String) -> Bool {
        let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        guard parts.count >= 2 else { return false }
        for i in 0..<(parts.count - 1) {
            if parts[i].count == 6, parts[i + 1].count == 9,
               parts[i].lowercased() == ".leash",
               parts[i + 1].lowercased() == "worktrees" {
                return true
            }
        }
        return false
    }

    /// True when this conversation runs in a task worktree (`~/.leash/worktrees/...`).
    var isTaskWorktree: Bool { Self.isTaskWorktreePath(cwd) }

    /// True when the conversation list hides this row by default (active Team thread, active project, or a task worktree),
    /// keeping requests waiting on the user, the selected row, search, and "show thread sessions".
    func hiddenInConversationList(
        hiddenThreadSids: Set<String>,
        searching: Bool,
        showThreadSessions: Bool,
        selection: String? = nil
    ) -> Bool {
        guard !searching, !showThreadSessions, pendingCount == 0, id != selection else { return false }
        return hiddenThreadSids.contains(id) || livesInProject || isTaskWorktree
    }
}

extension SessionSummary {
    private static let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()
    private static let isoNoFrac = ISO8601DateFormatter()

    private static func date(_ ms: Double?) -> Date? { ms.map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// A listed conversation (the `sessions` push, session/list) as the screens keep it.
    init(_ e: SessionEntry) {
        self.init(id: e.sessionId, agent: e.agent, cwd: e.workspace?.root ?? e.cwd ?? "", title: e.title,
                  updatedAt: e.updatedAt.flatMap { Self.iso.date(from: $0) ?? Self.isoNoFrac.date(from: $0) },
                  running: e.running || e.subagents > 0, pendingCount: e.pending, lockedBy: e.lockedBy, lastStopReason: e.stopReason,
                  turnEndedAt: Self.date(e.turnEndedAt), seenAt: Self.date(e.seenAt), markedUnread: e.markedUnread,
                  threadId: e.thread?.id, thread: e.thread?.title, project: e.project, workspace: e.workspace)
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

/// A conversation to bring on screen (a Bark tap, the Live Activity): RootView routes to it.
struct OpenRequest: Equatable {
    let id = UUID()
    let sessionId: String
    /// a Team thread to show instead (Mac: a Team notification's click, leash://thread)
    var threadId: String? = nil
    /// a project, and a task in it, to show instead (a Projects notification, leash://project)
    var projectId: String? = nil
    var taskId: String? = nil
}
