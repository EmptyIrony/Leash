import SwiftUI

/// The workspace's pane: Tasks, Notes and Reports behind a slim tab bar. Over the coordinator it can take the whole
/// window or fold to its bar.
struct MacProjectPane: View {
    let project: Project
    let state: MacProjectsState
    let layout: MacProjectLayout
    var drawsBackground = true

    private var stacked: Bool { layout.kind == .stacked }
    private var collapsed: Bool { stacked && state.paneMode == .collapsed }

    var body: some View {
        VStack(spacing: 0) {
            if layout.kind != .paging {
                MacProjectTabBar(project: project, state: state, foldable: stacked)
                // over the coordinator the divider is the only line
                Rectangle().fill(stacked ? Color.clear : Theme.macHairline).frame(height: 1)
            }
            if !collapsed {
                GeometryReader { geo in content(geo.size) }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(drawsBackground ? Theme.macSunkenBg : Color.clear)
        .clipped()
    }

    @ViewBuilder private func content(_ size: CGSize) -> some View {
        switch state.tab {
        case .tasks:
            MacProjectTasksPane(project: project, state: state, size: size, stacked: stacked)
        case .notes:
            ProjectNotesView(projectId: project.id)
                .id(project.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .reports:
            ScrollView {
                ProjectReportsList(project: project)
                    .padding(16)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct MacProjectTabBar: View {
    let project: Project
    let state: MacProjectsState
    let foldable: Bool
    @Namespace private var selection

    private var projects: ProjectsModel { .shared }
    private var open: Int { project.counts.total - project.counts.done }
    private var folded: Bool { foldable && state.paneMode == .collapsed }

    var body: some View {
        HStack(spacing: 2) {
            tab(.tasks, Text("Tasks"), count: open, dot: waits && state.tab != .tasks ? Theme.attention : nil, says: Text("Waiting on You"))
            tab(.notes, Text("Notes"), count: 0, dot: nil, says: Text(verbatim: ""))
            tab(.reports, Text("Reports"), count: project.reports.count, dot: hasNewReport ? Theme.accent : nil, says: Text("New report"))
            Spacer(minLength: 8)
            if foldable { foldButtons }
        }
        .padding(.horizontal, 10)
        .frame(height: MacProjectLayout.tabBarHeight - 1)
    }

    private var waits: Bool { !projects.waiting(in: project).isEmpty }
    private var hasNewReport: Bool { project.reports.first.map { projects.isNew($0) } ?? false }

    private func tab(_ tab: MacProjectsState.Tab, _ title: Text, count: Int, dot: Color?, says: Text) -> some View {
        let selected = state.tab == tab && !folded
        return Button {
            withAnimation(Motion.layout) { state.openTab(tab) }
        } label: {
            HStack(spacing: 5) {
                title
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                if count > 0 {
                    Text(count, format: .number)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                }
                if let dot {
                    Circle().fill(dot).frame(width: 6, height: 6).transition(Motion.pop)
                }
            }
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Theme.macSelectedBg)
                        .matchedGeometryEffect(id: "tab", in: selection)
                }
            }
            .macHover()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(Motion.quick, value: dot == nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(dot == nil ? Text(verbatim: "") : says)
    }

    @ViewBuilder private var foldButtons: some View {
        let maximized = state.paneMode == .maximized
        icon(maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", maximized ? Text("Restore Size") : Text("Maximize")) {
            state.paneMode = maximized ? .split : .maximized
        }
        icon(folded ? "chevron.down" : "chevron.up", folded ? Text("Restore Size") : Text("Collapse")) {
            state.paneMode = folded ? .split : .collapsed
        }
    }

    private func icon(_ symbol: String, _ label: Text, _ action: @escaping () -> Void) -> some View {
        Button { withAnimation(Motion.layout, action) } label: {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 28)
                .macHover()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The Tasks tab: over the coordinator the tasks at a glance, else their list; an opened task takes the place of either,
/// with a way back.
private struct MacProjectTasksPane: View {
    let project: Project
    let state: MacProjectsState
    let size: CGSize
    /// Over the coordinator.
    let stacked: Bool

    @Environment(\.projectRouter) private var router
    @FocusState private var focused: Bool

    private var shown: ProjectTask? { project.tasks.first { $0.id == state.taskId } }

    var body: some View {
        Group {
            if let task = shown {
                VStack(spacing: 0) {
                    MacProjectTaskBar(task: task, isRuled: !stacked, close: close)
                    detail(task)
                }
                .transition(Platform.reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            } else if stacked {
                MacProjectOverview(project: project, state: state, size: size)
                    .transition(.opacity)
            } else {
                MacProjectTaskList(project: project, state: state, height: size.height)
                    .transition(.opacity)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.escape) {
            guard state.taskId != nil else { return .ignored }
            close()
            return .handled
        }
        .onKeyPress(keys: [.upArrow, .downArrow]) { step($0.key == .downArrow ? 1 : -1) }
        .onKeyPress(.return) {
            guard shown == nil, let id = state.cursorTaskId else { return .ignored }
            router.openTask(project.id, id)
            return .handled
        }
        .onKeyPress(keys: ["r"]) { $0.modifiers.isEmpty ? reply() : .ignored }
        .onChange(of: state.taskId) { _, id in if id != nil, !state.opensReply { focused = true } }
        .onChange(of: focused) { _, now in if !now, shown == nil { state.cursorTaskId = nil } }
    }

    private func detail(_ task: ProjectTask) -> some View {
        let style = MacProjectTaskPageStyle(
            isShort: size.height < 340, isRuled: !stacked,
            onHeight: { state.paneNeeds($0 + MacProjectTaskBar.height + MacProjectLayout.tabBarHeight, for: .page) },
            onReplyClosed: { focused = true }
        )
        return ProjectTaskDetailView(projectId: project.id, taskId: task.id, style: style)
            .id(task.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func close() { withAnimation(Motion.layout) { state.closeTask() } }

    // MARK: keys

    private func step(_ by: Int) -> KeyPress.Result {
        guard shown == nil, stacked else { return .ignored }
        let ids = MacProjectOverview.rows(of: project, doneOpen: state.showsDoneTasks).compactMap(\.taskId)
        guard let next = MacProjectLayout.neighbour(of: state.cursorTaskId, step: by, in: ids) else { return .ignored }
        withAnimation(Motion.quick) { state.cursorTaskId = next }
        return .handled
    }

    /// R: the open task's field, or the row's under the arrow keys.
    private func reply() -> KeyPress.Result {
        guard let task = shown ?? project.tasks.first(where: { $0.id == state.cursorTaskId }) else { return .ignored }
        let commands = ProjectTaskCommands(project: project, task: task)
        guard commands.canReply else { return .ignored }
        if shown == nil { commands.reply(router) } else { withAnimation(Motion.layout) { MacProjectReplies.shared[task.id].write() } }
        return .handled
    }
}

/// Over a task that took the list's place: back to the list, and the task's full conversation.
private struct MacProjectTaskBar: View {
    static let height: CGFloat = 34
    let task: ProjectTask
    let isRuled: Bool
    let close: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: close) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    Text("Tasks").font(Theme.MacFont.trayBody)
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .macHover()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text("Back (Esc)"))
            Spacer(minLength: 8)
            MacProjectConversationButton(task: task)
        }
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .overlay(alignment: .bottom) {
            if isRuled { Rectangle().fill(Theme.macHairline).frame(height: 1) }
        }
    }
}
