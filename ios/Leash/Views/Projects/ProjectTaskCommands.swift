import SwiftUI

/// What can be done with a task now, and doing it: one place for its card, its detail, their menus and the iPhone's
/// swipes. A call reports on the task's card (ProjectsModel.busy / cardErrors under the task's id).
@MainActor
struct ProjectTaskCommands {
    let project: Project
    let task: ProjectTask

    private var projects: ProjectsModel { .shared }
    private var presenter: ProjectTaskPresenter { .shared }

    // MARK: what is possible

    var isBusy: Bool { projects.busy.contains(task.id) }
    /// Its agent is being started, or it is on its way to another one: nothing can be said to it yet.
    var isLocked: Bool { task.handoff != nil || (task.status == .working && task.sessionId == nil && !task.running) }
    private var isOpen: Bool { !isLocked && !projects.isStale }

    var canReply: Bool { isOpen }
    var canStop: Bool { isOpen && task.running }
    var canFinish: Bool { isOpen && !task.running && task.status != .done }
    var canReopen: Bool { isOpen && task.status == .done }
    var canHandOff: Bool { isOpen && task.status != .done }
    var canChangeWorktree: Bool { isOpen && !task.running && task.hasOpenWorktree }
    /// A full swipe may mark it done: it is ready and leaves no work in a worktree.
    var finishesOnFullSwipe: Bool { canFinish && task.status == .readyForReview && !task.hasOpenWorktree }
    var branch: String? { task.worktree?.branch }

    // MARK: doing it

    /// Done at once; the page offers Undo (`projectTaskHost()`).
    func finish() {
        let projects = projects, presenter = presenter
        let id = task.id, project = project.id, title = task.title
        Task {
            guard await projects.perform(id, { try await projects.setDone(true, id, in: project) }) else { return }
            presenter.offerUndo(of: title) {
                await projects.perform(id) { try await projects.setDone(false, id, in: project) }
            }
        }
    }

    func reopen() {
        let projects = projects, id = task.id, project = project.id
        Task { await projects.perform(id) { try await projects.setDone(false, id, in: project) } }
    }

    func stop() {
        let projects = projects, id = task.id, project = project.id
        Task { await projects.perform(id) { try await projects.stop(id, in: project) } }
    }

    func restartAgent() {
        let projects = projects, agent = task.agent
        Task {
            await projects.perform(task.id) {
                guard !projects.isSample else { return }
                _ = try await projects.app.link.call("bridge/restartAgent", JSON(encoding: AgentParams(agent: agent)))
            }
        }
    }

    func handOff() { presenter.show(.handOff(projectId: project.id, taskId: task.id)) }

    func merge() {
        guard let base = task.worktree?.base else { return }
        let projects = projects, id = task.id, project = project.id
        Task {
            guard await projects.perform(id, { try await projects.worktree(.merge, id, in: project) }) else { return }
            ProjectTaskToast.show(String(localized: "Merged into \(base)"), symbol: "arrow.triangle.merge")
        }
    }

    func askToRemoveWorktree() { presenter.askRemoval(.init(projectId: project.id, taskId: task.id)) }

    /// Removes the worktree; when that would lose work the bridge refuses, and the user is asked once more.
    func removeWorktree(force: Bool) {
        let projects = projects, presenter = presenter, id = task.id, project = project.id
        Task {
            await projects.perform(id) {
                do {
                    try await projects.worktree(.remove, id, in: project, force: force)
                } catch let e as BridgeError where e.isWorktreeUnmerged && !force {
                    // the first question is still leaving the screen
                    try? await Task.sleep(for: .milliseconds(450))
                    presenter.askRemoval(.init(projectId: project, taskId: id, unmerged: true))
                    throw CancellationError()   // a question, not a failure
                }
            }
        }
    }

    /// Opens the task with the keyboard in its reply.
    func reply(_ router: ProjectRouter) {
        presenter.replyTo = task.id
        router.openTask(project.id, task.id)
    }

    func openConversation(_ router: ProjectRouter) {
        if let sid = task.sessionId { router.openSession(sid) }
    }

    func copyBranch() {
        guard let branch else { return }
        ProjectTaskToast.copy(branch)
    }
}

/// A task's menu: a card's context menu, and the menu a page puts in its bar.
struct ProjectTaskMenu: View {
    let project: Project
    let task: ProjectTask
    let router: ProjectRouter

    var body: some View {
        let commands = ProjectTaskCommands(project: project, task: task)
        if task.sessionId != nil {
            Button { commands.openConversation(router) } label: { Label("Open Full Conversation", systemImage: "bubble.left.and.text.bubble.right") }
        }
        Button { commands.reply(router) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            .disabled(!commands.canReply)
        if task.status != .done {
            Button { commands.handOff() } label: { Label("Hand to Another Agent…", systemImage: "arrow.triangle.swap") }
                .disabled(!commands.canHandOff)
        }
        Divider()
        if task.running {
            Button(role: .destructive) { commands.stop() } label: { Label("Stop Task", systemImage: "stop.fill") }
                .disabled(!commands.canStop)
        }
        if task.status == .done {
            Button { commands.reopen() } label: { Label("Reopen", systemImage: "arrow.uturn.backward.circle") }
                .disabled(!commands.canReopen)
        } else if !task.running {
            Button { commands.finish() } label: { Label("Mark as Done", systemImage: "checkmark.circle") }
                .disabled(!commands.canFinish)
        }
        if let branch = commands.branch {
            Divider()
            Button { commands.copyBranch() } label: { Label("Copy Branch Name", systemImage: "arrow.triangle.branch") }
                .accessibilityHint(Text(verbatim: branch))
            if task.hasOpenWorktree {
                Button(role: .destructive) { commands.askToRemoveWorktree() } label: { Label("Remove Worktree…", systemImage: "trash") }
                    .disabled(!commands.canChangeWorktree)
            }
        }
    }
}

extension View {
    /// The task's context menu, on its card or its row (swipes are the list's own, over ProjectTaskCommands).
    func projectTaskActions(project: Project, task: ProjectTask) -> some View {
        modifier(ProjectTaskActionsModifier(project: project, task: task))
    }
}

private struct ProjectTaskActionsModifier: ViewModifier {
    let project: Project
    let task: ProjectTask
    @Environment(\.projectRouter) private var router

    func body(content: Content) -> some View {
        content.contextMenu { ProjectTaskMenu(project: project, task: task, router: router) }
    }
}
