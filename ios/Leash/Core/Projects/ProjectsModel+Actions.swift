import Foundation
import SwiftUI

/// The projects/* calls (params and results: BridgeProtocol.swift's Project*). What they change comes back as a
/// {op: "projects"} push. On the sample they change only the sample.
extension ProjectsModel {
    private func call<P: Encodable>(_ method: String, _ params: P, timeout: TimeInterval = 60) async throws -> JSON {
        // reading can be done again at will; a stop made late could stop the task's next turn
        if ["context", "report", "task", "taskStop"].contains(method) {
            return try await app.link.call("projects/" + method, JSON(encoding: params), timeout: timeout)
        }
        return try await app.link.callOnce("projects/" + method, JSON(encoding: params), timeout: timeout)
    }

    // MARK: projects

    /// A new project with its coordinator's conversation. `goal` is the user's first message to it.
    func create(name: String, agent: String, folder: String?, workspace: SessionWorkspaceRef? = nil, tint: ProjectTint, notes: String, goal: String) async throws -> Project {
        guard !isSample else { return sample.create(name: name, agent: agent, folder: folder, tint: tint, goal: goal) }
        let p = ProjectCreateParams(name: name.trimmed, agent: agent, cwd: folder.nonBlank, workspace: workspace, tint: tint, context: notes.nonBlank, goal: goal.nonBlank)
        let made = try await call("create", p, timeout: 120).decoded(as: ProjectResult.self, what: "projects/create result").project
        await holds(made.id)
        return made
    }

    /// The caller opens this project next: the board has it by then, also when the push that brings it is still on its way.
    private func holds(_ id: String) async {
        if project(id) == nil { await refresh() }
    }

    /// Changes what is given: the name, the colour, the folder of tasks to come, whether task news wakes the coordinator.
    func update(_ id: String, name: String? = nil, tint: ProjectTint? = nil, folder: String? = nil, workspace: SessionWorkspaceRef? = nil, wakes: Bool? = nil) async throws {
        guard !isSample else { return }
        _ = try await call("update", ProjectUpdateParams(projectId: id, name: name.nonBlank, tint: tint, cwd: folder.nonBlank, workspace: workspace, wakes: wakes))
    }

    func archive(_ id: String) async throws {
        guard !isSample else { withAnimation(Motion.layout) { sample.archive(id) }; return }
        _ = try await call("archive", ProjectIdParams(projectId: id))
    }

    func restore(_ id: String) async throws {
        guard !isSample else { withAnimation(Motion.layout) { sample.restore(id) }; return }
        _ = try await call("restore", ProjectIdParams(projectId: id))
        await holds(id)
    }

    /// Lets the task news that waits at the limit through to the coordinator.
    func resume(_ id: String) async throws {
        guard !isSample else { return }
        _ = try await call("resume", ProjectIdParams(projectId: id))
    }

    /// A clean conversation for the coordinator, briefed with the notes and the tasks; the old one stays readable.
    func freshCoordinator(_ id: String) async throws {
        guard !isSample else { return }
        _ = try await call("coordinatorReset", ProjectIdParams(projectId: id), timeout: 120)
    }

    /// Asks for the board now (pull to refresh).
    func refresh() async {
        guard !isSample, app.isConnected, app.projectsBoard != nil else { return }
        guard let r = try? await app.link.call("projects/list", .object([:])) else { return }
        app.applyProjectsBoard(r["board"])
        ProjectAlerts.shared.update()
    }

    // MARK: notes

    @discardableResult
    func loadContext(_ id: String) async throws -> ProjectContextResult {
        if isSample { let c = sample.context(id); contexts[id] = c; return c }
        let c = try await call("context", ProjectIdParams(projectId: id)).decoded(as: ProjectContextResult.self, what: "projects/context result")
        if contexts[id] != c { contexts[id] = c }
        return c
    }

    /// Saves the notes as edited from `revision`. Throws `contextChanged` (`BridgeError.isContextChanged`) when they changed
    /// since: load them again and let the user choose.
    func saveContext(_ id: String, markdown: String, revision: Int) async throws {
        guard !isSample else { return }
        let p = ProjectContextSetParams(projectId: id, markdown: markdown, revision: revision)
        contexts[id] = try await call("contextSet", p).decoded(as: ProjectContextResult.self, what: "projects/contextSet result")
    }

