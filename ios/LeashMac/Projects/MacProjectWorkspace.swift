import AppKit
import SwiftUI

/// One project: the coordinator's conversation and the pane (Tasks, Notes, Reports) beside it, or over it with a
/// draggable divider, or one page at a time, by the window's shape and the user's choice (MacProjectLayout). The chat
/// keeps its place in the view tree through every layout and project, so it is handed its next conversation instead of
/// being rebuilt.
struct MacProjectWorkspace: View {
    let project: Project
    let state: MacProjectsState

    @AppStorage("projectsListCollapsed") private var listCollapsed = false
    @Environment(MacNavigation.self) private var navigation
    private var prefs: MacProjectPanePrefs { .shared }

    var body: some View {
        GeometryReader { geo in
            // the Projects window is nothing but this area
            let layout = MacProjectLayout.resolve(size: geo.size, window: state.isMain ? navigation.windowSize : geo.size,
                                                  placement: prefs.placement, current: state.layoutKind,
                                                  ownList: !state.isMain, listCollapsed: listCollapsed)
            HStack(spacing: 0) {
                if layout.list != .none {
                    MacProjectListColumn(state: state, rail: layout.list == .rail)
                        .frame(width: layout.list.width)
                    Rectangle().fill(Theme.macHairline).frame(width: 1)
                }
                MacProjectColumns(project: project, state: state, layout: layout)
            }
            .animation(Motion.layout, value: layout.kind)
            .animation(Motion.layout, value: layout.list)
            .onChange(of: layout.kind, initial: true) { _, kind in state.layoutKind = kind }
            .toolbar {
                MacProjectToolbar(project: project, state: state, kind: layout.kind, width: geo.size.width, listCollapsed: $listCollapsed)
            }
        }
        .background { Theme.macCanvas.ignoresSafeArea() }
        .navigationTitle(Text(verbatim: project.name))
        .toolbar(removing: .title)
        .onChange(of: project.tasks.map(\.id), initial: true) { _, _ in state.settle(in: project) }
        .onChange(of: project.id) { _, _ in state.settle(in: project) }
    }
}

/// The coordinator and the pane, along the layout's axis.
private struct MacProjectColumns: View {
    let project: Project
    let state: MacProjectsState
    let layout: MacProjectLayout

    @State private var dragStart: CGFloat?
    private var prefs: MacProjectPanePrefs { .shared }
    private var side: Bool { layout.kind == .side }
    private var stacked: Bool { layout.kind == .stacked }

    private var showsChat: Bool {
        switch layout.kind {
        case .side: true
        case .stacked: state.paneMode != .maximized
        case .paging: state.showsCoordinator
        }
    }
    private var showsPane: Bool { layout.kind != .paging || !state.showsCoordinator }

    var body: some View {
        VStack(spacing: 0) {
            MacProjectsStaleBanner()
            strip
            GeometryReader { geo in columns(height: geo.size.height) }
        }
        .animation(Motion.layout, value: project.counts.waiting)
    }

