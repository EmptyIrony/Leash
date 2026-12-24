import SwiftUI

/// A task on the board: who has it, where it stands, its latest news or what came of it, and what it waits for with the
/// answer in place. The card opens the task.
struct ProjectTaskCard: View {
    // tap / click → projectRouter.openTask
    let project: Project
    let task: ProjectTask
    var selected = false
    var showsFooter = true

    var body: some View {
        ProjectTaskCardContent(project: project, task: task, request: ProjectsModel.shared.request(for: task),
                               showsProject: false, selected: selected, showsFooter: showsFooter)
    }
}

/// The card's content, also ProjectWaitCard's (there with the project it belongs to).
struct ProjectTaskCardContent: View {
    let project: Project
    let task: ProjectTask
    let request: PendingRequest?
    let showsProject: Bool
    var selected = false
    var showsFooter = true

    @Environment(\.projectRouter) private var router
    /// Reply was pressed: the field opens in the card.
    @State private var replying = false

    var body: some View {
        VStack(alignment: .leading, spacing: ProjectTaskMetrics.spacing) {
            Button(action: open) { head }
                .buttonStyle(.pressable(scale: 0.98))
                .accessibilityHint(Text("Open Task"))
            actions
            ProjectTaskErrors(keys: [task.id, task.replyKey])
            if showsFooter { ProjectTaskFooter(task: task) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { selection }
        .projectCard(attention: task.needsYou)
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .onTapGesture(perform: open)
        .projectTaskActions(project: project, task: task)
        .animation(Motion.layout, value: task.status)
        .onChange(of: task.status) { _, _ in replying = false }
    }

    /// Over the card's own fill and under its content, out to the card's edge.
    @ViewBuilder private var selection: some View {
        if selected {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            #if os(macOS)
            shape.fill(Theme.macSelectedBg).padding(-ProjectTaskMetrics.cardInset)
            #else
            shape.fill(Theme.accent.opacity(0.10)).padding(-ProjectTaskMetrics.cardInset)
            #endif
        }
    }

    // MARK: who, what, where it stands

    private var head: some View {
        VStack(alignment: .leading, spacing: ProjectTaskMetrics.spacing) {
            ProjectTaskHeadline(project: project, task: task, showsProject: showsProject)
            if !task.needsYou { news }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var news: some View {
        switch task.status {
        case .working, .waitingOnYou:
            ProjectTaskStepLine(step: task.step, live: task.running && task.handoff == nil)
        case .readyForReview, .done:
            Group {
                if task.headline.isEmpty { Text("No news yet") } else { Text(MarkdownView.inline(task.headline, size: ProjectTaskFont.textSize)) }
            }
            .font(ProjectTaskFont.text)
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        }
    }

    // MARK: what can be done

    @ViewBuilder private var actions: some View {
        switch task.status {
        case .waitingOnYou:
            ProjectWaitBlock(project: project, task: task, request: request, replying: replying, reply: startReply)
        case .readyForReview:
            ProjectReviewActions(project: project, task: task, reply: startReply)
        case .working, .done:
            EmptyView()
        }
        if replying || task.wait?.reason == .decision {
            ProjectReplyInline(project: project, task: task, takesFocus: replying) {
                withAnimation(Motion.disclose) { replying = false }
            }
            .transition(Motion.reveal)
        }
    }

    private func startReply() { withAnimation(Motion.disclose) { replying.toggle() } }

    private func open() { router.openTask(project.id, task.id) }
}

/// Agent, title, status, and (on a wait card) the project.
private struct ProjectTaskHeadline: View {
    let project: Project
    let task: ProjectTask
    let showsProject: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProjectTaskAgentDisc(agent: task.agent)
            if typeSize.isAccessibilitySize {
                stacked
            } else {
                // a long status leaves the title too little room beside it: then it goes under
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        words.frame(minWidth: 130, idealWidth: 130, maxWidth: .infinity, alignment: .leading)
                        ProjectStatusPill(task: task).fixedSize()
                    }
                    stacked
                }
            }
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 6) {
            words
            ProjectStatusPill(task: task)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: task.title)
                .font(ProjectTaskFont.title)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 5) {
                if showsProject {
                    Circle().fill(project.tint.color).frame(width: 7, height: 7).accessibilityHidden(true)
                    Text(verbatim: project.name + " · " + ProjectsModel.shared.agentLabel(task.agent))
                } else {
                    Text(verbatim: ProjectsModel.shared.agentLabel(task.agent))
                }
            }
            .font(ProjectTaskFont.meta)
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1)
        }
    }
}