    // MARK: reports

    @discardableResult
    func loadReport(_ reportId: String, in id: String) async throws -> ProjectReport {
        if let r = fullReports[reportId] { return r }   // a report never changes
        if isSample { let r = try sample.report(reportId); fullReports[reportId] = r; return r }
        let r = try await call("report", ProjectReportParams(projectId: id, reportId: reportId)).decoded(as: ProjectReport.self, what: "projects/report result")
        fullReports[reportId] = r
        return r
    }

    // MARK: tasks

    /// A task with its record; ask again when its `updatedAt` moves.
    @discardableResult
    func loadDetail(_ taskId: String, in id: String) async throws -> ProjectTaskDetail {
        let d: ProjectTaskDetail
        if isSample { d = try sample.detail(taskId, in: id) } else {
            d = try await call("task", ProjectTaskParams(projectId: id, taskId: taskId)).decoded(as: ProjectTaskDetail.self, what: "projects/task result")
        }
        if details[taskId] != d { details[taskId] = d }
        return d
    }

    /// The user to a task: text, pictures (JPEG) and files already uploaded to its agent's computer (resource_link blocks
    /// from AppModel.upload). Its coordinator's conversation stays out of it.
    func reply(_ text: String, images: [Data] = [], attachments: [JSON] = [], to taskId: String, in id: String) async throws {
        guard !text.trimmed.isEmpty || !images.isEmpty || !attachments.isEmpty else { return }
        guard !isSample else { withAnimation(Motion.layout) { sample.reply(text.trimmed, to: taskId, in: id) }; return }
        if let sid = task(taskId, in: id)?.sessionId { app.userPromptedSessions.insert(sid) }
        let pictures = images.map { TeamImage(mimeType: "image/jpeg", data: $0.base64EncodedString()) }
        let files = try attachments.map { try $0.decoded(as: TeamAttachment.self, what: "attachment") }
        let p = ProjectTaskReplyParams(projectId: id, taskId: taskId, text: text.nonBlank, images: pictures.isEmpty ? nil : pictures,
                                       attachments: files.isEmpty ? nil : files)
        _ = try await call("taskReply", p)
    }

    /// Stops the task's turn.
    func stop(_ taskId: String, in id: String) async throws {
        guard !isSample else { withAnimation(Motion.layout) { sample.set(taskId, in: id, status: .waitingOnYou, reason: .stopped) }; return }
        _ = try await call("taskStop", ProjectTaskParams(projectId: id, taskId: taskId))
    }

    /// Marks a task done, or takes that back.
    func setDone(_ done: Bool, _ taskId: String, in id: String) async throws {
        guard !isSample else { withAnimation(Motion.layout) { sample.set(taskId, in: id, status: done ? .done : .readyForReview) }; return }
        _ = try await call("taskStatus", ProjectTaskStatusParams(projectId: id, taskId: taskId, status: done ? .done : .readyForReview))
    }

    /// Gives a task to another agent; the one that has it writes a note first. `folder`: where the other one works, when it
    /// is on another computer the bridge does not know yet (it throws `needsFolder`, as Team's hand-over does).
    func handOff(_ taskId: String, in id: String, to agent: String, question: String, folder: String? = nil) async throws {
        guard !isSample else { return }
        let p = ProjectTaskHandoffParams(projectId: id, taskId: taskId, to: agent, question: question.nonBlank, cwd: folder.nonBlank)
        _ = try await call("taskHandoff", p)
    }

    /// Merges a task's branch into the project's folder, or removes its worktree. Throws `worktreeUnmerged` when work would
    /// be left out or lost (`force` removes it all the same) and `mergeConflict` when it does not merge cleanly.
    func worktree(_ action: ProjectWorktreeAction, _ taskId: String, in id: String, force: Bool = false) async throws {
        guard !isSample else { return }
        let p = ProjectTaskWorktreeParams(projectId: id, taskId: taskId, action: action, force: force ? true : nil)
        _ = try await call("taskWorktree", p, timeout: 120)
    }

