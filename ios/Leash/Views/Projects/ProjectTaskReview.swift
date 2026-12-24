import SwiftUI

/// A task that is ready: merge its worktree first when it has one, then mark it done. Two steps, never chained.
struct ProjectReviewActions: View {
    let project: Project
    let task: ProjectTask
    let reply: () -> Void
    private var projects: ProjectsModel { .shared }

    var body: some View {
        let commands = ProjectTaskCommands(project: project, task: task)
        ProjectTaskButtons {
            Button(action: reply) { Text("Reply").lineLimit(1).trayButtonWidth() }.buttonStyle(.glass)
            if task.hasOpenWorktree { more(commands) }
        } primary: {
            if task.hasOpenWorktree {
                Button { commands.merge() } label: { label("Merge", busy: commands.isBusy) }
                    .buttonStyle(.glassProminent)
                    .disabled(!commands.canChangeWorktree)
            } else {
                Button { commands.finish() } label: { label("Mark as Done", busy: commands.isBusy) }
                    .buttonStyle(.glassProminent)
                    .disabled(!commands.canFinish)
            }
        }
        .disabled(commands.isBusy || !commands.canReply)
    }

    private func label(_ title: LocalizedStringKey, busy: Bool) -> some View {
        HStack(spacing: 6) {
            if busy { ActivitySpinner(size: 14, color: .white) }
            Text(title).bold().lineLimit(1)
        }
        .trayButtonWidth()
    }

    private func more(_ commands: ProjectTaskCommands) -> some View {
        Menu {
            Button { commands.finish() } label: { Label("Mark as Done", systemImage: "checkmark.circle") }
            Button(role: .destructive) { commands.askToRemoveWorktree() } label: { Label("Remove Worktree…", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis").frame(width: 22, height: 22)
        }
        #if os(macOS)
        .menuStyle(.button)
        .fixedSize()
        #endif
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .accessibilityLabel("More")
    }
}
