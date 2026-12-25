import SwiftUI

/// The main window's sidebar: where to go, what waits on the user, the projects, what is at work, and every conversation
/// under its folder. One row (`MacSidebarRow`) on one grid (`MacSidebarMetrics`); what it lists and in which order is
/// `MacSidebarOutline`'s.
struct MacSidebarView: View {
    @Environment(AppModel.self) var model
    @Environment(MacNavigation.self) var navigation
    @Environment(\.openSettings) var openSettings
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var onOpenSwitcher: () -> Void

    @State var search = ""
    @State var uncapped: Set<String> = []
    @State var threadsOpen = true
    @State var expanded: Set<String> = []
    @State var expansionLoaded = false
    @State var creatingIn: String?
    /// The row ↑ / ↓ went to, to be scrolled to once it is laid out.
    @State var walkedTo: MacSidebarOutline.Row?
    @State var showsDetails = true
    @FocusState var sidebarFocused: Bool
    @Namespace var selectionNS

    @AppStorage("agentFilter") var filter = "all"
    @AppStorage("showThreadSessionsInSidebar") var showThreadSessions = false
    @AppStorage("expandedProjectFolders") var expandedRaw: String?
    @AppStorage("sidebarProjectsExpanded") var projectsExpanded = true

    var team: TeamModel { .shared }
    var projects: ProjectsModel { .shared }

    var searching: Bool { !search.trimmed.isEmpty }
    var projectsOpen: Bool { projectsExpanded || searching }
    var filterAgent: AgentInfo? { model.agents.count > 1 ? model.agents.first { $0.id == filter } : nil }

    var selectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.14) : .snappy(duration: 0.24, extraBounce: 0.05)
    }

    var body: some View {
        let outline = outline
        let threads = team.board.open
        let shownProjects = shownProjects
        let panes = panes

        // the footer stands under the list, not over it: the last rows are never behind it
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        pages
                        statusCard

                        if !outline.needsYou.isEmpty {
                            MacSidebarLabel(title: "Needs Approval", count: outline.needsYou.count)
                            ForEach(outline.needsYou) { s in
                                conversationRow(s, panes: panes, listed: true).id(MacSidebarOutline.Row.needsYou(s.id))
                            }
                        }

                        threadsSection(threads)
                        projectsSection(shownProjects)

                        if !outline.working.isEmpty {
                            MacSidebarLabel(title: "Working Now", count: outline.working.count)
                            ForEach(outline.working) { s in
                                conversationRow(s, panes: panes, listed: true).id(MacSidebarOutline.Row.working(s.id))
                            }
                        }

                        foldersSection(outline, panes: panes)
                    }
                    .padding(.horizontal, MacSidebarMetrics.margin)
                    .padding(.top, 6).padding(.bottom, 12)
                    .animation(selectionAnimation, value: navigation.selection)
                    .animation(selectionAnimation, value: navigation.splitSessionId)
                    .animation(selectionAnimation, value: navigation.focusedPane)
                    .animation(Motion.layout, value: outline.needsYou.map(\.id) + outline.working.map(\.id))
                }
                .focusable()
                .focused($sidebarFocused)
                .focusEffectDisabled()
                .onKeyPress(.upArrow) { walk(-1, outline: outline, threads: threads, projects: shownProjects); return .handled }
                .onKeyPress(.downArrow) { walk(1, outline: outline, threads: threads, projects: shownProjects); return .handled }
                .onChange(of: walkedTo) { _, row in
                    guard let row else { return }
                    withAnimation(Motion.quick) { proxy.scrollTo(row) }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            footer
        }
        .overlay {
            if searching, outline.isEmpty, shownProjects.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= MacSidebarMetrics.detailsFrom } action: { showsDetails = $0 }
        .onChange(of: navigation.selection) { _, tag in
            if let walkedTo, walkedTo.tag != tag { self.walkedTo = nil }
        }
        .onAppear { loadExpansion(firstFolder: outline.folders.first?.id) }
        .onChange(of: outline.folders.first?.id) { _, first in loadExpansion(firstFolder: first) }
        .onChange(of: expanded) { _, ids in
            if expansionLoaded { expandedRaw = ids.sorted().joined(separator: "\n") }
        }
        .navigationTitle("Leash")
        .searchable(text: $search, placement: .sidebar, prompt: "搜索对话…")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: onOpenSwitcher) {
                    Label("Quick Jump", systemImage: "command")
                }
                .help(Text("快速跳转与命令 (⌘K)"))
            }
            ToolbarItem(placement: .primaryAction) {
                Button { navigation.showNew = true } label: {
                    Label("New Conversation", systemImage: "square.and.pencil")
                }
                .disabled(!model.agentReady)
                .help(Text("New Conversation (⌘N)"))
            }
        }
    }
}
