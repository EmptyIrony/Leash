import SwiftUI

/// The Projects pages of one window: a project's workspace when one is open, else all projects. The main window shows it
/// for the Projects selection tags; the Projects window is nothing else.
struct MacProjectsArea: View {
    let state: MacProjectsState

    @Environment(\.projectRouter) private var router
    @Environment(MacNavigation.self) private var navigation
    private var projects: ProjectsModel { .shared }
    private var project: Project? { state.isOpen ? projects.project(state.projectId) : nil }

    var body: some View {
        Group {
            if let project {
                MacProjectWorkspace(project: project, state: state)
            } else {
                MacProjectsHomeView(state: state)
            }
        }
        .onChange(of: gone, initial: true) { _, gone in
            if gone { leave() }
        }
    }

    /// The open project is no longer on the board (archived on another device, the sample turned off).
    private var gone: Bool { state.isOpen && projects.availability == .ready && project == nil }

    private func leave() {
        guard let id = state.projectId else { return }
        // archived here: the Undo pill says so (the board can come before the call's answer)
        if projects.board.archived.contains(where: { $0.id == id }), state.archived?.id != id, !projects.busy.contains(id) {
            MacToastCenter.shared.show(String(localized: "This project is archived"), systemImage: "archivebox", tint: Theme.textSecondary)
        }
        if state.isMain { navigation.closeProject(id) } else { state.show(nil) }
    }
}

/// The separate Projects window (View ▸ Projects Window): made for a second, portrait monitor. It opens where it was left.
struct MacProjectsWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @SceneStorage("projects.selected") private var stored: String?
    @State private var restored = false

    private var projects: ProjectsModel { .shared }

    var body: some View {
        let state = navigation.projectsWindow
        @Bindable var bound = state
        NavigationStack(path: $bound.path) {
            MacProjectsArea(state: state)
                .macProjectDestinations()
        }
        .macProjectsPages(state, navigation: navigation)
        .overlay {
            MacToastOverlay()
        }
        .onChange(of: projects.projects.map(\.id), initial: true) { _, ids in restore(ids) }
        .onChange(of: state.isOpen ? state.projectId : nil) { _, id in
            if restored { stored = id }
        }
        .onChange(of: model.openRequest, initial: true) { _, request in
            // while this window is still opening, the main one takes it (MacRootView.consume)
            guard let id = request?.projectId, MacAppDelegate.projectsWindowIsUp else { return }
            model.openRequest = nil
            restored = true
            state.show(id)
            if let task = request?.taskId { state.openTask(task) }
        }
    }

    /// The first board after the window opened: the project it showed, else the one last looked at, else the first.
    private func restore(_ ids: [String]) {
        guard !restored, !ids.isEmpty else { return }
        restored = true
        // opened for a project (Open in Projects Window)
        if navigation.projectsWindow.isOpen, let id = navigation.projectsWindow.projectId, ids.contains(id) {
            stored = id
            return
        }
        let known = [stored, projects.lastProjectId].compactMap { $0 }.first { ids.contains($0) }
        navigation.projectsWindow.show(known ?? ids.first)
    }
}

extension View {
    /// The pages Projects pushes on the window's navigation stack. On the stack's root.
    func macProjectDestinations() -> some View {
        navigationDestination(for: MacProjectReportRoute.self) { route in
            MacProjectReportPage(route: route)
        }
    }

    /// What a window needs around its Projects pages: where the shared views lead, the sheets, archiving with its Undo,
    /// toasts for news, and the menu bar's hold on it.
    func macProjectsPages(_ state: MacProjectsState, navigation: MacNavigation) -> some View {
        modifier(MacProjectsPages(state: state, navigation: navigation))
    }
}

private struct MacProjectsPages: ViewModifier {
    @Bindable var state: MacProjectsState
    let navigation: MacNavigation
    @Environment(\.openWindow) private var openWindow

    private var projects: ProjectsModel { .shared }

