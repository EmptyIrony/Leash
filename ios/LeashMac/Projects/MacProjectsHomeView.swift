import SwiftUI

/// Every project (the main window's landing page): what waits on the user first, then a tile per project.
struct MacProjectsHomeView: View {
    let state: MacProjectsState

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @Environment(\.projectRouter) private var router
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var width: CGFloat = 900
    /// No board for a while: say so instead of placeholders for ever.
    @State private var waitedLong = false

    private var projects: ProjectsModel { .shared }

    private enum Phase: Equatable {
        case empty(ProjectsEmptyState.Kind)
        case connecting
        case board
    }

    private var phase: Phase {
        switch projects.availability {
        case .unsupported: return .empty(.unsupported)
        case .unreadable(let why): return .empty(.unreadable(why))
        case .connecting:
            if !model.isConfigured { return .empty(.notPaired) }
            if case .failed = model.connection { return .empty(.offline) }
            return waitedLong ? .empty(.offline) : .connecting
        case .ready:
            return projects.projects.isEmpty ? .empty(.noProjects) : .board
        }
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { SpaceBackground() }
            .safeAreaInset(edge: .top, spacing: 0) { MacProjectsStaleBanner() }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle("Projects")
            .toolbar(removing: .title)
            .toolbar { homeToolbar }
            .task(id: projects.availability == .connecting && !model.isConnected) { await watchConnecting() }
            .animation(Motion.layout, value: phase)
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .empty(let kind): emptyPage(kind)
        case .connecting: page { MacProjectTileGrid { ForEach(0..<3, id: \.self) { _ in MacProjectSkeletonTile() } } }
        case .board: page { boardSections }
        }
    }

    // MARK: the page

    private func page<V: View>(@ViewBuilder _ sections: () -> V) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                titleRow
                sections()
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(width < 700 ? 16 : 24)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("Projects")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: summary)
                .font(Theme.MacFont.trayBody.monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
    }

    private var summary: String {
        guard projects.availability == .ready else { return String(localized: "Connecting…") }
        let working = projects.projects.reduce(0) { $0 + $1.counts.working }
        var parts: [String] = []
        if working > 0 { parts.append(String(localized: "\(working) working")) }
        if projects.waitingCount > 0 { parts.append(String(localized: "\(projects.waitingCount) waiting on you")) }
        if projects.isSample { parts.append(String(localized: "Sample")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var boardSections: some View {
        let waiting = projects.waiting
        if !waiting.isEmpty {
            MacProjectsWaitingSection(items: waiting)
                .transition(Motion.banner)
        }
        VStack(alignment: .leading, spacing: 10) {
            MacProjectsSectionTitle(title: Text("Projects"), count: projects.projects.count)
            MacProjectTileGrid {
                ForEach(projects.projects) { p in
                    MacProjectTile(project: p, state: state)
                }
            }
        }
        .animation(Motion.layout, value: projects.projects.map(\.id))
        archivedSection
    }

    @ViewBuilder private var archivedSection: some View {
        if !projects.board.archived.isEmpty { MacArchivedProjects(count: projects.board.archived.count) }
    }

    // MARK: nothing to show

    private func emptyPage(_ kind: ProjectsEmptyState.Kind) -> some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 28) {
                    Spacer(minLength: 0)
                    ProjectsEmptyState(kind: kind, action: { act(on: kind) })
                        .frame(maxWidth: 460)
                    Spacer(minLength: 0)
                    archivedSection
                        .frame(maxWidth: 560)
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func act(on kind: ProjectsEmptyState.Kind) {
        switch kind {
        case .notPaired, .offline, .unreadable: openSettings()
        case .unsupported:
            if !state.isMain { openWindow(id: "main") }
            navigation.select(nil)
        case .noProjects, .noTasks, .noReports, .noNotes: state.sheet = .newProject
        }
    }

    private func watchConnecting() async {
        waitedLong = false
        guard projects.availability == .connecting, !model.isConnected else { return }
        try? await Task.sleep(for: .seconds(8))
        if !Task.isCancelled { waitedLong = true }
    }

    // MARK: toolbar

    @ToolbarContentBuilder private var homeToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button { state.sheet = .newProject } label: {
                Label("New Project", systemImage: "plus")
            }
            .disabled(!projects.canCreate)
            .help(Text("New Project (⌃⌘N)"))
        }
    }
}

/// The tiles' grid: one column in a narrow portrait window, as many as fit in a wide one.
struct MacProjectTileGrid<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 420), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
            content()
        }
    }
}

private struct MacProjectTile: View {
    let project: Project
    let state: MacProjectsState
    @Environment(\.projectRouter) private var router

    var body: some View {
        Button { router.openProject(project.id) } label: {
            ProjectCard(project: project, style: .tile)
        }
        .buttonStyle(.pressable(scale: 0.985))
        .contextMenu { MacProjectMenuItems(project: project, state: state) }
        .transition(Motion.pop)
    }
}

