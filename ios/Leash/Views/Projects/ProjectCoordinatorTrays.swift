import SwiftUI

/// What a project has to say above its coordinator's composer, one thing at a time: a report nobody opened, a context that
/// is nearly full, news that waits at the limit.
struct ProjectCoordinatorTrays: View {
    let project: Project

    @AppStorage private var notNow: Double
    @Environment(\.projectRouter) private var router

    private var projects: ProjectsModel { .shared }
    private var report: ProjectReportHead? { project.reports.first.flatMap { projects.isNew($0) ? $0 : nil } }
    private var crowded: Bool { project.coordinator.crowded && notNow != project.coordinator.since }

    init(project: Project) {
        self.project = project
        _notNow = AppStorage(wrappedValue: 0, ProjectFresh.dismissedKey(project.id))
    }

    var body: some View {
        if let report {
            tray { reportReady(report) }
        } else if crowded {
            tray(edge: Theme.attention.opacity(0.45)) { nudge }
        } else if project.wakes.held {
            tray(edge: Theme.attention.opacity(0.45)) { ProjectHeldNotice(project: project) }
        }
    }

    private func tray<Content: View>(edge: Color? = nil, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(iOS)
            .iosTeamDockedTray(border: edge)
            #else
            .macDockedCard(border: edge)
            #endif
            .glassEffectTransition(.materialize)
            .transition(Motion.tray)
    }