    func body(content: Content) -> some View {
        content
            .environment(\.projectRouter, router)
            .sheet(item: $state.sheet) { sheet in
                MacProjectSheetContent(sheet: sheet, created: { id in
                    state.sheet = nil
                    router.openProject(id)
                }, close: { state.sheet = nil })
            }
            .confirmationDialog(archiveTitle, isPresented: archiving, titleVisibility: .visible, presenting: state.archiving) { p in
                Button("Archive", role: .destructive) { state.archive(p) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Running tasks are stopped. Nothing is deleted.")
            }
            .projectTaskHost()
            .overlay(alignment: .bottom) {
                MacProjectUndoPill(state: state, open: router.openProject)
            }
            .focusedSceneValue(\.macProjects, state)
            .onChange(of: projects.board.updatedAt, initial: true) { _, _ in
                MacProjectNews.shared.update(watching: [navigation.projects, navigation.projectsWindow])
            }
    }

    private var archiveTitle: Text { Text("Archive “\(state.archiving?.name ?? "")”?") }

    private var archiving: Binding<Bool> {
        Binding(get: { state.archiving != nil }, set: { if !$0 { state.archiving = nil } })
    }

    private var router: ProjectRouter {
        let state = state
        let navigation = navigation
        let openWindow = openWindow
        var r = ProjectRouter()
        r.openProject = { id in
            if state.isMain { navigation.openProject(id) } else { withAnimation(Motion.layout) { state.show(id) } }
        }
        r.openTask = { project, task in
            withAnimation(Motion.layout) {
                if state.isMain { navigation.openProject(project, task: task) } else {
                    state.show(project)
                    state.openTask(task)
                }
            }
        }
        r.openReport = { project, report in
            if state.isMain { navigation.openProject(project) } else { state.show(project) }
            state.path.append(MacProjectReportRoute(projectId: project, reportId: report))
        }
        r.openNotes = { project in
            withAnimation(Motion.layout) {
                if state.isMain { navigation.openProject(project) } else { state.show(project) }
                state.openTab(.notes)
            }
        }
        r.openSession = { sid in
            // the coordinator's own conversation is on this page
            if let owner = ProjectsModel.shared.owner(ofSession: sid), owner.task == nil {
                if state.isMain { navigation.openProject(owner.project.id) } else { state.show(owner.project.id) }
                withAnimation(Motion.layout) { state.openCoordinator() }
                return
            }
            if !state.isMain { openWindow(id: "main") }
            navigation.select(sid)
        }
        r.openFile = { path, agent, session in
            state.sheet = .file(path: path, agent: agent, session: session)
        }
        return r
    }
}

private struct MacProjectSheetContent: View {
    let sheet: MacProjectsState.Sheet
    let created: (String) -> Void
    let close: () -> Void

    var body: some View {
        switch sheet {
        case .newProject:
            NewProjectForm(created: created, cancel: close)
        case .settings(let project):
            ProjectSettingsForm(project: ProjectsModel.shared.project(project.id) ?? project, done: close)
        case .file(let path, let agent, let session):
            FileViewer(path: path, agent: agent, sessionId: session)
        }
    }
}

/// "Archived …" with its Undo, at the window's lower edge for a few seconds.
private struct MacProjectUndoPill: View {
    let state: MacProjectsState
    let open: @MainActor (String) -> Void

    var body: some View {
        ZStack {
            if let item = state.archived {
                HStack(spacing: 10) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Text("Archived “\(item.name)”")
                        .font(Theme.MacFont.trayBody)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Button("Undo") { state.undoArchive(item, open: open) }
                        .buttonStyle(.borderless)
                        .font(Theme.MacFont.trayTitle)
                        .foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 16)
                .frame(height: 36)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.bottom, 20)
                .transition(Motion.pop)
                .id(item.id)
            }
        }
        .animation(Motion.layout, value: state.archived)
    }
}

/// Says in a toast that a project which is not on screen has a new report. What is there at launch is not news.
@MainActor
final class MacProjectNews {
    static let shared = MacProjectNews()

    private var known: Set<String>?
    private var ofSample = false

    func update(watching windows: [MacProjectsState]) {
        let projects = ProjectsModel.shared
        guard projects.availability == .ready else { return }
        let before = ofSample == projects.isSample ? known : nil
        known = Set(projects.projects.flatMap { $0.reports.map(\.id) })
        ofSample = projects.isSample
        guard let before else { return }
        for p in projects.projects {
            guard let r = p.reports.first, !before.contains(r.id),
                  !windows.contains(where: { $0.isOpen && $0.projectId == p.id }) else { continue }
            MacToastCenter.shared.show(String(localized: "Report ready: \(r.title)"), systemImage: "chart.bar.doc.horizontal.fill", tint: Theme.accent)
        }
    }
}
