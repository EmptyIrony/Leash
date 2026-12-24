import SwiftUI

/// What a task's cards and menus open outside themselves: the hand-off, a question's form, the worktree question, and
/// the Undo after Mark as Done. A card can leave its list while one of these is up (its status moved, the row was
/// recycled), so none of them belongs to a card: the page shows them (`projectTaskHost()`).
@Observable
@MainActor
final class ProjectTaskPresenter {
    static let shared = ProjectTaskPresenter()

    enum Sheet: Identifiable {
        case handOff(projectId: String, taskId: String)
        case question(PendingRequest)

        var id: String {
            switch self {
            case .handOff(_, let taskId): "handoff " + taskId
            case .question(let request): "question " + request.key
            }
        }
    }

    /// A worktree about to be removed; `unmerged`: the bridge said work would be lost.
    struct Removal: Equatable {
        let projectId: String
        let taskId: String
        var unmerged = false
    }

    struct Undo: Identifiable {
        let id = UUID()
        let title: String
        let action: @MainActor () async -> Void
    }

    private(set) var sheet: Sheet?
    private(set) var removal: Removal?
    private(set) var undo: Undo?
    /// The task whose detail takes the keyboard as it opens: Reply was chosen in a menu or by a swipe.
    var replyTo: String?

    /// The pages on screen that can show these, the front one last; `owner` has what is up now.
    @ObservationIgnored private var hosts: [UUID] = []
    private(set) var owner: UUID?

    // MARK: hosts

    func join(_ host: UUID) {
        hosts.removeAll { $0 == host }
        hosts.append(host)
    }

    /// Its window came to the front. A page under another one gets this too and must not take over.
    func raise(_ host: UUID) {
        if hosts.contains(host) { join(host) }
    }

    func leave(_ host: UUID) {
        hosts.removeAll { $0 == host }
        if owner == host { owner = hosts.last }
    }

    // MARK: showing

    func show(_ s: Sheet) {
        owner = hosts.last
        sheet = s
    }

    func askRemoval(_ r: Removal) {
        owner = hosts.last
        removal = r
    }

    func closeSheet() { sheet = nil }
    func closeRemoval() { removal = nil }

    func offerUndo(of title: String, _ action: @escaping @MainActor () async -> Void) {
        let u = Undo(title: title, action: action)
        owner = hosts.last
        withAnimation(Motion.layout) { undo = u }
        AccessibilityNotification.Announcement(String(localized: "Marked as done")).post()
        Task {
            try? await Task.sleep(for: AppModel.queueUndoWindow)
            if undo?.id == u.id { withAnimation(Motion.layout) { undo = nil } }
        }
    }

    func takeUndo() {
        guard let u = undo else { return }
        Haptics.selection()
        withAnimation(Motion.layout) { undo = nil }
        Task { await u.action() }
    }
}

extension View {
    /// On a page that shows task cards or a task: their hand-off sheet, question form, worktree question and Undo pill.
    /// Pages may nest; the front one shows them.
    func projectTaskHost() -> some View { modifier(ProjectTaskHost()) }
}

private struct ProjectTaskHost: ViewModifier {
    @State private var id = UUID()
    @Environment(\.appearsActive) private var active
    private var presenter: ProjectTaskPresenter { .shared }
    private var projects: ProjectsModel { .shared }

    private var sheet: Binding<ProjectTaskPresenter.Sheet?> {
        Binding(get: { presenter.owner == id ? presenter.sheet : nil }, set: { if $0 == nil { presenter.closeSheet() } })
    }

    private var asksRemoval: Binding<Bool> {
        Binding(get: { presenter.owner == id && presenter.removal != nil }, set: { if !$0 { presenter.closeRemoval() } })
    }

    private var removalTitle: Text {
        presenter.removal?.unmerged == true ? Text("This worktree has work that is not merged") : Text("Remove Worktree?")
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if presenter.owner == id, let u = presenter.undo {
                    ProjectTaskUndoPill(title: u.title).transition(Motion.pop)
                }
            }
            .sheet(item: sheet) { sheetContent($0) }
            .confirmationDialog(removalTitle, isPresented: asksRemoval, titleVisibility: .visible, presenting: presenter.removal) { r in
                Button(role: .destructive) { remove(r) } label: {
                    if r.unmerged { Text("Remove Anyway") } else { Text("Remove") }
                }
                Button("Cancel", role: .cancel) {}
            } message: { r in
                if r.unmerged { Text("Removing it loses that work.") } else { Text("Its folder is removed from this computer.") }
            }
            .onAppear { presenter.join(id) }
            .onDisappear { presenter.leave(id) }
            .onChange(of: active) { _, now in if now { presenter.raise(id) } }
    }

    @ViewBuilder private func sheetContent(_ s: ProjectTaskPresenter.Sheet) -> some View {
        switch s {
        case .handOff(let projectId, let taskId):
            if let project = projects.project(projectId), let task = projects.task(taskId, in: projectId) {
                ProjectHandoffSheet(project: project, task: task)
            } else {
                ProjectTaskGoneView()
            }
        case .question(let request):
            ProjectQuestionSheet(request: request)
        }
    }

    private func remove(_ r: ProjectTaskPresenter.Removal) {
        guard let project = projects.project(r.projectId), let task = projects.task(r.taskId, in: r.projectId) else { return }
        ProjectTaskCommands(project: project, task: task).removeWorktree(force: r.unmerged)
    }
}

/// "Marked “…” as done · Undo".
private struct ProjectTaskUndoPill: View {
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
            Text("Marked “\(title)” as done")
                .font(ProjectTaskFont.text)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            #if os(iOS)
            Spacer(minLength: 4)
            #endif
            Button { ProjectTaskPresenter.shared.takeUndo() } label: {
                Text("Undo")
                    .font(ProjectTaskFont.text.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(minWidth: 44, minHeight: ProjectTaskMetrics.target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
        }
        .padding(.leading, 16).padding(.trailing, 8)
        .padding(.vertical, 3)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Undo")) { ProjectTaskPresenter.shared.takeUndo() }
    }
}

/// An agent's question with every field, from a card; it closes when the question is answered somewhere else.
private struct ProjectQuestionSheet: View {
    let request: PendingRequest
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var answers = ElicitationAnswers()

    var body: some View {
        let spec = ElicitationSpec(request)
        form(spec)
            .onChange(of: model.pending[request.key] == nil) { _, gone in if gone { dismiss() } }
    }

    @ViewBuilder private func form(_ spec: ElicitationSpec) -> some View {
        #if os(macOS)
        MacQuestionSheet(spec: spec, answers: answers, submit: { submit(spec) }, skip: skip)
        #else
        QuestionSheet(spec: spec, answers: answers, submit: { submit(spec) }, skip: skip)
        #endif
    }

    private func submit(_ spec: ElicitationSpec) {
        model.answerElicitation(request, action: "accept", content: answers.content(spec))
        dismiss()
    }

    private func skip() {
        model.answerElicitation(request, action: "decline")
        dismiss()
    }
}