    private func reportReady(_ head: ProjectReportHead) -> some View {
        HStack(spacing: 10) {
            ProjectReportTile(tint: project.tint, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text("Report Ready").font(ProjectReportFont.caption).foregroundStyle(Theme.textSecondary)
                Text(verbatim: head.title).font(TrayStyle.titleFont).foregroundStyle(Theme.textPrimary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button("View Report") { router.openReport(project.id, head.id) }.buttonStyle(.glassProminent)
            Button { withAnimation(Motion.layout) { projects.markSeen(report: head.id) } } label: {
                Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                    .padding(14).contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .padding(-14)
            .accessibilityLabel(Text("Dismiss"))
        }
    }

    private var nudge: some View {
        VStack(alignment: .leading, spacing: 9) {
            ProjectNoticeText(symbol: "gauge.with.dots.needle.67percent", title: Text("The coordinator's context is almost full"),
                              detail: project.coordinator.running ? Text("Wait for the coordinator to finish, or stop it first")
                                                                  : Text("A fresh session keeps the notes and every task."))
            ProjectCallError(card: ProjectFresh.card(project.id))
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Not Now") { withAnimation(Motion.layout) { notNow = project.coordinator.since } }.buttonStyle(.glass)
                ProjectFresh.button(project).buttonStyle(.glassProminent)
            }
        }
    }
}

/// Starting the coordinator over: the names its calls and its reminder go by.
@MainActor
enum ProjectFresh {
    static func card(_ id: String) -> String { id + ".fresh" }
    /// Holds the `since` of the coordinator session the reminder was put away for.
    nonisolated static func dismissedKey(_ id: String) -> String { "projects.crowdedDismissed." + id }

    static func start(_ project: Project) {
        let projects = ProjectsModel.shared
        Task { await projects.perform(card(project.id)) { try await projects.freshCoordinator(project.id) } }
    }

    /// Not while it works: what a running turn would lose is not said anywhere.
    static func possible(_ project: Project) -> Bool {
        let projects = ProjectsModel.shared
        return !project.coordinator.running && !projects.isStale && !projects.isSample && !projects.busy.contains(card(project.id))
    }

    static func button(_ project: Project) -> some View {
        Button("Start Fresh") { start(project) }.disabled(!possible(project))
    }
}

/// How full the coordinator's context is, and a clean session for it after a question.
struct ProjectFreshCoordinatorButton: View {
    let project: Project
    var showsLabel = false
    /// Off beside a composer that shows the context itself.
    var showsGauge = true

    @AppStorage private var notNow: Double
    @State private var asking = false

    private var coordinator: ProjectCoordinator { project.coordinator }
    /// The reminder was put away; its reason is still there.
    private var marked: Bool { coordinator.crowded && notNow == coordinator.since }

    #if os(iOS)
    private static let target: CGFloat = 44
    #else
    private static let target: CGFloat = 28
    #endif

    init(project: Project, showsLabel: Bool = false, showsGauge: Bool = true) {
        self.project = project
        self.showsLabel = showsLabel
        self.showsGauge = showsGauge
        _notNow = AppStorage(wrappedValue: 0, ProjectFresh.dismissedKey(project.id))
    }

    var body: some View {
        HStack(spacing: 2) {
            if showsGauge, let share = coordinator.contextShare {
                let words = Text("\(Int((share * 100).rounded()))% of context used")
                RingGauge(fraction: share, size: 14, tint: coordinator.crowded ? Theme.attention : Theme.accent)
                    .padding(.horizontal, 6)
                    .frame(height: Self.target)
                    .contentShape(Rectangle())
                    .help(words)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(words)
            }
            button
        }
    }

    @ViewBuilder private var button: some View {
        let busy = ProjectsModel.shared.busy.contains(ProjectFresh.card(project.id))
        let possible = ProjectFresh.possible(project)
        let control = Button { asking = true } label: { label(busy: busy) }
            .buttonStyle(.pressable)
            .disabled(!possible)
            .opacity(possible || busy ? 1 : 0.45)
            .help(coordinator.running ? Text("Wait for the coordinator to finish, or stop it first") : Text("New Coordinator Session"))
            .accessibilityLabel(Text("New Coordinator Session"))
        #if os(iOS)
        control.confirmationDialog("Start a fresh coordinator session?", isPresented: $asking, titleVisibility: .visible) {
            Button("Start Fresh") { ProjectFresh.start(project) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This conversation moves to Earlier Sessions. The new one starts from the notes and a summary of your tasks.")
        }
        #else
        control.popover(isPresented: $asking) { question }
        #endif
    }

    private func label(busy: Bool) -> some View {
        HStack(spacing: 6) {
            ZStack {
                if busy { ActivitySpinner(size: 14) } else { Image(systemName: "plus.bubble").foregroundStyle(Theme.textSecondary) }
            }
            .overlay(alignment: .topTrailing) {
                if marked { Circle().fill(Theme.attention).frame(width: 6, height: 6).offset(x: 3, y: -2) }
            }
            if showsLabel { Text("New Coordinator Session").foregroundStyle(Theme.textPrimary) }
        }
        #if os(macOS)
        .font(.system(size: 13, weight: .medium))
        #else
        .font(.subheadline.weight(.medium))
        #endif
        .frame(minWidth: Self.target, minHeight: Self.target)
        #if os(macOS)
        .macHover()
        #endif
        .contentShape(Rectangle())
    }

    #if os(macOS)
    private var question: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Start a fresh coordinator session?").font(Theme.MacFont.trayTitle).foregroundStyle(Theme.textPrimary)
            Text("This conversation moves to Earlier Sessions. The new one starts from the notes and a summary of your tasks.")
                .font(Theme.MacFont.trayBody).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") { asking = false }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                Button("Start Fresh") { asking = false; ProjectFresh.start(project) }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(width: 320)
    }
    #endif
}

/// Instead of the chat while the coordinator has no conversation: it is starting, it could not, or this is the sample.
struct ProjectCoordinatorPlaceholder: View {
    let project: Project

    private var projects: ProjectsModel { .shared }

    var body: some View {
        VStack(spacing: 14) {
            AgentIcon(agent: project.agent, size: 30)
                .frame(width: 60, height: 60)
                .background(Theme.bgSunken, in: Circle())
                .overlay { Circle().strokeBorder(project.tint.color.opacity(0.5), lineWidth: 1.5) }
            if projects.isSample {
                Text("This project is a sample").font(ProjectReportFont.section).foregroundStyle(Theme.textPrimary)
                Text("In a real one you talk to the coordinator here. Its tasks, notes and reports work like these.")
                    .font(ProjectReportFont.detail).foregroundStyle(Theme.textSecondary)
            } else if let problem = project.coordinator.error {
                failed(problem)
            } else {
                HStack(spacing: 8) {
                    ActivitySpinner(size: 16)
                    Text("Starting the coordinator…").font(ProjectReportFont.detail).foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func failed(_ problem: BoardProblem) -> some View {
        Label { Text("The coordinator could not start").foregroundStyle(Theme.textPrimary) } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
        }
        .font(ProjectReportFont.section)
        Text(verbatim: problem.text)
            .font(Theme.mono)
            .foregroundStyle(Theme.textSecondary)
            .multilineTextAlignment(.leading)
            .textSelection(.enabled)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.inset, style: .continuous))
        ProjectCallError(card: ProjectFresh.card(project.id))
        Button("Try Again") { ProjectFresh.start(project) }
            .buttonStyle(.glassProminent)
            .disabled(!ProjectFresh.possible(project))
    }
}

/// The updates that wait for the user, at the top of Tasks.
struct ProjectHeldCard: View {
    let project: Project

    var body: some View {
        if project.wakes.held {
            ProjectHeldNotice(project: project).projectCard(attention: true)
        }
    }
}

private struct ProjectHeldNotice: View {
    let project: Project

    private var projects: ProjectsModel { .shared }
    private var card: String { project.id + ".resume" }
    private var wakes: ProjectWakes { project.wakes }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ProjectNoticeText(symbol: "pause.circle.fill", title: Text("Updates paused after \(wakes.limit) in a row"),
                              detail: Text("Tasks have news the coordinator has not seen. Resume, or just send it a message."))
            ProjectCallError(card: card)
            HStack(spacing: 8) {
                dots
                Spacer(minLength: 0)
                Button("Resume Updates") { Task { await projects.perform(card) { try await projects.resume(project.id) } } }
                    .buttonStyle(.glassProminent)
                    .disabled(projects.isStale || projects.busy.contains(card))
            }
        }
    }

    private var dots: some View {
        HStack(spacing: 3) {
            ForEach(0..<min(wakes.limit, 12), id: \.self) { i in
                Circle().fill(i < wakes.used ? Theme.attention : Theme.textTertiary.opacity(0.3)).frame(width: 5, height: 5)
            }
            Text(verbatim: "\(wakes.used)/\(wakes.limit)").font(ProjectReportFont.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
                .padding(.leading, 2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(wakes.used) of \(wakes.limit) updates in a row"))
    }
}

/// A notice's symbol, title and what it means.
private struct ProjectNoticeText: View {
    let symbol: String
    let title: Text
    let detail: Text

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol).foregroundStyle(Theme.attention)
            VStack(alignment: .leading, spacing: 2) {
                title.font(TrayStyle.titleFont).foregroundStyle(Theme.textPrimary)
                detail.font(ProjectReportFont.detail).foregroundStyle(Theme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - in a chat's composer

/// The trays above the composer of a conversation that is a project's coordinator; nothing for any other. The board is
/// read here, so its news redraws this and not the composer around it.
struct ProjectComposerTrays: View {
    let sessionId: String

    var body: some View {
        if let owner = ProjectsModel.shared.owner(ofSession: sessionId), owner.task == nil {
            ProjectCoordinatorTrays(project: owner.project).id(owner.project.id)
        }
    }
}

/// The fresh-session button among a coordinator's composer controls; the composer shows the context's size itself.
struct ProjectComposerFreshButton: View {
    let sessionId: String

    var body: some View {
        if let owner = ProjectsModel.shared.owner(ofSession: sessionId), owner.task == nil {
            ProjectFreshCoordinatorButton(project: owner.project, showsGauge: false)
                #if os(iOS)
                // a chip's glass in a chip row's height, with the full touch target around it
                .background { Color.clear.frame(width: 32, height: 32).glassEffect(.regular, in: .circle) }
                .padding(.vertical, -6)
                #endif
                .id(owner.project.id)
        }
    }
}
