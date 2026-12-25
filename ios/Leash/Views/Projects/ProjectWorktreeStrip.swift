import SwiftUI

/// A task's own git worktree: its branch, how far it is from where it began, and what can be done with it.
struct ProjectWorktreeStrip: View {
    let project: Project
    let task: ProjectTask
    #if os(iOS)
    /// Off while the page's main button is Merge.
    var showsMerge = true
    #endif

    var body: some View {
        if let w = task.worktree {
            VStack(alignment: .leading, spacing: ProjectTaskMetrics.spacing) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: w.branch)
                            .font(Theme.mono)
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        state(w)
                    }
                    Spacer(minLength: 0)
                }
                #if os(iOS)
                if w.state == .active { buttons }   // the Mac's are in the page's dock and menu
                #endif
            }
            .projectPageBlock()
            .contextMenu {
                Button { ProjectTaskToast.copy(w.branch) } label: { Label("Copy Branch Name", systemImage: "arrow.triangle.branch") }
                Button { ProjectTaskToast.copy(w.path) } label: { Label("Copy Path", systemImage: "doc.on.doc") }
            }
            .animation(Motion.layout, value: w.state)
        }
    }

    @ViewBuilder private func state(_ w: ProjectWorktree) -> some View {
        Group {
            switch w.state {
            case .active:
                // the badge goes under the numbers when they do not share the line
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { distance(w) }
                    VStack(alignment: .leading, spacing: 4) { distance(w) }
                }
            case .merged:
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    Text("Merged into \(w.base)")
                }
            case .removed:
                Text("Removed").foregroundStyle(Theme.textTertiary)
            }
        }
        .font(ProjectTaskFont.meta)
        .foregroundStyle(Theme.textSecondary)
    }

    @ViewBuilder private func distance(_ w: ProjectWorktree) -> some View {
        HStack(spacing: 4) {
            Text("from \(w.base)")
            if w.ahead > 0 {
                Text(verbatim: "·")
                Text("\(w.ahead) ahead")
            }
        }
        .lineLimit(1)
        if w.dirty {
            HStack(spacing: 4) {
                Image(systemName: "pencil.circle.fill").foregroundStyle(Theme.attention).accessibilityHidden(true)
                Text("Uncommitted changes").foregroundStyle(Theme.textPrimary)
            }
            .lineLimit(1)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Theme.attention.opacity(0.14), in: .capsule)
        }
    }

    #if os(iOS)
    private var buttons: some View {
        let commands = ProjectTaskCommands(project: project, task: task)
        return HStack(spacing: 8) {
            Button(role: .destructive) { commands.askToRemoveWorktree() } label: { Text("Remove…").lineLimit(1).trayButtonWidth() }
                .buttonStyle(.glass)
            if showsMerge {
                Button { commands.merge() } label: { Text("Merge").lineLimit(1).trayButtonWidth() }
                    .buttonStyle(.glass)
            }
        }
        .controlSize(ProjectTaskMetrics.control)
        .disabled(!commands.canChangeWorktree || commands.isBusy)
    }
    #endif
}
