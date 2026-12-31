import SwiftUI

/// A project's tasks in the pane: the dispatch graph, what waits on the user (a card with the answer in place), then the
/// rest by status as plain rows. One flat list by task, so a row whose status changes travels to its new group.
struct MacProjectTaskList: View {
    let project: Project
    let state: MacProjectsState
    /// The pane's: a short one folds the graph.
    let height: CGFloat

    /// nil until the user folds or unfolds it: it is open once everything is done.
    @State private var doneOpen: Bool?
    @State private var showsAllDone = false
    @Environment(\.macProjectThreads) private var threads

    private static let doneShown = 5
    private static let shortHeight: CGFloat = 360

    private var projects: ProjectsModel { .shared }
    private var short: Bool { height < Self.shortHeight }
    private var allDone: Bool { project.counts.total > 0 && project.counts.done == project.counts.total && project.coordinator.pending == 0 }
    private var showsDone: Bool { doneOpen ?? allDone }

    private enum Row: Identifiable {
        case header(ProjectTaskStatus, count: Int)
        case coordinator(ProjectWaitingItem)
        case waiting(ProjectTask, ProjectWaitingItem)
        /// `first`: under its group's header.
        case task(ProjectTask, first: Bool)
        case more

        var id: String {
            switch self {
            case .header(let s, _): "header." + s.rawValue
            case .coordinator: "coordinator"
            case .waiting(let t, _), .task(let t, _): "task." + t.id
            case .more: "more"
            }
        }

        var taskId: String? {
            switch self {
            case .waiting(let t, _), .task(let t, _): t.id
            case .header, .coordinator, .more: nil
            }
        }
    }

    private var rows: [Row] {
        var out: [Row] = []
        let waiting = projects.waiting(in: project)
        if !waiting.isEmpty {
            out.append(.header(.waitingOnYou, count: waiting.count))
            for item in waiting { out.append(item.task.map { .waiting($0, item) } ?? .coordinator(item)) }
        }
        for status in [ProjectTaskStatus.working, .readyForReview] {
            let tasks = project.tasks(status)
            guard !tasks.isEmpty else { continue }
            out.append(.header(status, count: tasks.count))
            out += plain(tasks)
        }
        let done = project.tasks(.done)
        if !done.isEmpty {
            out.append(.header(.done, count: done.count))
            if showsDone {
                out += plain(showsAllDone ? done : Array(done.prefix(Self.doneShown)))
                if !showsAllDone, done.count > Self.doneShown { out.append(.more) }
            }
        }
        return out
    }

    private func plain(_ tasks: [ProjectTask]) -> [Row] {
        tasks.enumerated().map { .task($1, first: $0 == 0) }
    }

    var body: some View {
        let rows = rows
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) { top }
                    ForEach(rows) { row in
                        view(row)
                            .transition(threads?.isTaskStaged(row.taskId) == true ? .identity : Motion.reveal)
                    }
                }
                .padding(12)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
                .animation(Motion.layout, value: rows.map(\.id))
                .animation(Motion.layout, value: project.wakes.held)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MacProjectThreadSpace.name)) } action: { rect in
                threads?.reportPaneViewport(rect)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting || phase == .decelerating {
                    threads?.interrupt()
                }
            }
            // its Undo stands at the list's end, not over the coordinator's composer
            .projectTaskHost()
            .onAppear {
                // back from a task: where it was in the list
                if let left = state.leftTaskId { proxy.scrollTo("task." + left, anchor: .center) }
            }
        }
    }

    @ViewBuilder private var top: some View {
        if project.tasks.isEmpty {
            ProjectsEmptyState(kind: .noTasks, action: { withAnimation(Motion.layout) { state.openCoordinator() } })
                .frame(maxWidth: .infinity)
                .padding(.vertical, short ? 4 : 20)
        } else {
            ProjectDispatchGraph(project: project, style: .hero, onOpenTask: { id in withAnimation(Motion.layout) { state.openTask(id) } }, tight: short)
        }
        if project.wakes.held {
            ProjectHeldCard(project: project)
                .transition(Motion.reveal)
        }
        if allDone {
            Label("All done", systemImage: "checkmark.seal.fill")
                .font(Theme.MacFont.trayTitle)
                .foregroundStyle(Theme.success)
                .padding(.horizontal, 4)
                .frame(height: 28)
                .transition(Motion.pop)
        }
    }

    @ViewBuilder private func view(_ row: Row) -> some View {
        switch row {
        case .header(let status, let count):
            MacTaskGroupHeader(status: status, count: count, open: status == .done ? showsDone : nil) {
                withAnimation(Motion.disclose) { doneOpen = !showsDone }
            }
        case .coordinator(let item):
            ProjectWaitCard(item: item, showsProject: false)
                .padding(.bottom, 8)
        case .waiting(let task, let item):
            MacProjectThreadRowSlot(taskId: task.id, iconOffset: CGPoint(x: 24, y: 24)) {
                ProjectWaitCard(item: item, showsProject: false)
                    .padding(.bottom, 8)
            }
        case .task(let task, let first):
            MacProjectThreadRowSlot(taskId: task.id, iconOffset: MacProjectTaskRow.iconCenterOffset) {
                MacProjectTaskRow(project: project, task: task, divided: !first)
            }
        case .more:
            Button("Show All") { withAnimation(Motion.layout) { showsAllDone = true } }
                .buttonStyle(.borderless)
                .font(Theme.MacFont.trayDetail)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
        }
    }
}

private struct MacTaskGroupHeader: View {
    let status: ProjectTaskStatus
    let count: Int
    /// nil: the group does not fold.
    let open: Bool?
    let toggle: () -> Void

    var body: some View {
        Group {
            if let open {
                Button(action: toggle) { label(open) }
                    .buttonStyle(.plain)
                    .accessibilityValue(open ? Text("Expanded") : Text("Collapsed"))
            } else {
                label(nil)
            }
        }
        .padding(.top, 10)
        .accessibilityAddTraits(.isHeader)
    }

    private func label(_ open: Bool?) -> some View {
        let style = ProjectStatusStyle(status)
        return HStack(spacing: MacProjectTaskRow.gap) {
            Image(systemName: status == .waitingOnYou ? "hand.raised.fill" : style.symbol)
                .font(.system(size: 11.5))
                .foregroundStyle(style.color)
                .frame(width: MacProjectTaskRow.icon)
            Text(verbatim: style.label).sectionLabelStyle()
            Text(count, format: .number)
                .font(Theme.MacFont.meta.monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.numericText())
            Spacer(minLength: 4)
            if let open {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .rotationEffect(.degrees(open ? 0 : -90))
            }
        }
        .padding(.horizontal, MacProjectTaskRow.inset)
        .frame(height: 26)
        .contentShape(Rectangle())
    }
}
