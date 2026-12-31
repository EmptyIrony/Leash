import SwiftUI

/// A project's tasks at a glance, over the coordinator: the timeline, and beside it one line per task, what waits on the
/// user first. It is as tall as its rows and says so (MacProjectsState.paneNeeds); in less room the rows scroll and the
/// timeline stays.
struct MacProjectOverview: View {
    let project: Project
    let state: MacProjectsState
    let size: CGSize

    @State private var rowsHeight: CGFloat = 0
    /// The task whose strand is under the pointer.
    @State private var picked: String?
    @Environment(\.macProjectThreads) private var threads

    private static let top: CGFloat = 4
    private static let bottom: CGFloat = 8
    private static let groupGap: CGFloat = 10

    enum Row: Identifiable {
        case waiting(ProjectWaitingItem)
        case task(ProjectTask)
        /// Between two groups, by the one under it.
        case gap(String)
        case done(count: Int)

        var id: String {
            switch self {
            case .waiting(let item): item.task.map { "task." + $0.id } ?? "coordinator"
            case .task(let t): "task." + t.id
            case .gap(let s): "gap." + s
            case .done: "done"
            }
        }

        var taskId: String? {
            switch self {
            case .waiting(let item): item.task?.id
            case .task(let t): t.id
            case .gap, .done: nil
            }
        }
    }

    /// From top to bottom, as the arrow keys go through them.
    static func rows(of project: Project, doneOpen: Bool) -> [Row] {
        let done = project.tasks(.done)
        let groups: [(String, [Row])] = [
            ("waiting", ProjectsModel.shared.waiting(in: project).map { .waiting($0) }),
            ("working", project.tasks(.working).map { .task($0) }),
            ("review", project.tasks(.readyForReview).map { .task($0) }),
            ("done", done.isEmpty ? [] : [.done(count: done.count)] + (doneOpen ? done.map { .task($0) } : [])),
        ]
        return Array(groups.filter { !$0.1.isEmpty }.map { [.gap($0.0)] + $0.1 }.joined().dropFirst())
    }

    var body: some View {
        let rows = Self.rows(of: project, doneOpen: state.showsDoneTasks)
        let graph = graphHeight
        let inside = max(0, size.height - Self.top - Self.bottom)
        HStack(alignment: .top, spacing: 20) {
            if graph > 0 {
                ProjectGraphHero(project: project, tight: false, isBare: true, onPick: { picked = $0 }, open: open)
                    .frame(width: MacProjectLayout.timelineWidth(in: size.width))
                    // in the middle of what stands beside it
                    .frame(height: max(graph, min(rowsHeight, inside)))
            }
            list(rows)
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.top, Self.top)
        .padding(.bottom, Self.bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .projectTaskHost()
        .onChange(of: rowsHeight > 0 ? max(rowsHeight, graph) : 0) { _, height in
            if height > 0 { state.paneNeeds(height + Self.top + Self.bottom + MacProjectLayout.tabBarHeight, for: .overview) }
        }
    }

    /// 0: nothing open and nothing finished lately, so no timeline.
    private var graphHeight: CGFloat {
        let plan = DispatchGraphLayout.Plan(tasks: project.tasks, now: Date(), metrics: .hero)
        return plan.open.isEmpty && plan.done.isEmpty ? 0 : DispatchGraphLayout.Metrics.heroHeight(lanes: plan.lanes)
    }

    private func list(_ rows: [Row]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ProjectHeldCard(project: project)
                        .padding(.bottom, project.wakes.held ? 8 : 0)
                    if rows.isEmpty { nothing }
                    ForEach(rows) { row in
                        view(row)
                            .transition(threads?.isTaskStaged(row.taskId) == true ? .identity : Motion.reveal)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(Motion.layout, value: rows.map(\.id))
                .animation(Motion.layout, value: project.wakes.held)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowsHeight = $0 }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(MacProjectThreadSpace.name)) } action: { rect in
                threads?.reportPaneViewport(rect)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting || phase == .decelerating {
                    threads?.interrupt()
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear {
                if let left = state.leftTaskId { proxy.scrollTo("task." + left) }
            }
            .onChange(of: state.cursorTaskId) { _, id in
                if let id { withAnimation(Motion.quick) { proxy.scrollTo("task." + id) } }
            }
        }
    }

    private var nothing: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("No Tasks Yet")
                .font(Theme.MacFont.trayTitle)
                .foregroundStyle(Theme.textPrimary)
            Text("Ask the coordinator for something. It hands the work out as tasks.")
                .font(Theme.MacFont.trayBody)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func view(_ row: Row) -> some View {
        switch row {
        case .waiting(let item):
            if let task = item.task {
                MacProjectThreadRowSlot(taskId: task.id, iconOffset: MacProjectOverviewRow.iconCenterOffset) {
                    MacProjectWaitingRow(item: item, isLit: isLit(task.id), isSelected: isSelected(task.id))
                }
            } else {
                MacProjectWaitingRow(item: item, isLit: isLit(nil), isSelected: isSelected(nil))
            }
        case .task(let task):
            MacProjectThreadRowSlot(taskId: task.id, iconOffset: MacProjectOverviewRow.iconCenterOffset) {
                MacProjectOverviewRow(project: project, task: task, isLit: isLit(task.id), isSelected: isSelected(task.id))
            }
        case .gap:
            Color.clear.frame(height: Self.groupGap)
        case .done(let count):
            MacProjectDoneRow(count: count, isOpen: state.showsDoneTasks) {
                withAnimation(Motion.disclose) { state.showsDoneTasks.toggle() }
            }
        }
    }

    private func isLit(_ id: String?) -> Bool { id != nil && id == picked }
    private func isSelected(_ id: String?) -> Bool { id != nil && id == state.cursorTaskId }
    private func open(_ id: String) { withAnimation(Motion.layout) { state.openTask(id) } }
}
