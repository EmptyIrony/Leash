import SwiftUI

/// The workspace's header, in the window's toolbar: which project (and the switcher), one page at a time the page's
/// picker, a fresh coordinator, where the pane docks, and the project's commands.
struct MacProjectToolbar: ToolbarContent {
    let project: Project
    let state: MacProjectsState
    let kind: MacProjectLayout.Kind
    let width: CGFloat
    @Binding var listCollapsed: Bool

    var body: some ToolbarContent {
        if !state.isMain {
            ToolbarItem(placement: .navigation) {
                MacProjectListButton(state: state, kind: kind, listCollapsed: $listCollapsed)
            }
        }
        ToolbarItem(placement: .navigation) {
            MacProjectTitleButton(project: project, state: state, width: width)
        }
        if kind == .paging {
            ToolbarItem(placement: .principal) { pagePicker }
        }
        ToolbarItem(placement: .primaryAction) {
            ProjectFreshCoordinatorButton(project: project)
                .id(project.id)   // its question and what was dismissed are this project's
        }
        if kind != .paging {
            ToolbarItem(placement: .primaryAction) { MacProjectPlacementMenu(kind: kind) }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                MacProjectMenuItems(project: project, state: state)
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .menuIndicator(.hidden)
            .help(Text("More"))
        }
    }

    private var pagePicker: some View {
        Picker("View", selection: Binding(get: { state.page }, set: { state.openPage($0) })) {
            Text("Coordinator").tag(MacProjectsState.Page.coordinator)
            Text("Tasks").tag(MacProjectsState.Page.tasks)
            Text("Notes").tag(MacProjectsState.Page.notes)
            Text("Reports").tag(MacProjectsState.Page.reports)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// The project's mark and name: a click opens the switcher.
private struct MacProjectTitleButton: View {
    let project: Project
    let state: MacProjectsState
    let width: CGFloat
    @State private var switching = false

    private var showsAgent: Bool { width >= 720 }

    var body: some View {
        Button { switching = true } label: {
            HStack(spacing: 7) {
                ProjectTintTile(tint: project.tint, name: project.name, size: 20)
                if width >= MacProjectLayout.pagingBelow {
                    Text(verbatim: project.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: 220)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
                if showsAgent { agent }
            }
            .padding(.horizontal, 4)
        }
        .help(Text("Switch Project"))
        .accessibilityLabel(Text(verbatim: project.name))
        .accessibilityHint(Text("Switch Project"))
        .popover(isPresented: $switching, arrowEdge: .bottom) {
            MacProjectSwitcher(state: state) { switching = false }
        }
    }

    private var agent: some View {
        HStack(spacing: 5) {
            Rectangle().fill(Theme.macHairline).frame(width: 1, height: 14)
            AgentIcon(agent: project.agent, size: 13)
            Text("\(ProjectsModel.shared.agentLabel(project.agent)) · \(project.counts.total) tasks")
                .font(Theme.MacFont.meta.monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            if let ws = project.workspace {
                let online = AppModel.shared.workspacePeers.contains { $0.peerId == ws.peerId && $0.online }
                HStack(spacing: 3) {
                    Circle().fill(online ? Theme.success : Theme.attention).frame(width: 6, height: 6)
                    Image(systemName: "desktopcomputer").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    Text(verbatim: ws.peerName ?? ws.peerId).font(Theme.MacFont.meta).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.bgSunken, in: Capsule())
            }
        }
        .padding(.leading, 2)
    }
}

/// The Projects window's own list: beside the workspace it folds to a rail, otherwise it is the switcher.
private struct MacProjectListButton: View {
    let state: MacProjectsState
    let kind: MacProjectLayout.Kind
    @Binding var listCollapsed: Bool
    @State private var switching = false

    var body: some View {
        Button {
            if kind == .side { withAnimation(Motion.layout) { listCollapsed.toggle() } } else { switching = true }
        } label: {
            Label("Projects", systemImage: "sidebar.left")
        }
        .help(Text("Projects"))
        .popover(isPresented: $switching, arrowEdge: .bottom) {
            MacProjectSwitcher(state: state) { switching = false }
        }
    }
}

private struct MacProjectPlacementMenu: View {
    let kind: MacProjectLayout.Kind
    private var prefs: MacProjectPanePrefs { .shared }

    var body: some View {
        Menu {
            Picker("Pane Position", selection: Binding(get: { prefs.placement }, set: { next in
                withAnimation(Motion.layout) { prefs.placement = next }
            })) {
                Label("Automatic", systemImage: "rectangle.and.arrow.up.right.and.arrow.down.left").tag(MacProjectPanePlacement.auto)
                Label("Right", systemImage: "rectangle.righthalf.inset.filled").tag(MacProjectPanePlacement.trailing)
                Label("Top", systemImage: "rectangle.tophalf.inset.filled").tag(MacProjectPanePlacement.top)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Pane Position", systemImage: kind == .side ? "rectangle.righthalf.inset.filled" : "rectangle.tophalf.inset.filled")
        }
        .menuIndicator(.hidden)
        .help(Text("Pane Position (⌥⌘L)"))
    }
}

/// Every project in a popover: what waits over all of them, a row each, and New Project.
struct MacProjectSwitcher: View {
    let state: MacProjectsState
    let close: () -> Void
    @Environment(\.projectRouter) private var router
    @Environment(MacNavigation.self) private var navigation
    private var projects: ProjectsModel { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacAllProjectsRow { 
                close()
                if state.isMain { navigation.openProjects() } else { withAnimation(Motion.layout) { state.show(nil) } }
            }
            .padding(8)
            Rectangle().fill(Theme.macHairline).frame(height: 1)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(projects.projects) { p in
                        MacProjectListRow(project: p, selected: p.id == state.projectId) {
                            close()
                            router.openProject(p.id)
                        }
                    }
                }
                .padding(8)
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Theme.macHairline).frame(height: 1)
            MacNewProjectRow {
                close()
                state.sheet = .newProject
            }
            .padding(8)
        }
        .frame(width: 320)
    }
}
