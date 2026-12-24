#if os(iOS)
import SwiftUI

/// A project's tasks: the dispatch graph, what waits on the user, the latest report, then the tasks by status.
struct IOSProjectTasksList: View {
    let project: Project
    let nav: IOSProjectsNavigator
    let zoom: Namespace.ID
    let landscape: Bool

    /// nil until the user folds or unfolds it: it opens by itself once everything is done.
    @State private var doneFolded: Bool?
    @State private var showsAllDone = false
    @State private var width: CGFloat = 0
    private var projects: ProjectsModel { .shared }
    private static let doneShown = 5

    private var columns: Int { width >= 700 ? 2 : 1 }
    private var allDone: Bool { project.counts.done > 0 && project.counts.done == project.counts.total }

    var body: some View {
        List {
            if project.tasks.isEmpty {
                ProjectsEmptyState(kind: .noTasks) { withAnimation(Motion.quick) { nav.show(.coordinator, of: project.id) } }
                    .frame(maxWidth: .infinity)
                    .projectCardRow()
            } else {
                ProjectDispatchGraph(project: project, style: .hero, onOpenTask: { nav.openTask(project.id, $0) }, tight: landscape)
                    .projectCardRow()
            }
            if project.wakes.held {
                ProjectHeldCard(project: project).projectCardRow()
            }
            if allDone { allDoneRow }
            waitingGroup
            reportGroup
            group(.working)
            group(.readyForReview)
            doneGroup
        }
        .projectCardList()
        .refreshable { await projects.refresh() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(Motion.layout, value: order)
        .animation(Motion.layout, value: project.wakes.held)
    }

    /// Where every card is: a change of status carries it to its new group.
    private var order: [String] {
        ProjectTaskStatus.allCases.flatMap { s in project.tasks(s).map { s.rawValue + $0.id } }
    }

    private var allDoneRow: some View {
        Label("All done", systemImage: "checkmark.seal.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.success)
            .frame(minHeight: 36)
            .projectCardRow()
    }

    // MARK: Groups

    @ViewBuilder private var waitingGroup: some View {
        let items = projects.waiting(in: project)
        if !items.isEmpty {
            IOSProjectGroupHeader(title: ProjectTaskStatus.waitingOnYou.title, count: items.count, symbol: "hand.raised.fill",
                                  color: Theme.attention, prominent: true)
                .projectCardRow()
            IOSProjectCardRows(items: items, columns: columns) { item in
                ProjectWaitCard(item: item, showsProject: false)
                    .modifier(IOSProjectTaskSwipes(project: item.project, task: item.task, enabled: columns == 1))
            }
        }
    }

    @ViewBuilder private var reportGroup: some View {
        if let latest = project.reports.first {
            ProjectReportCard(project: project, head: latest)
                .matchedTransitionSource(id: latest.id, in: zoom)
                .projectCardRow()
            if project.reports.count > 1 {
                linkRow(Text("All Reports (\(project.reports.count))")) { nav.push(.reports(project.id)) }
            }
        }
    }

    @ViewBuilder private func group(_ status: ProjectTaskStatus) -> some View {
        let tasks = project.tasks(status)
        if !tasks.isEmpty {
            IOSProjectGroupHeader(title: status.title, count: tasks.count, symbol: status.symbol, color: status.color)
                .projectCardRow()
            cards(tasks)
        }
    }

    @ViewBuilder private var doneGroup: some View {
        let tasks = project.tasks(.done)
        if !tasks.isEmpty {
            let folded = doneFolded ?? !allDone
            IOSProjectGroupHeader(title: ProjectTaskStatus.done.title, count: tasks.count, symbol: ProjectTaskStatus.done.symbol,
                                  color: ProjectTaskStatus.done.color, collapsed: Binding(get: { folded }, set: { doneFolded = $0 }))
                .projectCardRow()
            if !folded {
                cards(showsAllDone ? tasks : Array(tasks.prefix(Self.doneShown)))
                if !showsAllDone, tasks.count > Self.doneShown {
                    linkRow(Text("Show All")) { withAnimation(Motion.layout) { showsAllDone = true } }
                }
            }
        }
    }

    private func cards(_ tasks: [ProjectTask]) -> some View {
        IOSProjectCardRows(items: tasks, columns: columns) { t in
            ProjectTaskCard(project: project, task: t)
                .modifier(IOSProjectTaskSwipes(project: project, task: t, enabled: columns == 1))
        }
    }

    private func linkRow(_ title: Text, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            title
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.accent)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .projectCardRow()
    }
}

/// A task card's swipes in a list: Mark as Done (or Reopen) and Reply. The coordinator's own card has none.
struct IOSProjectTaskSwipes: ViewModifier {
    let project: Project
    let task: ProjectTask?
    /// Off where two cards share a row: a swipe would not say which one it means.
    let enabled: Bool
    @Environment(\.projectRouter) private var router

    private var commands: ProjectTaskCommands? {
        guard enabled, let task else { return nil }
        return ProjectTaskCommands(project: project, task: task)
    }

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: commands?.finishesOnFullSwipe ?? false) {
                if let c = commands, c.canReopen {
                    Button { c.reopen() } label: { Label("Reopen", systemImage: "arrow.uturn.backward.circle.fill") }
                        .tint(Theme.accent)
                } else if let c = commands, c.canFinish {
                    Button { c.finish() } label: { Label("Mark as Done", systemImage: "checkmark.circle.fill") }
                        .tint(Theme.success)
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if let c = commands, c.canReply {
                    Button { c.reply(router) } label: { Label("Reply", systemImage: "arrowshape.turn.up.left.fill") }
                        .tint(Theme.accent)
                }
            }
    }
}
#endif
