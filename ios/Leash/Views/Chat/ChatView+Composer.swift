import SwiftUI

extension ChatView {
    /// Why a turn ended early, in words (ACP stop reasons); a failed turn's own notice says what went wrong.
    static func stopText(_ reason: String) -> String {
        switch reason {
        case "agent_exited": return String(localized: "Interrupted by restart")
        case "max_tokens": return String(localized: "Stopped: the reply hit its length limit")
        case "max_turn_requests": return String(localized: "Stopped: too many steps in one turn")
        case "refusal": return String(localized: "The agent declined to continue")
        default: return String(localized: "Stopped")   // cancelled, error, …
        }
    }

    static func canContinueStop(_ reason: String) -> Bool {
        reason == "agent_exited" || reason == "max_tokens" || reason == "max_turn_requests" || reason == "error"
    }

    static func lockText(_ by: String) -> String {
        switch by {
        case "cli": return String(localized: "Claude Code in a terminal on your computer is running a task in this conversation. It reopens here when that finishes.")
        case "claude-desktop": return String(localized: "The Claude desktop app is running a task in this conversation. It reopens here when that finishes.")
        case "antigravity": return String(localized: "The Antigravity desktop app is running a task in this conversation. It reopens here when that finishes.")
        default: return String(localized: "Another device is running a task in this conversation. It reopens here when that finishes.")
        }
    }

    /// Messages can be written and sent without a connection too; they go out later.
    var canWrite: Bool { model.canWrite(store) }
    var composerEnabled: Bool { model.isReady(store.agent) && store.attached }
}
