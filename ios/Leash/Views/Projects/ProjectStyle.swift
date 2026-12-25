import SwiftUI

// What every Projects view agrees on: colours, a task's status as symbol + colour + label, the card surface, the tint
// tile, and where a tap leads (ProjectRouter, set by each platform's shell).

extension ProjectTint {
    private static let indigoColor = Color(palette: LeashPalette.projectIndigo)
    private static let cyanColor = Color(palette: LeashPalette.projectCyan)
    private static let mintColor = Color(palette: LeashPalette.projectMint)
    private static let amberColor = Color(palette: LeashPalette.projectAmber)
    private static let coralColor = Color(palette: LeashPalette.projectCoral)
    private static let magentaColor = Color(palette: LeashPalette.projectMagenta)

    /// Identity only: never for text, status or buttons.
    var color: Color {
        switch self {
        case .indigo: Self.indigoColor
        case .cyan: Self.cyanColor
        case .mint: Self.mintColor
        case .amber: Self.amberColor
        case .coral: Self.coralColor
        case .magenta: Self.magentaColor
        }
    }
}

/// A status as every view shows it: the pill, the graph, the ring, a chart's legend and VoiceOver never disagree.
struct ProjectStatusStyle {
    let symbol: String
    let color: Color
    let label: String

    init(_ status: ProjectTaskStatus, reason: ProjectWaitReason? = nil) {
        if status == .waitingOnYou, let reason {
            symbol = reason.symbol
            color = reason == .failed || reason == .agentDown ? Theme.danger : Theme.attention
            label = reason.title
        } else {
            symbol = status.symbol
            color = status.color
            label = status.title
        }
    }
}

extension ProjectTask {
    var statusStyle: ProjectStatusStyle { ProjectStatusStyle(status, reason: wait?.reason) }

    /// Status tint without constructing localized labels (hot path for graph drawing).
    var statusColor: Color {
        if status == .waitingOnYou, let reason = wait?.reason {
            return reason == .failed || reason == .agentDown ? Theme.danger : Theme.attention
        }
        return status.color
    }
}

extension ProjectTaskStatus {
    var color: Color {
        switch self {
        case .working: Theme.running
        case .waitingOnYou: Theme.attention
        case .readyForReview: Theme.success
        case .done: Theme.textTertiary
        }
    }
}

extension ProjectTone {
    var color: Color {
        switch self {
        case .neutral: Theme.textSecondary
        case .good: Theme.success
        case .attention: Theme.attention
        case .bad: Theme.danger
        }
    }
}

/// A project's mark: its name's first letter on its tint.
struct ProjectTintTile: View {
    let tint: ProjectTint
    let name: String
    var size: CGFloat = 32

    var body: some View {
        Text(verbatim: name.first.map { String($0).uppercased() } ?? "·")
            .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
            .foregroundStyle(tint.color)
            .frame(width: size, height: size)
            .background(tint.color.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

extension View {
    /// The solid surface of a card; `attention` marks one that waits on the user.
    func projectCard(attention: Bool = false, padding: CGFloat? = nil, radius: CGFloat = Theme.Radius.card) -> some View {
        #if os(iOS)
        let inset = padding ?? 14
        #else
        let inset = padding ?? 12
        #endif
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return self
            .padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgRaised, in: shape)
            .overlay(shape.strokeBorder(attention ? Theme.attention.opacity(0.45) : Theme.hairline, lineWidth: 1))
    }
}

/// Where the shared views lead: each platform's shell sets it (`.environment(\.projectRouter, …)`). Without a shell around
/// them (a coordinator's conversation opened from the chats) they ask the app for the project.
struct ProjectRouter {
    var openProject: @MainActor (_ projectId: String) -> Void = { ask($0) }
    var openTask: @MainActor (_ projectId: String, _ taskId: String) -> Void = { ask($0, task: $1) }
    var openReport: @MainActor (_ projectId: String, _ reportId: String) -> Void = { id, _ in ask(id) }
    var openNotes: @MainActor (_ projectId: String) -> Void = { ask($0) }
    /// A full conversation: a task's, an earlier one, the coordinator's.
    var openSession: @MainActor (_ sessionId: String) -> Void = { _ in }
    /// A file an agent made, on that agent's computer.
    var openFile: @MainActor (_ path: String, _ agent: String, _ sessionId: String?) -> Void = { _, _, _ in }

    @MainActor private static func ask(_ project: String, task: String? = nil) {
        AppModel.shared.openRequest = OpenRequest(sessionId: "", projectId: project, taskId: task)
    }
}

private struct ProjectRouterKey: EnvironmentKey {
    static let defaultValue = ProjectRouter()
}

extension EnvironmentValues {
    var projectRouter: ProjectRouter {
        get { self[ProjectRouterKey.self] }
        set { self[ProjectRouterKey.self] = newValue }
    }
}
