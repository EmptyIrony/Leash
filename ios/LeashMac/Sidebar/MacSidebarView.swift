import SwiftUI

/// Spatial native macOS sidebar:
/// - Top Bento navigation deck (Projects, then Home Launchpad + Team Orbit, with live badges) + Spotlight `⌘K` bar.
/// - Interactive gliding Agent Filter pill strip (`matchedGeometryEffect`) when multiple agents are connected.
/// - Redesigned `MacConversationRow` cards with agent brand auras, live GPU equalizer bars, and hover quick actions.
/// - Project folders with 1-click hover `+` to start a conversation directly in that project.
struct MacSidebarView: View {
    @Environment(AppModel.self) var model
    @Environment(MacNavigation.self) var navigation
    @Environment(\.openSettings) var openSettings
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var onOpenSwitcher: () -> Void
    var onOpenQuota: () -> Void

    @State var search = ""
    @State var uncapped: Set<String> = []
    @State var activeThreadsExpanded = true
    @State var expanded: Set<String> = []
    @State var expansionLoaded = false
    @State var quickCreatingFolder: String?
    @FocusState var sidebarFocused: Bool
    @Namespace var selectionNS
    @Namespace var filterNS

    @AppStorage("agentFilter") var filter = "all"
    @AppStorage("showThreadSessionsInSidebar") var showThreadSessions = false
    @AppStorage("expandedProjectFolders") var expandedRaw: String?
    @AppStorage("sidebarProjectsExpanded") var projectsExpanded = true

    static let generalFolder = "leash.general"
    var team: TeamModel { .shared }

    struct FolderGroup: Identifiable {
        let id: String
        let agent: String
        let folder: String
        let items: [SessionSummary]
    }

    enum ScrollID: Hashable {
        case projects
        case project(String)
        case team
        case thread(String)
        case needsYou(String)
        case active(String)
        case folder(String, String)
    }

