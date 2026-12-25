import AppKit
import SwiftUI

/// A report, pushed over the workspace.
struct MacProjectReportRoute: Hashable {
    let projectId: String
    let reportId: String
}

/// What one window's Projects pages show: which project, the pane's tab and task, how the pane stands, what is pushed or
/// asked. The main window's and the Projects window's are both MacNavigation's, so the menu bar reaches them; the main
/// one follows the sidebar's selection (MacNavigation.selection).
@Observable
@MainActor
final class MacProjectsState {
    static let windowID = "projects"

    enum Tab: String, CaseIterable, Hashable { case tasks, notes, reports }
    /// One page at a time (.paging): the coordinator, or one of the pane's tabs.
    enum Page: Hashable { case coordinator, tasks, notes, reports }
    /// The stacked layout's pane.
    enum PaneMode { case split, maximized, collapsed }

    enum Sheet: Identifiable {
        case newProject
        case settings(Project)
        case file(path: String, agent: String, session: String?)

        var id: String {
            switch self {
            case .newProject: "new"
            case .settings(let p): "settings." + p.id
            case .file(let path, _, _): "file." + path
            }
        }
    }

    struct Archived: Identifiable, Equatable {
        let id: String
        let name: String
    }

    let isMain: Bool
    init(isMain: Bool) { self.isMain = isMain }

    /// The project shown, or the last one shown while its page is not open: coming back finds it as it was left.
    private(set) var projectId: String?
    /// A project's page is open (not Projects itself, nor another page of the main window).
    private(set) var isOpen = false
    /// The window's navigation stack.
    var path = NavigationPath()
    private(set) var tab: Tab = .tasks
    private(set) var showsCoordinator = true
    /// The task the user opened.
    private(set) var taskId: String?
    /// The task opened for its reply (Reply in a menu): the keyboard is the field's.
    private(set) var opensReply = false
    /// The task last left, where the list opens again.
    private(set) var leftTaskId: String?
    /// The overview's finished tasks are unfolded.
    var showsDoneTasks = false
    /// The overview's row the arrow keys are on.
    var cursorTaskId: String?
    /// What each kind of content takes in the pane over the coordinator, dragged or not.
    private(set) var paneNeeds: [MacProjectLayout.Content: CGFloat] = [:]
    var paneMode: PaneMode = .split
    /// The layout on screen (MacProjectWorkspace says): for the menu bar, and where the next one starts from.
    var layoutKind: MacProjectLayout.Kind?
    /// What waited when the strip was closed: it comes back for anything new.
    private var dismissedWaits: Set<String> = []

    var sheet: Sheet?
    var archiving: Project?
    /// The project just archived, for a moment, with its Undo.
    var archived: Archived?

    private var projects: ProjectsModel { .shared }

    // MARK: moving

    /// Shows a project's page, or (nil) closes it.
    func show(_ id: String?) {
        guard let id else {
            isOpen = false
            return
        }
        isOpen = true
        projects.lastProjectId = id
        guard id != projectId else { return }
        projectId = id
        taskId = nil
        leftTaskId = nil
        cursorTaskId = nil
        showsDoneTasks = false
        showsCoordinator = true
        path = NavigationPath()
        tab = Tab(rawValue: UserDefaults.standard.string(forKey: Self.tabKey(id)) ?? "") ?? .tasks
    }

    private static func tabKey(_ id: String) -> String { "projects.lastSegment." + id }

    func openTab(_ next: Tab) {
        tab = next
        showsCoordinator = false
        if paneMode == .collapsed { paneMode = .split }
        if let projectId { UserDefaults.standard.set(next.rawValue, forKey: Self.tabKey(projectId)) }
    }

    func openTask(_ id: String) {
        openTab(.tasks)
        opensReply = ProjectTaskPresenter.shared.replyTo == id
        taskId = id
        path = NavigationPath()
    }

    func closeTask() {
        leftTaskId = taskId
        if cursorTaskId != nil { cursorTaskId = taskId }
        taskId = nil
    }

    func openCoordinator() {
        showsCoordinator = true
        if paneMode == .maximized { paneMode = .split }
        path = NavigationPath()
    }

    var page: Page {
        if showsCoordinator { return .coordinator }
        switch tab {
        case .tasks: return .tasks
        case .notes: return .notes
        case .reports: return .reports
        }
    }

    func openPage(_ page: Page) {
        switch page {
        case .coordinator: openCoordinator()
        case .tasks: openTab(.tasks)
        case .notes: openTab(.notes)
        case .reports: openTab(.reports)
        }
    }