    private func columns(height: CGFloat) -> some View {
        MacProjectSplit(side: side) {
            if showsChat {
                MacProjectCoordinatorColumn(project: project, state: state)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                    .splitPart(.coordinator)
            } else if stacked {
                MacProjectCoordinatorBar(project: project) {
                    withAnimation(Motion.layout) { state.paneMode = .split }
                }
                .transition(.opacity)
                .splitPart(.coordinator, length: MacProjectCoordinatorBar.height)
            }
            divider(height: height)
            if showsPane {
                MacProjectPane(project: project, state: state, layout: layout)
                    .overlay(alignment: .top) {
                        // from the toolbar, whose glass has no edge of its own over it
                        if stacked { Rectangle().fill(Theme.macHairline).frame(height: 1) }
                    }
                    .transition(.opacity)
                    .splitPart(.pane, length: paneLength(height))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    /// Along the axis; nil: whatever is left.
    private func paneLength(_ total: CGFloat) -> CGFloat? {
        guard stacked else { return side ? layout.paneWidth : nil }
        switch state.paneMode {
        case .split: return MacProjectLayout.paneHeight(total: total, ratio: prefs.ratio)
        case .collapsed: return MacProjectLayout.tabBarHeight
        case .maximized: return nil
        }
    }

    @ViewBuilder private func divider(height: CGFloat) -> some View {
        if side {
            Rectangle().fill(Theme.macHairline)
                .splitPart(.divider, length: 1)
        } else if stacked, state.paneMode == .split {
            MacVerticalSplitHandle(
                onDragChanged: { dy in drag(dy, height: height) },
                onDragEnded: { dragStart = nil },
                onReset: { withAnimation(Motion.layout) { prefs.ratio = MacProjectPanePrefs.defaultRatio } }
            )
            .splitPart(.divider, length: MacVerticalSplitHandle.height)
        } else if stacked {
            Rectangle().fill(Theme.macHairline)
                .splitPart(.divider, length: 1)
        }
    }

    /// From the height on screen, so the divider follows the pointer also where the pane stands at its minimum.
    private func drag(_ dy: CGFloat, height: CGFloat) {
        guard height > 0 else { return }
        let base = dragStart ?? MacProjectLayout.paneHeight(total: height, ratio: prefs.ratio) / height
        if dragStart == nil { dragStart = base }
        let next = min(max(base + dy / height, MacProjectLayout.ratios.lowerBound), MacProjectLayout.ratios.upperBound)
        if abs(next - prefs.ratio) > 0.0005 { prefs.ratio = next }
    }

    /// Beside the pane what waits is on screen already; stacked, the list may be scrolled away or on another tab.
    @ViewBuilder private var strip: some View {
        let items = ProjectsModel.shared.waiting(in: project)
        if showsStrip(items) {
            ProjectWaitingStrip(project: project, onReview: { state.review($0) }, onDismiss: {
                withAnimation(Motion.layout) { state.dismissStrip(items) }
            })
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .transition(Motion.banner)
        }
    }

    private func showsStrip(_ items: [ProjectWaitingItem]) -> Bool {
        switch layout.kind {
        case .side: return false
        case .stacked: return state.showsStrip(for: items)
        case .paging: return state.page != .tasks && state.showsStrip(for: items)
        }
    }
}

/// The coordinator's conversation, or what stands in for it until there is one.
private struct MacProjectCoordinatorColumn: View {
    let project: Project
    let state: MacProjectsState

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @Environment(\.projectRouter) private var router
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let sid = project.coordinator.sessionId {
            // no .id(sid): the next project's conversation is handed to this same view (ChatView.switchConversation)
            ChatView(
                store: model.store(for: sid),
                openSession: { router.openSession($0) },
                embedded: true,
                onOpenUsage: { openUsage() },
                voiceToggleTick: state.isMain ? navigation.voiceToggleTick : 0
            )
            .onChange(of: sid, initial: true) { _, sid in MacLinkMenu.sessionId = sid }
        } else {
            ProjectCoordinatorPlaceholder(project: project)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func openUsage() {
        if !state.isMain { openWindow(id: "main") }
        navigation.openUsage()
    }
}

/// The coordinator while the pane has the whole window: what it is doing, in one line under it. A click brings it back.
private struct MacProjectCoordinatorBar: View {
    static let height: CGFloat = 44
    let project: Project
    let restore: () -> Void

    private var line: String {
        let step = project.coordinator.step
        return step.isEmpty ? String(localized: "The coordinator has not answered yet") : step
    }

    var body: some View {
        Button(action: restore) {
            HStack(spacing: 10) {
                if project.coordinator.running {
                    LiveDots(size: 18)
                } else {
                    AgentIcon(agent: project.agent, size: 16)
                        .frame(width: 18)
                }
                Text("Coordinator")
                    .font(Theme.MacFont.trayTitle)
                    .foregroundStyle(Theme.textPrimary)
                Text(verbatim: line)
                    .font(Theme.MacFont.trayBody)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .shimmer(project.coordinator.running)
                Spacer(minLength: 8)
                if project.coordinator.pending > 0 { MacProjectWaitingCount(count: project.coordinator.pending) }
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macHover(cornerRadius: 0)
        .help(Text("Restore Size"))
    }
}