    var searching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }
    var multiAgent: Bool { model.agents.count > 1 }
    var filterAgent: AgentInfo? { multiAgent ? model.agents.first(where: { $0.id == filter }) : nil }
    var showsAllAgents: Bool { multiAgent && filterAgent == nil }

    var selectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.14) : .snappy(duration: 0.24, extraBounce: 0.05)
    }

    func folderKey(_ s: SessionSummary) -> String {
        if model.folderTitle(s.cwd, agent: s.agent).isGeneral { return Self.generalFolder }
        let p = model.shortPath(s.cwd, agent: s.agent)
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }

    func computeSnapshot() -> (all: [SessionSummary], needsYou: [SessionSummary], working: [SessionSummary], folders: [FolderGroup]) {
        let board = team.board
        let hiddenThreadSids: Set<String> = (!searching && !showThreadSessions) ? board.activeSessionIds : []
        let sel = navigation.selection
        let q = search.trimmingCharacters(in: .whitespaces)
        let fId = filterAgent?.id

        var all: [SessionSummary] = []
        var needs: [SessionSummary] = []
        var working: [SessionSummary] = []
        var folderOrder: [String] = []
        var folderMap: [String: [SessionSummary]] = [:]

        all.reserveCapacity(model.sessions.count)
        for s in model.sessions {
            if s.hiddenInConversationList(hiddenThreadSids: hiddenThreadSids, searching: searching, showThreadSessions: showThreadSessions, selection: sel) { continue }
            if let fId, s.agent != fId { continue }
            if !q.isEmpty,
               !s.displayTitle.localizedCaseInsensitiveContains(q),
               !s.cwd.localizedCaseInsensitiveContains(q) {
                continue
            }
            all.append(s)
            if s.pendingCount > 0 {
                needs.append(s)
            } else if s.running {
                working.append(s)
            } else {
                let k = folderKey(s)
                if folderMap[k] == nil { folderOrder.append(k) }
                folderMap[k, default: []].append(s)
            }
        }

        let folders = folderOrder.compactMap { k -> FolderGroup? in
            guard let items = folderMap[k], let first = items.first else { return nil }
            return FolderGroup(id: k, agent: first.agent, folder: first.cwd, items: items)
        }
        return (all, needs, working, folders)
    }

    func isExpanded(_ id: String) -> Bool { searching || expanded.contains(id) }

    func visibleItems(_ g: FolderGroup) -> (shown: [SessionSummary], hidden: Int) {
        let cap = 5
        if searching || g.items.count <= cap + 2 || uncapped.contains(g.id) { return (g.items, 0) }
        let shown = Array(g.items.prefix(cap)) + g.items.dropFirst(cap).filter(\.running)
        return (shown, g.items.count - shown.count)
    }


    init(
        onOpenSwitcher: @escaping () -> Void,
        onOpenQuota: @escaping () -> Void
    ) {
        self.onOpenSwitcher = onOpenSwitcher
        self.onOpenQuota = onOpenQuota
    }

    var body: some View {
        let snap = computeSnapshot()
        let board = team.board
        let folderIDs = Set(snap.folders.map(\.id))

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    // 1. Top Bento Workspace Deck (Projects, Home + Team + Quick Jump)
                    workspaceBentoDeck(board)
                        .padding(.bottom, 6)

                    projectsSection

                    // 2. Gliding Agent Filter Strip (when multiple agents exist)
                    if multiAgent {
                        agentFilterStrip
                            .padding(.bottom, 6)
                    }

                    // 3. Active Team threads
                    let openThreads = board.open
                    if !openThreads.isEmpty {
                        sectionHeader(title: Text("Active Threads"), systemImage: "arrow.triangle.branch", count: openThreads.count, open: activeThreadsExpanded) {
                            withAnimation(Motion.disclose) { activeThreadsExpanded.toggle() }
                        }
                        if activeThreadsExpanded {
                            ForEach(openThreads) { t in
                                let tag = MacNavigation.threadTag(t.id)
                                MacSidebarRow(selected: navigation.selection == tag, selectionNS: selectionNS, action: { select(tag) }) {
                                    SidebarThreadRow(thread: t, board: board, selected: navigation.selection == tag)
                                }
                                .id(ScrollID.thread(t.id))
                            }
                        }
                    }

                    // 4. Connection / offline status notice
                    statusCard

                    // 5. Priority: Needs You
                    if !snap.needsYou.isEmpty {
                        priorityHeader(
                            title: "Needs Approval",
                            count: snap.needsYou.count,
                            tint: Theme.attention,
                            symbol: "hand.raised.fill"
                        )
                        ForEach(snap.needsYou) { s in
                            conversationRow(s, scrollID: .needsYou(s.id), showFolder: true)
                        }
                    }

                    // 6. Priority: Working Now
                    if !snap.working.isEmpty {
                        HStack(spacing: 6) {
                            MacLiveEqualizer(tint: Theme.running, height: 10)
                            Text("Working Now")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Theme.running)
                            Spacer(minLength: 6)
                            Text(snap.working.count, format: .number)
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.running)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Theme.running.opacity(0.14), in: .capsule)
                        }
                        .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 3)

                        ForEach(snap.working) { s in
                            conversationRow(s, scrollID: .active(s.id), showFolder: true)
                        }
                    }

                    // 7. Project folders
                    ForEach(snap.folders) { group in
                        MacFolderSectionHeader(
                            title: model.folderTitle(group.folder, agent: group.agent).title,
                            isGeneral: model.folderTitle(group.folder, agent: group.agent).isGeneral,
                            count: group.items.count,
                            open: isExpanded(group.id),
                            runningCount: group.items.filter(\.running).count,
                            unreadCount: group.items.filter { model.isUnread($0) }.count,
                            creating: quickCreatingFolder == group.id,
                            canCreate: model.isReady(group.agent) && quickCreatingFolder == nil,
                            searching: searching,
                            canCollapseAll: !folderIDs.isDisjoint(with: expanded),
                            canExpandAll: !folderIDs.isSubset(of: expanded),
                            onToggle: {
                                guard !searching else { return }
                                withAnimation(Motion.disclose) {
                                    if expanded.contains(group.id) { expanded.remove(group.id) } else { expanded.insert(group.id) }
                                }
                            },
                            onQuickNew: { quickNewInFolder(group) },
                            onCollapseAll: { withAnimation(Motion.disclose) { expanded.subtract(folderIDs) } },
                            onExpandAll: { withAnimation(Motion.disclose) { expanded.formUnion(folderIDs) } }
                        )

                        if isExpanded(group.id) {
                            let v = visibleItems(group)
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(v.shown) { s in
                                    conversationRow(s, scrollID: .folder(group.id, s.id), nested: true)
                                }
                                if v.hidden > 0 {
                                    MacSidebarShowMoreButton(total: group.items.count) {
                                        withAnimation(Motion.disclose) { _ = uncapped.insert(group.id) }
                                    }
                                }
                            }
                            .padding(.leading, 14)
                            .overlay(alignment: .leading) {
                                Rectangle()
                                    .fill(Theme.macHairline.opacity(0.75))
                                    .frame(width: 1)
                                    .padding(.leading, 12)
                                    .padding(.vertical, 4)
                            }
                            .padding(.bottom, 6)
                        }
                    }

                    if !searching && snap.all.isEmpty && !model.sessions.isEmpty && !model.sessionsLoading {
                        VStack(spacing: 8) {
                            Text("No conversations for this filter")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textSecondary)
                            Button("Show All Agents") { withAnimation(Motion.quick) { filter = "all" } }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 6).padding(.bottom, 12)
                .animation(selectionAnimation, value: navigation.selection)
                .animation(selectionAnimation, value: navigation.splitSessionId)
                .animation(selectionAnimation, value: navigation.focusedPane)
            }
            .focusable()
            .focused($sidebarFocused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { moveSelection(-1, snap: snap, proxy: proxy); return .handled }
            .onKeyPress(.downArrow) { moveSelection(1, snap: snap, proxy: proxy); return .handled }
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .overlay {
            if searching && snap.all.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .onAppear { loadExpansion(firstFolder: snap.folders.first?.id) }
        .onChange(of: snap.folders.first?.id) { _, first in loadExpansion(firstFolder: first) }
        .onChange(of: expanded) { _, ids in
            if expansionLoaded { expandedRaw = ids.sorted().joined(separator: "\n") }
        }
        .navigationTitle("Leash")
        .searchable(text: $search, placement: .sidebar, prompt: "搜索对话…")
        .safeAreaBar(edge: .bottom, spacing: 0) { sidebarFooter }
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