/// A task's latest news. While its agent works it is one line that is replaced in place, once a second at most.
struct ProjectTaskStepLine: View {
    let step: String
    let live: Bool
    @State private var shown: String?
    @State private var changed = Date.distantPast

    var body: some View {
        let line = shown ?? step
        ZStack(alignment: .leading) {
            if line.isEmpty {
                Text("No news yet").font(ProjectTaskFont.text).foregroundStyle(Theme.textTertiary)
            } else if live {
                Text(verbatim: line)
                    .font(Theme.mono)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .shimmer()
                    .id(line)
                    .transition(Motion.swap)
            } else {
                Text(verbatim: line)
                    .font(ProjectTaskFont.text)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: step) {
            let rest = 1 - Date().timeIntervalSince(changed)
            if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
            guard !Task.isCancelled, shown != step else { return }
            changed = Date()
            if shown == nil { shown = step } else { withAnimation(Motion.quick) { shown = step } }
        }
    }
}

/// What the task came to so far: time, files, checks, its worktree. Parts with nothing to say are left out.
struct ProjectTaskFooter: View {
    let task: ProjectTask

    /// Work on a task that is done and not merged is easy to forget.
    private var worktreeNeedsCare: Bool {
        guard task.status == .done, let w = task.worktree, w.state == .active else { return false }
        return w.dirty || w.ahead > 0
    }

    private var isEmpty: Bool {
        let s = task.stats
        return task.activeSeconds(until: Date()) < 1 && s.files == 0 && s.checksPassed == 0 && s.checksFailed == 0 && task.isolation == .shared
    }

    var body: some View {
        if !isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { parts }
                VStack(alignment: .leading, spacing: 4) { parts }
            }
            .font(ProjectTaskFont.stats)
            .foregroundStyle(Theme.textTertiary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var parts: some View {
        activeTime
        if task.stats.files > 0 { ProjectDiffStat(files: task.stats.files, adds: task.stats.adds, dels: task.stats.dels) }
        if task.stats.checksPassed > 0 {
            check(task.stats.checksPassed, symbol: "checkmark.seal.fill", color: Theme.success)
                .accessibilityLabel(Text("Checks passed: \(task.stats.checksPassed)"))
        }
        if task.stats.checksFailed > 0 {
            check(task.stats.checksFailed, symbol: "xmark.seal.fill", color: Theme.danger)
                .accessibilityLabel(Text("Checks failed: \(task.stats.checksFailed)"))
        }
        if task.isolation == .worktree {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(worktreeNeedsCare ? Theme.attention : Theme.textTertiary)
                Text("worktree")
            }
        }
    }

    @ViewBuilder private var activeTime: some View {
        if task.running {
            TimelineView(.periodic(from: .now, by: 30)) { tl in time(task.activeSeconds(until: tl.date)) }
        } else {
            time(task.activeSeconds(until: Date()))
        }
    }

    @ViewBuilder private func time(_ seconds: Double) -> some View {
        if seconds >= 1 { Text("\(ProjectTaskTime.active(seconds)) active") }
    }

    private func check(_ n: Int, symbol: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(n, format: .number)
        }
    }
}

/// "3 files +120 −14".
struct ProjectDiffStat: View {
    var files: Int? = nil
    let adds: Int
    let dels: Int

    var body: some View {
        HStack(spacing: 4) {
            if let files { Text("\(files) files") }
            if adds > 0 { Text(verbatim: "+\(adds)").foregroundStyle(Theme.success) }
            if dels > 0 { Text(verbatim: "−\(dels)").foregroundStyle(Theme.danger) }
        }
        .accessibilityElement(children: .combine)
    }
}

enum ProjectTaskTime {
    /// "49m", "1h 3m": seconds only under a minute, so a card's number does not tick.
    static func active(_ seconds: Double) -> String {
        guard seconds >= 60 else { return durationText(seconds) }
        return Duration.seconds(Int64(seconds)).formatted(.units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 2))
    }
}
