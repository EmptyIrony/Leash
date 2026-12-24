import SwiftUI

/// The workspace's pane: Tasks, Notes and Reports behind a slim tab bar. Under the coordinator it can take the whole
/// window or fold to its bar.
struct MacProjectPane: View {
    let project: Project
    let state: MacProjectsState
    let layout: MacProjectLayout

    private var stacked: Bool { layout.kind == .stacked }
    private var collapsed: Bool { stacked && state.paneMode == .collapsed }

    var body: some View {
        VStack(spacing: 0) {
            if layout.kind != .paging {
                MacProjectTabBar(project: project, state: state, foldable: stacked)
                Rectangle().fill(Theme.macHairline).frame(height: 1)
            }
            if !collapsed {
                GeometryReader { geo in content(geo.size) }
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.macSunkenBg)
        .clipped()
    }

    @ViewBuilder private func content(_ size: CGSize) -> some View {
        switch state.tab {
        case .tasks:
            MacProjectTasksPane(project: project, state: state, size: size, beside: layout.kind != .side && size.width >= MacProjectLayout.splitPaneFrom)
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
                if count > 0 {
                    Text(count, format: .number)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        .contentTransition(.numericText())
                }
                if let dot {
                    Circle().fill(dot).frame(width: 6, height: 6).transition(Motion.pop)
                }
            }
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
        icon(folded ? "chevron.up" : "chevron.down", folded ? Text("Restore Size") : Text("Collapse")) {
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

/// The Tasks tab: the list, and a task beside it where there is room, else over it with a way back.
private struct MacProjectTasksPane: View {
    let project: Project
    let state: MacProjectsState
    let size: CGSize
    let beside: Bool

    @FocusState private var focused: Bool

    private var shown: ProjectTask? {
        let id = state.taskId ?? (beside ? state.restingTaskId : nil)
        return project.tasks.first { $0.id == id }
    }

    var body: some View {
        Group {
            if beside {
                HStack(spacing: 0) {
                    MacProjectTaskList(project: project, state: state, height: size.height, selected: shown?.id)
                        .frame(width: MacProjectLayout.taskListWidth)
                    Rectangle().fill(Theme.macHairline).frame(width: 1)
                    besideDetail
                }
            } else if let task = shown {
                VStack(spacing: 0) {
                    MacProjectTaskBar(project: project, task: task, close: close)
                    detail(task)
                }
                .transition(Platform.reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            } else {
                MacProjectTaskList(project: project, state: state, height: size.height, selected: nil)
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
        .onChange(of: state.taskId) { _, id in if id != nil, !state.opensReply { focused = true } }
    }

    private func detail(_ task: ProjectTask) -> some View {
        ProjectTaskDetailView(projectId: project.id, taskId: task.id)
            .id(task.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var besideDetail: some View {
        if let shown {
            detail(shown)
        } else {
            // no tasks: the list says so
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func close() { withAnimation(Motion.layout) { state.closeTask() } }
}

/// Over a task that took the list's place: back to the list, and the task's commands.
private struct MacProjectTaskBar: View {
    let project: Project
    let task: ProjectTask
    let close: () -> Void
    @Environment(\.projectRouter) private var router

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
            .accessibilityLabel(Text("More"))
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.macHairline).frame(height: 1) }
    }
}
