import Foundation

// The projects' protocol types (BridgeProtocol.swift) as the views read them: dates for the bridge's milliseconds, and
// words and symbols for its kinds. Colours are the views' (Views/Projects).

extension Project: Identifiable {}
extension ArchivedProject: Identifiable {}
extension ProjectTask: Identifiable {}
extension ProjectOutput: Identifiable {}
extension ProjectReportHead: Identifiable {}
extension ProjectEntry: Identifiable {}
extension ProjectLane: Identifiable { var id: String { taskId } }
extension ProjectPastSession: Identifiable { var id: String { sessionId } }

extension Date {
    /// From the bridge's milliseconds.
    init(ms: Double) { self.init(timeIntervalSince1970: ms / 1000) }
}

extension ProjectTaskStatus: CaseIterable {
    /// In the order a board shows them: what needs the user first.
    static let allCases: [ProjectTaskStatus] = [.waitingOnYou, .readyForReview, .working, .done]

    var title: String {
        switch self {
        case .working: String(localized: "Working")
        case .waitingOnYou: String(localized: "Waiting on you")
        case .readyForReview: String(localized: "Ready for review")
        case .done: String(localized: "Done")
        }
    }

    var symbol: String {
        switch self {
        case .working: "circle.dotted"
        case .waitingOnYou: "exclamationmark.circle.fill"
        case .readyForReview: "checkmark.circle"
        case .done: "checkmark.circle.fill"
        }
    }
}

extension ProjectWaitReason {
    var title: String {
        switch self {
        case .permission: String(localized: "Needs your approval")
        case .question: String(localized: "Has a question for you")
        case .decision: String(localized: "Needs your decision")
        case .failed: String(localized: "Hit an error")
        case .agentDown: String(localized: "Its agent is not running")
        case .stopped: String(localized: "Stopped before it was through")
        }
    }

    var symbol: String {
        switch self {
        case .permission: "hand.raised.fill"
        case .question: "questionmark.bubble.fill"
        case .decision: "arrow.triangle.branch"
        case .failed: "exclamationmark.triangle.fill"
        case .agentDown: "bolt.slash.fill"
        case .stopped: "stop.circle.fill"
        }
    }
}

extension ProjectOutputKind {
    var symbol: String {
        switch self {
        case .file: "doc.text"
        case .commit: "smallcircle.filled.circle"
        case .branch: "arrow.triangle.branch"
        case .doc: "doc.richtext"
        case .check: "checkmark.seal"
        case .link: "link"
        }
    }

    var title: String {
        switch self {
        case .file: String(localized: "Files")
        case .commit: String(localized: "Commits")
        case .branch: String(localized: "Branches")
        case .doc: String(localized: "Documents")
        case .check: String(localized: "Checks")
        case .link: String(localized: "Links")
        }
    }
}

extension ProjectTint: CaseIterable {
    static let allCases: [ProjectTint] = [.indigo, .cyan, .mint, .amber, .coral, .magenta]

    /// For VoiceOver and the colour picker.
    var title: String {
        switch self {
        case .indigo: String(localized: "Indigo")
        case .cyan: String(localized: "Cyan")
        case .mint: String(localized: "Mint")
        case .amber: String(localized: "Amber")
        case .coral: String(localized: "Coral")
        case .magenta: String(localized: "Magenta")
        }
    }
}

extension ProjectNoteKind {
    /// Who or what is speaking, over a message a project sent into a conversation.
    var title: String {
        switch self {
        case .start: String(localized: "Project briefing")
        case .brief: String(localized: "Task from the coordinator")
        case .message: String(localized: "From the coordinator")
        case .reply: String(localized: "From you")
        case .events: String(localized: "News from the tasks")
        case .handoff: String(localized: "Handed over with a note")
        }
    }

    var symbol: String {
        switch self {
        case .start: "flag.fill"
        case .brief: "paperplane.fill"
        case .message: "bubble.left.fill"
        case .reply: "person.fill"
        case .events: "bell.badge.fill"
        case .handoff: "arrow.left.arrow.right"
        }
    }
}

extension ProjectTask {
    var needsYou: Bool { status == .waitingOnYou }
    var statusDate: Date { Date(ms: statusAt) }
    var createdDate: Date { Date(ms: createdAt) }

    /// The turn under way began then.
    var turnBegan: Date? { running ? spans.last.flatMap { $0.end == nil ? Date(ms: $0.start) : nil } : nil }

    /// Time its agents worked until `now`, with the turn under way.
    func activeSeconds(until now: Date) -> Double {
        stats.activeMs / 1000 + (turnBegan.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    /// The line under its title: why it waits, else its news, else what came of it.
    var headline: String {
        switch status {
        case .waitingOnYou: wait?.detail.flatMap { $0.isEmpty ? nil : $0 } ?? wait?.reason.title ?? step
        case .readyForReview, .done: summary.flatMap { $0.isEmpty ? nil : $0 } ?? step
        case .working: step
        }
    }

    /// Its branch can be merged or thrown away.
    var hasOpenWorktree: Bool { worktree?.state == .active }
}

extension SessionSummary {
    /// A project that is under way shows it on its own page (as Team does its threads'), so the lists leave it out.
    var livesInProject: Bool { project.map { !$0.archived } ?? false }
}

extension ProjectCounts {
    var total: Int { working + waiting + review + done }

    subscript(_ s: ProjectTaskStatus) -> Int {
        switch s {
        case .working: working
        case .waitingOnYou: waiting
        case .readyForReview: review
        case .done: done
        }
    }
}

extension ProjectCoordinator {
    /// How full its context is, 0…1, when its agent says.
    var contextShare: Double? {
        guard let used = contextUsed, let size = contextSize, size > 0 else { return nil }
        return min(1, Double(used) / Double(size))
    }
}

extension Project {
    var updatedDate: Date { Date(ms: updatedAt) }
    /// The folder's own name, for a chip.
    var folderName: String { cwd.split(separator: "/").last.map(String.init) ?? cwd }
    var hasWork: Bool { coordinator.running || tasks.contains(where: \.running) }

    /// Its tasks as a board shows them: by status, the latest change first; done ones last.
    func tasks(_ s: ProjectTaskStatus) -> [ProjectTask] { tasks.filter { $0.status == s }.sorted { $0.statusAt > $1.statusAt } }
}
