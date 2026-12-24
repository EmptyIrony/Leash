import SwiftUI

/// What a Projects screen says when it has nothing to show: why, and the one thing to do about it.
struct ProjectsEmptyState: View {
    enum Kind: Equatable { case notPaired, offline, unsupported, unreadable(String), noProjects, noTasks, noReports, noNotes }
    let kind: Kind
    var action: (() -> Void)? = nil

    var body: some View {
        switch kind {
        case .notPaired:
            plain("link", "Pair Your Computer", Text("Projects appear once Leash is paired with a bridge."), button: "Open Settings")
        case .offline:
            plain("wifi.slash", "Not Connected", Text(verbatim: AppModel.shared.statusText), button: "Open Settings")
        case .unsupported:
            #if os(iOS)
            plain("arrow.triangle.2.circlepath", "Update the Bridge", Self.outdated, button: "Open Chats")
            #else
            plain("arrow.triangle.2.circlepath", "Update the Bridge", Self.outdated, button: "Open Home Launchpad")
            #endif
        case .unreadable(let why):
            plain("exclamationmark.triangle", "Projects Could Not Be Read", Text(verbatim: why), button: "Open Settings")
        case .noProjects:
            ProjectsFirstRun(action: action)
        case .noTasks:
            VStack(spacing: 4) {
                ProjectDispatchGraph(style: .placeholder).frame(width: 200, height: 84)
                quiet(nil, "No Tasks Yet", "Ask the coordinator for something. It hands the work out as tasks.", button: "Open the Coordinator")
            }
            .frame(maxWidth: .infinity)
        case .noReports:
            quiet("chart.bar.doc.horizontal", "No Reports Yet", "The coordinator writes one when a batch of work is finished. You can also ask it for one.")
        case .noNotes:
            quiet("note.text", "No Notes Yet", "Notes are given to every new task and to a fresh coordinator. Put the goals and the house rules here.", button: "Write Notes")
        }
    }

    private static var outdated: Text { Text("This bridge does not have Projects yet. Restart it on your computer, then reconnect.") }

    /// A whole screen.
    private func plain(_ symbol: String, _ title: LocalizedStringKey, _ detail: Text, button: LocalizedStringKey) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            detail
        } actions: {
            if let action { Button(button, action: action).buttonStyle(.glassProminent) }
        }
    }

    /// Inside a pane, above or below other things.
    private func quiet(_ symbol: String?, _ title: LocalizedStringKey, _ detail: LocalizedStringKey, button: LocalizedStringKey? = nil) -> some View {
        VStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).font(.largeTitle).imageScale(.medium).foregroundStyle(Theme.textTertiary).padding(.bottom, 4) }
            Text(title).font(ProjectReportFont.section).foregroundStyle(Theme.textPrimary)
            Text(detail).font(ProjectReportFont.detail).foregroundStyle(Theme.textSecondary)
            if let button, let action { Button(button, action: action).buttonStyle(.glassProminent).padding(.top, 8) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(maxWidth: 400)
        .frame(maxWidth: .infinity)
    }
}

/// The landing page before there is a project: what one is, and the way in.
private struct ProjectsFirstRun: View {
    let action: (() -> Void)?

    private var projects: ProjectsModel { .shared }
    private var ready: Bool { projects.isSample || projects.app.agents.contains { projects.app.isReady($0.id) } }

    #if os(iOS)
    private static let title = Font.title2.bold()
    private static let words = Font.body
    private static let line = Font.subheadline
    #else
    private static let title = Font.system(size: 22, weight: .semibold)
    private static let words = Font.system(size: 14)
    private static let line = Theme.MacFont.trayBody
    #endif

    var body: some View {
        VStack(spacing: 18) {
            ProjectDispatchGraph(style: .placeholder).frame(width: 220, height: 96)
            VStack(spacing: 8) {
                Text("Start Your First Project").font(Self.title).foregroundStyle(Theme.textPrimary).accessibilityAddTraits(.isHeader)
                Text("Talk to one coordinator. It hands the work to agents in parallel and comes back only when it needs you.")
                    .font(Self.words).foregroundStyle(Theme.textSecondary)
            }
            .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 0) {
                row("bubble.left.and.text.bubble.right", "One conversation to steer everything")
                row("arrow.triangle.branch", "Tasks run side by side, each with its own agent")
                row("hand.raised", "You only handle what is waiting on you")
            }
            if let action {
                VStack(spacing: 8) {
                    Button("New Project", action: action)
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                        .disabled(!ready)
                    if !ready { Text("Start an agent first").font(Self.line).foregroundStyle(Theme.textTertiary) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
    }

    private func row(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.body.weight(.medium)).foregroundStyle(Theme.accent).frame(width: 28)
            Text(text).font(Self.line).foregroundStyle(Theme.textPrimary)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}
