#if os(iOS)
import SwiftUI

/// The three views of a project's page.
enum IOSProjectSegment: String, CaseIterable { case coordinator, tasks, notes }

/// What the Projects tab pushes besides conversations (those are pushed by their id, as in the other tabs).
enum IOSProjectRoute: Hashable {
    case project(String)
    case task(project: String, task: String)
    case report(project: String, report: String)
    case reports(String)
    case archived
}

/// A file an agent made, to show over whatever tab is in front.
struct IOSProjectFile: Identifiable, Equatable {
    let path: String
    let agent: String
    let sessionId: String?
    var id: String { agent + "|" + path }
}

/// A project just archived, while its Undo is offered.
struct IOSProjectUndo: Equatable {
    let id: String
    let name: String
    let token = UUID()
}

/// The Projects tab's stack and what outlives a page of it: which view each project was left on, the file on show and
/// the Undo of an archive. RootView holds it, so a notification or a card in another tab can lead here.
@Observable
@MainActor
final class IOSProjectsNavigator {
    var path = NavigationPath()
    var file: IOSProjectFile?
    /// The New Project sheet, here so a notification can close it over the project it opens.
    var showsNew = false
    private(set) var undo: IOSProjectUndo?
    /// Kept here and not in the page: a notification changes it also while the page is on screen.
    private var segments: [String: IOSProjectSegment] = [:]

    private var projects: ProjectsModel { .shared }

    // MARK: segments

    private static func key(_ id: String) -> String { "projects.lastSegment." + id }

    func segment(of id: String) -> IOSProjectSegment {
        segments[id] ?? UserDefaults.standard.string(forKey: Self.key(id)).flatMap { IOSProjectSegment(rawValue: $0) } ?? .coordinator
    }

    func show(_ segment: IOSProjectSegment, of id: String) {
        segments[id] = segment
        UserDefaults.standard.set(segment.rawValue, forKey: Self.key(id))
    }

    // MARK: going places

    /// The project (at the task) with Home under it, wherever the stack was: Back always leads Home, and repeated taps
    /// on notifications never deepen it.
    func go(to project: String, task: String? = nil, segment: IOSProjectSegment? = nil) {
        if let s = segment ?? (task == nil ? nil : .tasks) { show(s, of: project) }
        var next = NavigationPath([IOSProjectRoute.project(project)])
        if let task { next.append(IOSProjectRoute.task(project: project, task: task)) }
        guard next != path else { return }
        if path.isEmpty { path = next } else { withAnimation(Motion.layout) { path = next } }
    }

    func push(_ route: IOSProjectRoute) {
        if !isOnTop(route) { path.append(route) }
    }

    /// This page is in front: Reply in its own menu, or a second tap, must not put a copy of it on top.
    private func isOnTop(_ route: IOSProjectRoute) -> Bool {
        guard !path.isEmpty else { return false }
        var same = path
        same.removeLast()
        same.append(route)
        return same == path
    }

    /// From Home the project goes under its task or report: Back leads to where it belongs.
    private func push(_ route: IOSProjectRoute, over project: String) {
        guard !isOnTop(route) else { return }
        var next = path
        if next.isEmpty { next.append(IOSProjectRoute.project(project)) }
        next.append(route)
        path = next
    }

    func openTask(_ project: String, _ task: String) {
        if path.isEmpty { show(.tasks, of: project) }
        push(.task(project: project, task: task), over: project)
    }

    func openReport(_ project: String, _ report: String) {
        push(.report(project: project, report: report), over: project)
    }

    /// A conversation; the coordinator's own is its project's first view, not a second copy of it.
    func openSession(_ sid: String) {
        if let owner = projects.owner(ofSession: sid), owner.task == nil {
            go(to: owner.project.id, segment: .coordinator)
        } else {
            path.append(sid)
        }
    }

    func home() {
        guard !path.isEmpty else { return }
        path = NavigationPath()
    }

    var router: ProjectRouter {
        ProjectRouter(
            openProject: { [weak self] id in self?.go(to: id) },
            openTask: { [weak self] project, task in self?.openTask(project, task) },
            openReport: { [weak self] project, report in self?.openReport(project, report) },
            openNotes: { [weak self] id in self?.go(to: id, segment: .notes) },
            openSession: { [weak self] sid in self?.openSession(sid) },
            openFile: { [weak self] path, agent, sid in self?.file = IOSProjectFile(path: path, agent: agent, sessionId: sid) }
        )
    }

    // MARK: archiving

    /// The card key an archive (or restore) that failed is reported under.
    static func archiveCard(_ id: String) -> String { "archive." + id }

    /// Archives the project, back on Home (where its card says so if it fails), with a moment to take it back.
    func archive(_ p: Project) {
        let model = projects
        home()
        Task {
            guard await model.perform(Self.archiveCard(p.id), { try await model.archive(p.id) }) else { return }
            let u = IOSProjectUndo(id: p.id, name: p.name)
            withAnimation(Motion.layout) { undo = u }
            AccessibilityNotification.Announcement(String(localized: "Archived “\(p.name)”")).post()
            try? await Task.sleep(for: AppModel.queueUndoWindow)
            if undo == u { withAnimation(Motion.layout) { undo = nil } }
        }
    }

    func restore(_ id: String) {
        let model = projects
        if undo?.id == id { withAnimation(Motion.layout) { undo = nil } }
        Task { await model.perform(Self.archiveCard(id)) { try await model.restore(id) } }
    }
}
#endif
