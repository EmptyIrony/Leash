#if os(macOS)
import SwiftUI

/// The lower edge of a task's page on the Mac: what can be done with the task now, over the line back to its agent.
/// It has a place of its own under the page, so neither ever covers the other.
struct MacProjectTaskDock: View {
    let project: Project
    let task: ProjectTask
    let reply: ProjectReplyState
    let isShort: Bool

    /// Taking it in is the next step. Work that a finished task left in its worktree is easy to forget.
    private var hasActions: Bool { task.status == .readyForReview || (task.status == .done && task.hasOpenWorktree) }

    var body: some View {
        VStack(spacing: 8) {
            if hasActions { actions.transition(Motion.reveal) }
            ProjectReplyField(project: project, task: task, reply: reply, maxLines: isShort ? 2 : 5)
        }
        .frame(maxWidth: 760)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.macSunkenBg)
        .overlay(alignment: .top) { Rectangle().fill(Theme.macHairline).frame(height: 1) }
        .animation(Motion.layout, value: hasActions)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Image(systemName: ProjectStatusStyle(task.status).symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(ProjectStatusStyle(task.status).color)
                .accessibilityHidden(true)
            state
                .font(ProjectTaskFont.meta)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if task.hasOpenWorktree { more }
            MacProjectTaskNextButton(project: project, task: task, prominent: true)
        }
        .frame(minHeight: 28)
        .padding(.leading, 6)
    }

    private var state: Text {
        if let w = task.worktree, w.state == .active { return Text("Can be merged into \(w.base)") }
        return Text("Ready to be marked as done")
    }

    private var more: some View {
        let commands = ProjectTaskCommands(project: project, task: task)
        return Menu {
            if task.status != .done {
                Button { commands.finish() } label: { Label("Mark as Done", systemImage: "checkmark.circle") }
                    .disabled(!commands.canFinish)
            }
            Button(role: .destructive) { commands.askToRemoveWorktree() } label: { Label("Remove Worktree…", systemImage: "trash") }
                .disabled(!commands.canChangeWorktree)
        } label: {
            Image(systemName: "ellipsis").frame(width: 18, height: 16)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .fixedSize()
        .disabled(commands.isBusy)
        .help(Text("More"))
        .accessibilityLabel(Text("More"))
    }
}

/// A task's full conversation and its menu: beside its title, or in the bar that leads back to the list.
struct MacProjectTaskCommands: View {
    let project: Project
    let task: ProjectTask
    @Environment(\.projectRouter) private var router

    var body: some View {
        HStack(spacing: 4) {
            if let sid = task.sessionId {
                Button { router.openSession(sid) } label: {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 28, height: 28)
                        .macHover()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Open Full Conversation"))
                .accessibilityLabel(Text("Open Full Conversation"))
            }
            Menu {
                ProjectTaskMenu(project: project, task: task, router: router)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .customLabelMenu()
            .fixedSize()
            .help(Text("More"))
            .accessibilityLabel(Text("More"))
        }
    }
}
#endif
