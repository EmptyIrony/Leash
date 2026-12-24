import Foundation
import Observation
import SwiftUI

/// One thing in a project that waits on the user: a task, or the coordinator itself (task nil).
struct ProjectWaitingItem: Identifiable {
    let project: Project
    let task: ProjectTask?
    /// The agent's request behind it, when that is what it waits for (Allow / Deny, a question's form).
    let request: PendingRequest?
    let since: Date

    var id: String { project.id + "." + (task?.id ?? "coordinator") }
}

/// The projects as the views draw them: the bridge's board, or the sample (View > Sample Projects, Settings) for trying
/// the screens without agents. Long texts are asked for one at a time and kept here, as are drafts, so moving between
/// panes and tabs loses nothing. Calls are in ProjectsModel+Actions.swift.
@Observable
@MainActor
final class ProjectsModel {
    static let shared = ProjectsModel()

    /// What the Projects screens can show right now.
    enum Availability: Equatable {
        /// Projects are here (possibly none yet).
        case ready
        /// No answer from the bridge yet, or the connection is down with nothing to show meanwhile.
        case connecting
        /// The bridge is connected and has no projects: an older one.
        case unsupported
        /// The bridge's board could not be read (a bridge and app that do not match).
        case unreadable(String)
    }

    /// The user's edit of a project's notes, and the revision it started from.
    struct NotesDraft: Codable, Equatable {
        var text: String
        var revision: Int
    }

    var app: AppModel { .shared }

    var forcesSample = UserDefaults.standard.bool(forKey: "projectsSample") {
        didSet { UserDefaults.standard.set(forcesSample, forKey: "projectsSample") }
    }
    var sample = SampleProjects()
    var isSample: Bool { forcesSample }

    // asked for one at a time
    var details: [String: ProjectTaskDetail] = [:]
    var contexts: [String: ProjectContextResult] = [:]
    var fullReports: [String: ProjectReport] = [:]

    // drafts
    /// Kept on the device until saved or discarded, never sent on their own.
    var notesDrafts: [String: NotesDraft] = UserDefaults.standard.data(forKey: "projectsNotesDrafts")
        .flatMap { try? JSONDecoder().decode([String: NotesDraft].self, from: $0) } ?? [:] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(notesDrafts), forKey: "projectsNotesDrafts") }
    }
    var replyDrafts: [String: String] = [:]

    // calls under way and what failed, by the card (or control) they came from: a task's, project's or report's id
    private(set) var busy: Set<String> = []
    var cardErrors: [String: String] = [:]

    /// Reports that were opened on this device: a new one is marked, and makes its entrance once.
    private(set) var seenReports: [String] = UserDefaults.standard.stringArray(forKey: "projectsSeenReports") ?? [] {
        didSet { UserDefaults.standard.set(seenReports, forKey: "projectsSeenReports") }
    }

    /// The project last looked at, where the Mac's window opens again.
    var lastProjectId: String? = UserDefaults.standard.string(forKey: "projectsLast") {
        didSet { UserDefaults.standard.set(lastProjectId, forKey: "projectsLast") }
    }

    // MARK: the board

    private static let empty = ProjectsBoard(projects: [], archived: [], waiting: 0, updatedAt: 0)

    var board: ProjectsBoard { isSample ? sample.board : (app.projectsBoard ?? Self.empty) }
    var projects: [Project] { board.projects }

    var availability: Availability {
        if isSample { return .ready }
        if let e = app.projectsBoardError { return .unreadable(e) }
        if app.projectsBoard != nil { return .ready }
        // `ready` fills agents and the board together: agents without a board means the bridge has none
        return app.isConnected && !app.agents.isEmpty ? .unsupported : .connecting
    }

    /// The board on screen may be out of date: the connection is down.
    var isStale: Bool { !isSample && !app.isConnected }

    func project(_ id: String?) -> Project? {
        guard let id else { return nil }
        return board.projects.first { $0.id == id }
    }

    func task(_ id: String?, in projectId: String?) -> ProjectTask? {
        guard let id else { return nil }
        return project(projectId)?.tasks.first { $0.id == id }
    }

    /// The project (and task) a conversation belongs to now.
    func owner(ofSession sid: String) -> (project: Project, task: ProjectTask?)? {
        for p in board.projects {
            if p.coordinator.sessionId == sid { return (p, nil) }
            if let t = p.tasks.first(where: { $0.sessionId == sid }) { return (p, t) }
        }
        return nil
    }

    func agentLabel(_ id: String) -> String { isSample ? SampleProjects.label(id) : app.agentLabel(id) }

    // MARK: waiting on the user

    /// The request a task waits for, when its agent asked for one.
    func request(for task: ProjectTask) -> PendingRequest? {
        guard task.status == .waitingOnYou else { return nil }
        if isSample { return sample.requests[task.id] }
        if let key = task.wait?.requestKey, let r = app.pending[key] { return r }
        return task.sessionId.flatMap { app.pendingFor($0).first }
    }

    /// What the coordinator's own conversation waits for.
    func coordinatorRequest(of p: Project) -> PendingRequest? {
        guard !isSample, let sid = p.coordinator.sessionId else { return nil }
        return app.pendingFor(sid).first
    }

    /// What waits in one project, the longest first.
    func waiting(in p: Project) -> [ProjectWaitingItem] {
        var out: [ProjectWaitingItem] = []
        if let r = coordinatorRequest(of: p) { out.append(ProjectWaitingItem(project: p, task: nil, request: r, since: r.createdAt ?? Date(ms: p.updatedAt))) }
        for t in p.tasks where t.status == .waitingOnYou {
            out.append(ProjectWaitingItem(project: p, task: t, request: request(for: t), since: Date(ms: t.wait?.at ?? t.statusAt)))
        }
        return out.sorted { $0.since < $1.since }
    }

    /// What waits over all projects, the longest first.
    var waiting: [ProjectWaitingItem] { projects.flatMap { waiting(in: $0) }.sorted { $0.since < $1.since } }
    var waitingCount: Int { board.waiting }

    // MARK: reports

    func isNew(_ r: ProjectReportHead) -> Bool { !seenReports.contains(r.id) }
    func markSeen(report id: String) { if !seenReports.contains(id) { seenReports = Array((seenReports + [id]).suffix(200)) } }

    // MARK: a call from a card

    /// Runs a call for `card`: one at a time, a haptic for how it went, and its error on that card. Returns whether it worked.
    @discardableResult
    func perform(_ card: String, _ work: @MainActor () async throws -> Void) async -> Bool {
        guard !busy.contains(card) else { return false }
        busy.insert(card)
        defer { busy.remove(card) }
        withAnimation(Motion.disclose) { cardErrors[card] = nil }
        do {
            try await work()
            Haptics.success()
            return true
        } catch is CancellationError {
            return false
        } catch {
            Haptics.error()
            withAnimation(Motion.disclose) { cardErrors[card] = error.localizedDescription }
            return false
        }
    }
}
