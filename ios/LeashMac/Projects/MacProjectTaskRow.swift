import SwiftUI

/// A task in the pane's list: who has it, its title over the row's full width, what it does right now, and what it came
/// to so far. Flat, as the group's header says where it stands; a task that waits on the user keeps its card.
struct MacProjectTaskRow: View {
    let project: Project
    let task: ProjectTask
    /// The hairline over it.
    let divided: Bool

    @Environment(\.projectRouter) private var router
    @State private var hovering = false
    private var projects: ProjectsModel { .shared }

    static let icon: CGFloat = 18
    static let gap: CGFloat = 8
    static let inset: CGFloat = 8
    static let iconCenterOffset = CGPoint(x: inset + icon * 0.5, y: 9 + icon * 0.5)

    /// Said nowhere else: the group's header has the plain status.
    private var exceptional: Bool { task.handoff != nil || (task.status == .working && task.sessionId == nil && !task.running) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Self.gap) {
                Button(action: open) { words }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Open Task"))
                if task.status == .readyForReview { MacProjectTaskNextButton(project: project, task: task, prominent: false) }
            }
            ProjectTaskErrors(keys: [task.id, task.replyKey])
                .padding(.leading, Self.icon + Self.gap)
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, 9)
        .background {
            if hovering { shape.fill(Theme.macHoverBg) }
        }
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.macHairline)
                .frame(height: 1)
                .padding(.leading, Self.inset + Self.icon + Self.gap)
                .padding(.trailing, Self.inset)
                .opacity(divided ? 1 : 0)
        }
        .contentShape(shape)
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .projectTaskActions(project: project, task: task)
    }

    private func open() { router.openTask(project.id, task.id) }

    private var words: some View {
        HStack(alignment: .top, spacing: Self.gap) {
            AgentIcon(agent: task.agent, size: 16)
                .frame(width: Self.icon, height: Self.icon)
                .macThreadRowIcon(task.id)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: task.title)
                    .font(ProjectTaskFont.title)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .macThreadRowWords(task.id, line: 0)
                news
                    .macThreadRowWords(task.id, line: 1)
                if exceptional {
                    ProjectStatusPill(task: task)
                        .macThreadRowWords(task.id, line: 1)
                }
                facts
                    .macThreadRowWords(task.id, line: 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var news: some View {
        switch task.status {
        case .working, .waitingOnYou:
            if !task.step.isEmpty { ProjectTaskStepLine(step: task.step, live: task.running && task.handoff == nil) }
        case .readyForReview, .done:
            if !task.headline.isEmpty {
                Text(MarkdownView.inline(task.headline, size: 12.5))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    /// Agent, time, and what it changed; wraps the diff onto a second line when a narrow pane cannot fit all on one.
    private var facts: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { lead; ahead; diff }
            if task.stats.files > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) { lead; ahead }
                    ProjectDiffStat(files: task.stats.files, adds: task.stats.adds, dels: task.stats.dels)
                }
            }
            HStack(spacing: 6) { lead; ahead }
            lead
        }
        .font(ProjectTaskFont.meta.monospacedDigit())
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1)
    }

    private var lead: some View {
        TimelineView(.periodic(from: .now, by: 30)) { tl in
            let seconds = task.activeSeconds(until: tl.date)
            Text(verbatim: [projects.agentLabel(task.agent), seconds >= 1 ? ProjectTaskTime.active(seconds) : nil].compactMap(\.self).joined(separator: " · "))
        }
    }

    @ViewBuilder private var ahead: some View {
        if let w = task.worktree, w.state == .active, w.ahead > 0, !task.running {
            HStack(spacing: 6) {
                Text(verbatim: "·").accessibilityHidden(true)
                Text("\(w.ahead) ahead")
                    // work on a task that is done and not merged is easy to forget
                    .foregroundStyle(task.status == .done ? Theme.attention : Theme.textSecondary)
            }
        }
    }

    @ViewBuilder private var diff: some View {
        if task.stats.files > 0 {
            HStack(spacing: 6) {
                Text(verbatim: "·").accessibilityHidden(true)
                ProjectDiffStat(files: task.stats.files, adds: task.stats.adds, dels: task.stats.dels)
            }
        }
    }
}

/// The one next step of a task that can be taken in: merge its worktree, or (with none) mark it done.
struct MacProjectTaskNextButton: View {
    let project: Project
    let task: ProjectTask
    /// The page's own button; a list has several, so there they are quiet.
    let prominent: Bool

    var body: some View {
        let commands = ProjectTaskCommands(project: project, task: task)
        let merges = task.hasOpenWorktree
        let button = Button { if merges { commands.merge() } else { commands.finish() } } label: {
            HStack(spacing: 6) {
                if commands.isBusy { ActivitySpinner(size: 12, color: prominent ? .white : Theme.textSecondary) }
                Text(merges ? "Merge" : "Mark as Done").fontWeight(prominent ? .semibold : .medium).lineLimit(1)
            }
            .fixedSize()
        }
        .disabled(commands.isBusy || !(merges ? commands.canChangeWorktree : commands.canFinish))
        if prominent { button.buttonStyle(.glassProminent) } else { button.buttonStyle(.glass) }
    }
}