    /// Goes to what waits: the task, or the coordinator's own conversation.
    func review(_ item: ProjectWaitingItem) {
        withAnimation(Motion.layout) {
            if let t = item.task { openTask(t.id) } else { openCoordinator() }
        }
    }

    /// ⇧⌘U in the Projects window: the next thing that waits, over all projects. False when nothing does.
    func openNextWaiting() -> Bool {
        let all = projects.waiting
        guard !all.isEmpty else { return false }
        let current = all.firstIndex { $0.project.id == projectId && $0.task?.id == taskId && isOpen }
        let next = all[current.map { ($0 + 1) % all.count } ?? 0]
        show(next.project.id)
        review(next)
        return true
    }

    // MARK: back (⌘[, Esc)

    var canGoBack: Bool { !path.isEmpty || (isOpen && (taskId != nil || !isMain)) }

    /// Out of a report, then out of a task, then (the Projects window) to all projects.
    func goBack() {
        if !path.isEmpty {
            path.removeLast()
        } else if taskId != nil {
            withAnimation(Motion.layout) { closeTask() }
        } else if !isMain {
            withAnimation(Motion.layout) { show(nil) }
        }
    }

    // MARK: the board moves on

    /// Lets go of a task that is no longer there.
    func settle(in p: Project) {
        let ids = Set(p.tasks.map(\.id))
        if let t = taskId, !ids.contains(t) { taskId = nil }
        if let t = cursorTaskId, !ids.contains(t) { cursorTaskId = nil }
    }

    // MARK: the waiting strip

    private static func key(_ item: ProjectWaitingItem) -> String { item.id + ".\(Int(item.since.timeIntervalSince1970))" }

    func showsStrip(for items: [ProjectWaitingItem]) -> Bool { items.contains { !dismissedWaits.contains(Self.key($0)) } }
    func dismissStrip(_ items: [ProjectWaitingItem]) { dismissedWaits = Set(items.map(Self.key)) }

    // MARK: the pane

    var paneContent: MacProjectLayout.Content { tab == .tasks && taskId == nil ? .overview : .page }

    /// The overview is on screen, over the coordinator: it shows what waits.
    var showsOverview: Bool { layoutKind == .stacked && paneMode != .collapsed && paneContent == .overview }

    /// What the pane's content takes, measured; the first time it just stands there.
    func paneNeeds(_ height: CGFloat, for content: MacProjectLayout.Content) {
        let height = height.rounded(.up)
        guard paneNeeds[content] != height else { return }
        withAnimation(paneNeeds[content] == nil && content == .overview ? nil : Motion.layout) { paneNeeds[content] = height }
    }

    /// Notes and reports take what they get. A task that has not been measured yet starts from the height on screen.
    var paneNeed: CGFloat? {
        if paneContent == .page, tab != .tasks { return nil }
        return paneNeeds[paneContent] ?? paneNeeds[.overview]
    }

    /// ⌥⌘L: the pane goes from over the coordinator to beside it, or back.
    func flipPlacement() {
        withAnimation(Motion.layout) {
            MacProjectPanePrefs.shared.placement = layoutKind == .side ? .top : .trailing
            paneMode = .split
        }
    }

    // MARK: calls

    func archive(_ p: Project) {
        Task {
            guard await projects.perform(p.id, { try await self.projects.archive(p.id) }) else { return failed(p.id) }
            let item = Archived(id: p.id, name: p.name)
            withAnimation(Motion.layout) { archived = item }
            try? await Task.sleep(for: Platform.assistiveNavigation ? .seconds(20) : .seconds(6))
            if archived == item { withAnimation(Motion.quick) { archived = nil } }
        }
    }

    func undoArchive(_ item: Archived, open: @escaping @MainActor (String) -> Void) {
        withAnimation(Motion.quick) { archived = nil }
        Task {
            guard await projects.perform(item.id, { try await self.projects.restore(item.id) }) else { return failed(item.id) }
            open(item.id)
        }
    }

    /// The page a call came from is gone: its error is a toast.
    private func failed(_ card: String) {
        guard let error = projects.cardErrors[card] else { return }
        projects.cardErrors[card] = nil
        MacToastCenter.shared.show(error, systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
    }
}

extension ProjectsModel {
    /// A project can be made: an agent is ready to coordinate it.
    var canCreate: Bool { isSample || (availability == .ready && !isStale && app.agentReady) }
}

private struct MacProjectsStateKey: FocusedValueKey {
    typealias Value = MacProjectsState
}

extension FocusedValues {
    /// The Projects pages of the window in front (MacRootView's, MacProjectsWindow's).
    var macProjects: MacProjectsState? {
        get { self[MacProjectsStateKey.self] }
        set { self[MacProjectsStateKey.self] = newValue }
    }
}
