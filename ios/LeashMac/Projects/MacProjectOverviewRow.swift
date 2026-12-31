import SwiftUI

/// The look all of the overview's rows share: one grid, a light ground under the pointer or the arrow keys.
private struct MacProjectOverviewLine: ViewModifier {
    let isLit: Bool
    let isSelected: Bool

    static let height: CGFloat = 28
    static let icon: CGFloat = 16
    static let gap: CGFloat = 9
    static let inset: CGFloat = 8

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Self.inset)
            .background(isSelected ? Theme.macSelectedBg : isLit ? Theme.macHoverBg : .clear,
                        in: .rect(cornerRadius: Theme.Radius.row, style: .continuous))
            .contentShape(Rectangle())
            .animation(Motion.quick, value: isLit)
            .animation(Motion.quick, value: isSelected)
    }
}

/// A task in one line: who has it, its title, and how long it works or where it stands. Its next step shows up under the
/// pointer and the arrow keys, beside that column, which does not move.
struct MacProjectOverviewRow: View {
    let project: Project
    let task: ProjectTask
    /// Its strand is under the pointer.
    let isLit: Bool
    let isSelected: Bool

    @Environment(\.projectRouter) private var router
    @State private var hovering = false

    static let iconCenterOffset = CGPoint(x: MacProjectOverviewLine.inset + MacProjectOverviewLine.icon * 0.5,
                                          y: MacProjectOverviewLine.height * 0.5)