/// A tile while the first board is on its way: still, no numbers.
private struct MacProjectSkeletonTile: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                bar(width: 32, height: 32, radius: 9)
                VStack(alignment: .leading, spacing: 6) {
                    bar(width: 130, height: 12)
                    bar(width: 90, height: 9)
                }
            }
            bar(width: nil, height: 44, radius: 8)
            bar(width: 170, height: 10)
        }
        .projectCard(padding: 16, radius: 14)
        .accessibilityHidden(true)
    }

    private func bar(width: CGFloat?, height: CGFloat, radius: CGFloat = 4) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Theme.bgSunken)
            .frame(maxWidth: width ?? .infinity)
            .frame(height: height)
    }
}

private struct MacProjectsSectionTitle: View {
    let title: Text
    var count: Int?

    var body: some View {
        HStack(spacing: 6) {
            title.sectionLabelStyle()
            if let count {
                Text(count, format: .number)
                    .font(Theme.MacFont.meta.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// What waits over all projects, the longest first; the first six, then the rest on demand.
private struct MacProjectsWaitingSection: View {
    let items: [ProjectWaitingItem]
    @State private var showsAll = false
    @AppStorage("projectsWaitingCollapsed") private var collapsed = false
    private static let limit = 6

    var body: some View {
        let shown = showsAll ? items : Array(items.prefix(Self.limit))
        VStack(alignment: .leading, spacing: 10) {
            header
            if !collapsed {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320, maximum: 480), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                    ForEach(shown) { item in
                        ProjectWaitCard(item: item)
                            .transition(Motion.banner)
                    }
                }
                .transition(Motion.reveal)
                if items.count > shown.count {
                    Button("Show \(items.count - shown.count) More") { withAnimation(Motion.disclose) { showsAll = true } }
                        .buttonStyle(.borderless)
                        .font(Theme.MacFont.trayDetail)
                }
            }
        }
        .animation(Motion.layout, value: items.map(\.id))
    }

    private var header: some View {
        Button { withAnimation(Motion.disclose) { collapsed.toggle() } } label: {
            HStack(spacing: 7) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.attention)
                Text("Waiting on You")
                    .font(Theme.MacFont.sidebarSection)
                    .foregroundStyle(Theme.textPrimary)
                MacProjectWaitingCount(count: items.count)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
            }
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
    }
}

/// How many things wait: white on the attention colour, as on the sidebar's pills.
struct MacProjectWaitingCount: View {
    let count: Int

    var body: some View {
        Text(count, format: .number)
            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .contentTransition(.numericText())
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Theme.attention, in: .capsule)
            .accessibilityLabel(Text("\(count) waiting on you"))
    }
}

private struct MacArchivedProjects: View {
    let count: Int
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(Motion.disclose) { open.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text("Archived (\(count))").sectionLabelStyle()
                }
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ArchivedProjectsList()
                    .transition(Motion.reveal)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The connection is down and the last board is what is on screen.
struct MacProjectsStaleBanner: View {
    private var projects: ProjectsModel { .shared }

    var body: some View {
        ZStack {
            if projects.isStale, projects.availability == .ready {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.slash")
                        .foregroundStyle(Theme.attention)
                    Text("Not connected. Showing the last state.")
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    ConnectionPill()
                }
                .font(Theme.MacFont.trayDetail)
                .padding(.horizontal, 16)
                .frame(height: 34)
                .background(Theme.bgRaised)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.macHairline).frame(height: 1) }
                .transition(Motion.banner)
            }
        }
        .animation(Motion.layout, value: projects.isStale)
    }
}

/// A project's commands, in its context menus and the workspace's ••• menu.
struct MacProjectMenuItems: View {
    let project: Project
    let state: MacProjectsState
    @Environment(\.projectRouter) private var router
    @Environment(\.openWindow) private var openWindow
    @Environment(MacNavigation.self) private var navigation

    private var stale: Bool { ProjectsModel.shared.isStale }

    var body: some View {
        if state.isMain {
            Button("Open in Projects Window", systemImage: "macwindow.on.rectangle") {
                openWindow(id: MacProjectsState.windowID)
                navigation.projectsWindow.show(project.id)
            }
        }
        if !project.coordinator.earlier.isEmpty {
            Menu("Earlier Sessions", systemImage: "clock.arrow.circlepath") {
                ForEach(project.coordinator.earlier.reversed()) { s in
                    Button(Self.range(s)) { router.openSession(s.sessionId) }
                }
            }
        }
        Divider()
        Button("Project Settings…", systemImage: "slider.horizontal.3") { state.sheet = .settings(project) }
            .disabled(stale)
        Button("Archive Project", systemImage: "archivebox", role: .destructive) { state.archiving = project }
            .disabled(stale)
    }

    private static func range(_ s: ProjectPastSession) -> String {
        (Date(ms: s.since)..<Date(ms: max(s.until, s.since))).formatted(date: .abbreviated, time: .shortened)
    }
}