    // MARK: requests

    /// Allow (once) or Deny on the permission a task or the coordinator waits for.
    func answer(_ r: PendingRequest, allow: Bool) {
        guard !isSample else { withAnimation(Motion.layout) { sample.answered(r.key) }; return }
        let options = r.params["options"]?.array ?? []
        let kinds = allow ? ["allow_once", "allow_always"] : ["reject_once", "reject_always"]
        let pick = kinds.lazy.compactMap { k in options.first { $0["kind"]?.string == k } }.first
        app.answerPermission(r, optionId: pick?["optionId"]?.string, kind: pick?["kind"]?.string ?? "")
    }
}

extension AppModel {
    /// True when `sessionId` is the current coordinator conversation of an active project.
    func isProjectCoordinator(_ sessionId: String) -> Bool {
        if let projects = projectsBoard?.projects {
            return projects.contains { $0.coordinator.sessionId == sessionId }
        }
        if let ref = sessions.first(where: { $0.id == sessionId })?.project {
            return ref.taskId == nil && !ref.earlier && !ref.archived
        }
        return false
    }

    /// Every conversation of a project ("agent session").
    static func projectSessions(_ board: ProjectsBoard?) -> Set<String> {
        var out = Set<String>()
        for p in board?.projects ?? [] {
            if let sid = p.coordinator.sessionId { out.insert(p.agent + " " + sid) }
            for t in p.tasks { if let sid = t.sessionId { out.insert(t.agent + " " + sid) } }
        }
        return out
    }

    /// The projects from the bridge ({op: "projects"}, projects/list), read strictly: a board that does not match empties
    /// the screens and says why (ProjectsModel.availability) instead of drawing part of it.
    /// When `live` is true (a live `projects` push), newly added task ids are staged before `projectsBoard` mutates so
    /// incoming Mac rows start collapsed without a single-frame flash.
    func applyProjectsBoard(_ j: JSON?, live: Bool = false) {
        do {
            let board = try j.decodedIfPresent(as: ProjectsBoard.self, what: "projects board")
            projectsBoardError = nil
            #if os(macOS)
            if live, let prev = projectsBoard, let next = board {
                for p in next.projects {
                    guard let old = prev.projects.first(where: { $0.id == p.id }) else { continue }
                    let oldIds = Set(old.tasks.map(\.id))
                    let added = p.tasks.map(\.id).filter { !oldIds.contains($0) }
                    if !added.isEmpty {
                        MacProjectThreadEvents.shared.emitBoardAdded(projectId: p.id, taskIds: added, project: p)
                    }
                }
            }
            #endif
            if board != projectsBoard { withAnimation(Motion.layout) { projectsBoard = board } }
            settleAgents()
        } catch {
            projectsBoard = nil
            projectsBoardError = error.localizedDescription
        }
    }
}

extension ProjectsBoard {
    /// Whose conversation it is: a coordinator's or a task's, now or earlier.
    func agent(ofSession sid: String) -> String? {
        for p in projects {
            if p.coordinator.sessionId == sid { return p.agent }
            if let t = p.tasks.first(where: { $0.sessionId == sid }) { return t.agent }
            let earlier = p.coordinator.earlier + p.tasks.flatMap(\.earlier)
            if let e = earlier.first(where: { $0.sessionId == sid }) { return e.agent }
        }
        return nil
    }
}

extension BridgeError {
    /// The notes changed since the revision they were edited from.
    var isContextChanged: Bool { problem?.kind == .contextChanged }
    /// The task's worktree has work that is not merged.
    var isWorktreeUnmerged: Bool { problem?.kind == .worktreeUnmerged }
    var isMergeConflict: Bool { problem?.kind == .mergeConflict }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private extension Optional where Wrapped == String {
    /// Trimmed, and nil when nothing is left.
    var nonBlank: String? {
        guard let t = self?.trimmed, !t.isEmpty else { return nil }
        return t
    }
}

private extension String {
    var nonBlank: String? { Optional(self).nonBlank }
}
