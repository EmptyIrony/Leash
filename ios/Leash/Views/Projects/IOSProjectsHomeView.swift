#if os(iOS)
import SwiftUI

// The Projects tab's first page, and the app's: what waits on the user over all projects (answered in place), then every
// project as a card, in the bridge's order, then the archived ones.

struct IOSProjectsHomeView: View {
    @Environment(AppModel.self) var model
    let nav: IOSProjectsNavigator
    @Binding var showSettings: Bool
    let openChats: () -> Void

    @State var search = ""
    @State var waitingCollapsed = false
    @State var showsAllWaiting = false
    @State var archiving: Project?
    @State private var settingsFor: Project?
    @State private var showNew = false
    /// Nothing came from the bridge for a while: say so instead of showing placeholders.
    @State private var gaveUp = false
    @State private var width: CGFloat = 0

    var projects: ProjectsModel { .shared }
    /// Side by side in landscape.
    var columns: Int { width >= 700 ? 2 : 1 }
    var searching: Bool { !search.trimmed.isEmpty }

    enum Stage: Equatable {
        case notPaired, connecting, offline, unsupported, unreadable(String), noProjects, board
    }

    var stage: Stage {
        if !projects.isSample && !model.isConfigured { return .notPaired }
        switch projects.availability {
        case .ready:
            return projects.projects.isEmpty && projects.board.archived.isEmpty ? .noProjects : .board
        case .connecting:
            if case .failed = model.connection { return .offline }
            return gaveUp && !model.isConnected ? .offline : .connecting
        case .unsupported:
            return .unsupported
        case .unreadable(let why):
            return .unreadable(why)
        }
    }

    private var canCreate: Bool {
        switch stage {
        case .noProjects, .board: !projects.isStale
        case .notPaired, .connecting, .offline, .unsupported, .unreadable: false
        }
    }

    var body: some View {
        let stage = stage
        content(stage)
            .animation(Motion.quick, value: stage)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if projects.isStale, stage == .board || stage == .noProjects { IOSProjectsOfflineBanner() }
                }
                .animation(Motion.layout, value: projects.isStale)
            }
            .projectTaskHost()
            .overlay(alignment: .bottom) { IOSProjectUndoPill(nav: nav) }
            .navigationTitle("Projects")
            .navigationSubtitle(summary(stage))
            .inlineNavigationTitle()
            .toolbar { toolbar }
            .sheet(isPresented: $showNew) { newProject }
            .sheet(item: $settingsFor) { p in
                ProjectSettingsForm(project: p) { settingsFor = nil }
                    .sheetDetents([.large])
            }
            .modifier(IOSProjectArchiveDialog(project: $archiving, nav: nav))
            .task(id: stage == .connecting) {
                guard stage == .connecting else { return }
                gaveUp = false
                try? await Task.sleep(for: .seconds(8))
                if !Task.isCancelled { gaveUp = true }
            }
    }

    @ViewBuilder private func content(_ stage: Stage) -> some View {
        switch stage {
        case .board:
            board
        case .connecting:
            IOSProjectsPlaceholder(columns: columns)
        case .notPaired:
            empty(.notPaired) { showSettings = true }
        case .offline:
            empty(.offline) { showSettings = true }
        case .unsupported:
            empty(.unsupported, action: openChats)
        case .unreadable(let why):
            empty(.unreadable(why), action: nil)
        case .noProjects:
            empty(.noProjects) { showNew = true }
        }
    }

    private func empty(_ kind: ProjectsEmptyState.Kind, action: (() -> Void)?) -> some View {
        // scrolls when large type outgrows the screen, centred when it does not
        GeometryReader { geo in
            ScrollView {
                ProjectsEmptyState(kind: kind, action: action)
                    .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background { SpaceBackground() }
    }

    // MARK: Chrome

    private func summary(_ stage: Stage) -> String {
        guard stage == .board else { return stage == .connecting ? String(localized: "Connecting…") : "" }
        var parts: [String] = []
        let working = projects.projects.reduce(0) { $0 + $1.counts.working }
        if working > 0 { parts.append(String(localized: "\(working) working")) }
        if projects.waitingCount > 0 { parts.append(String(localized: "\(projects.waitingCount) waiting on you")) }
        if projects.isSample { parts.append(String(localized: "Sample")) }
        return parts.joined(separator: " · ")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { showSettings = true } label: { ConnectionDot() }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button { nav.push(.archived) } label: { Label("Archived Projects", systemImage: "archivebox") }
                    .disabled(projects.board.archived.isEmpty)
            } label: {
                Label("More", systemImage: "ellipsis")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showNew = true } label: { Label("New Project", systemImage: "plus") }
                .disabled(!canCreate)
        }
    }

    private var newProject: some View {
        NewProjectForm(created: { id in
            // one motion, as a new conversation: the project is pushed under the sheet, then the sheet slides away
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { nav.go(to: id, segment: .coordinator) }
            showNew = false
        }, cancel: { showNew = false })
        .sheetDetents([.large])
    }

    func openSettings(of p: Project) { settingsFor = p }
}

/// "Archive “…”?", from a project's card or its page.
struct IOSProjectArchiveDialog: ViewModifier {
    @Binding var project: Project?
    let nav: IOSProjectsNavigator

    func body(content: Content) -> some View {
        content.confirmationDialog(Text("Archive “\(project?.name ?? "")”?"),
                                   isPresented: Binding(get: { project != nil }, set: { if !$0 { project = nil } }),
                                   titleVisibility: .visible, presenting: project) { p in
            Button("Archive", role: .destructive) { nav.archive(p) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Running tasks are stopped. Nothing is deleted.")
        }
    }
}
#endif