    private var commands: ProjectTaskCommands { ProjectTaskCommands(project: project, task: task) }
    private var offersNext: Bool { task.status == .readyForReview && (hovering || isSelected || commands.isBusy) }
    private var isStarting: Bool { task.handoff != nil || (task.status == .working && task.sessionId == nil && !task.running) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: open) { title }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Open Task"))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                if offersNext {
                    MacProjectTaskNextButton(project: project, task: task, prominent: false)
                        .controlSize(.small)
                        .transition(.opacity)
                }
                standing
                    .font(Theme.MacFont.meta.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .macThreadRowWords(task.id, line: 1)
            }
            .frame(height: MacProjectOverviewLine.height)
            ProjectTaskErrors(keys: [task.id, task.replyKey])
                .padding(.leading, MacProjectOverviewLine.icon + MacProjectOverviewLine.gap)
                .padding(.bottom, 4)
        }
        .modifier(MacProjectOverviewLine(isLit: hovering || isLit, isSelected: isSelected))
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: offersNext)
        .help(Text(verbatim: about))
        .projectTaskActions(project: project, task: task)
    }

    private func open() { router.openTask(project.id, task.id) }

    private var title: some View {
        HStack(spacing: MacProjectOverviewLine.gap) {
            AgentIcon(agent: task.agent, size: 15)
                .frame(width: MacProjectOverviewLine.icon)
                .macThreadRowIcon(task.id)
                .accessibilityHidden(true)
            Text(verbatim: task.title)
                .font(Theme.MacFont.trayBody)
                .foregroundStyle(task.status == .done ? Theme.textSecondary : Theme.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .macThreadRowWords(task.id, line: 0)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var standing: some View {
        if isStarting {
            ProjectStatusPill(task: task)
        } else if task.status == .working {
            TimelineView(.periodic(from: .now, by: 30)) { tl in
                Text(verbatim: ProjectTaskTime.active(max(1, task.activeSeconds(until: tl.date))))
            }
        } else if task.status == .readyForReview {
            Text(verbatim: task.statusStyle.label)
        } else if let w = task.worktree, w.state == .active, w.ahead > 0 {
            // work on a task that is done and not merged is easy to forget
            Text("\(w.ahead) ahead").foregroundStyle(Theme.attention)
        }
    }

    /// The whole title, and what the line leaves out.
    private var about: String {
        var parts = [ProjectsModel.shared.agentLabel(task.agent)]
        if task.status == .working, !task.step.isEmpty { parts.append(task.step) }
        if task.stats.files > 0 { parts.append(String(localized: "\(task.stats.files) files") + " +\(task.stats.adds) −\(task.stats.dels)") }
        return task.title + "\n" + parts.joined(separator: " · ")
    }
}

/// Something that waits on the user: what it is and what it asks for, and the answer, without opening it.
struct MacProjectWaitingRow: View {
    /// The coordinator's own when its task is nil.
    let item: ProjectWaitingItem
    let isLit: Bool
    let isSelected: Bool

    @Environment(AppModel.self) private var model
    @Environment(\.projectRouter) private var router
    @State private var hovering = false

    static let iconCenterOffset = CGPoint(x: MacProjectOverviewLine.inset + MacProjectOverviewLine.icon * 0.5,
                                          y: MacProjectOverviewLine.height * 0.5)
    private var projects: ProjectsModel { .shared }

    private var reason: ProjectWaitReason {
        item.task?.wait?.reason ?? (item.request?.isPermission == false ? .question : .permission)
    }

    /// How many the coordinator asked for: only a single one is answered here.
    private var count: Int {
        guard item.task == nil else { return 1 }
        return max(1, item.project.coordinator.sessionId.map { model.pendingFor($0).count } ?? item.project.coordinator.pending)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    words.frame(minWidth: 190, idealWidth: 190, maxWidth: .infinity, alignment: .leading)
                    answer
                }
                VStack(alignment: .leading, spacing: 4) {
                    words
                    answer.padding(.leading, MacProjectOverviewLine.icon + MacProjectOverviewLine.gap)
                }
            }
            if let task = item.task {
                ProjectTaskErrors(keys: [task.id, task.replyKey])
                    .padding(.leading, MacProjectOverviewLine.icon + MacProjectOverviewLine.gap)
            }
        }
        .padding(.vertical, 5)
        .modifier(MacProjectOverviewLine(isLit: hovering || isLit, isSelected: isSelected))
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .contextMenu {
            if let task = item.task { ProjectTaskMenu(project: item.project, task: task, router: router) }
        }
    }

    private func open() {
        if let task = item.task {
            router.openTask(item.project.id, task.id)
        } else if let sid = item.project.coordinator.sessionId {
            router.openSession(sid)
        }
    }

    // MARK: words

    private var words: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: MacProjectOverviewLine.gap) {
                AgentIcon(agent: item.task?.agent ?? item.project.agent, size: 15)
                    .frame(width: MacProjectOverviewLine.icon, height: 17)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if let task = item.task { Text(verbatim: task.title) } else { Text("Coordinator") }
                    }
                    .font(Theme.MacFont.trayBody.weight(.medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    asks
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Open Task"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(Text(verbatim: detail))
    }

    private var asks: some View {
        HStack(spacing: 5) {
            let style = ProjectStatusStyle(.waitingOnYou, reason: reason)
            Image(systemName: style.symbol).imageScale(.small).foregroundStyle(style.color).accessibilityHidden(true)
            Text(verbatim: style.label).foregroundStyle(style.color).layoutPriority(1)
            if !detail.isEmpty {
                Text(verbatim: detail)
                    .font(reason == .permission ? Theme.monoSmall : Theme.MacFont.meta)
                    .foregroundStyle(Theme.textSecondary)
                    .truncationMode(reason == .permission ? .middle : .tail)
            }
        }
        .font(Theme.MacFont.meta)
        .lineLimit(1)
    }

    /// What it asks for, in the agent's or the coordinator's words.
    private var detail: String {
        if count > 1 { return String(localized: "\(count) requests are waiting in the coordinator's conversation") }
        return (item.request?.toolTitle ?? item.task?.wait?.detail ?? "").trimmed.replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: the answer

    private var answer: some View {
        HStack(spacing: 6) { buttons }
            .buttonStyle(.glass)
            .controlSize(.small)
            .lineLimit(1)
            .fixedSize()
            .disabled(projects.isStale)
    }

    @ViewBuilder private var buttons: some View {
        if let request = item.request, count == 1 {
            if request.isPermission {
                Button("Deny") { projects.answer(request, allow: false) }
                Button { projects.answer(request, allow: true) } label: { Text("Allow").fontWeight(.semibold) }
            } else {
                Button("Answer") {
                    // a link to open and confirm has no form: its page shows it
                    if ElicitationSpec(request).url != nil { open() } else { ProjectTaskPresenter.shared.show(.question(request)) }
                }
            }
        } else if let task = item.task {
            let commands = ProjectTaskCommands(project: item.project, task: task)
            Group {
                switch reason {
                case .decision, .failed, .stopped: Button("Reply") { commands.reply(router) }
                case .agentDown: Button("Restart Agent") { commands.restartAgent() }
                case .permission, .question: Button("Open", action: open)
                }
            }
            .disabled(commands.isBusy || commands.isLocked)
        } else {
            Button("Open", action: open)
        }
    }
}

/// The finished ones, folded.
struct MacProjectDoneRow: View {
    let count: Int
    let isOpen: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: MacProjectOverviewLine.gap) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: MacProjectOverviewLine.icon)
                Text(verbatim: ProjectStatusStyle(.done).label)
                    .font(Theme.MacFont.trayBody)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(count, format: .number)
                    .font(Theme.MacFont.meta.monospacedDigit())
                    .contentTransition(.numericText())
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .foregroundStyle(Theme.textSecondary)
            .frame(height: MacProjectOverviewLine.height)
            .modifier(MacProjectOverviewLine(isLit: hovering, isSelected: false))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
    }
}
