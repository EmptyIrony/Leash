import SwiftUI

/// Spatial native macOS sidebar:
/// - Top Bento navigation deck (Home Launchpad + Team Orbit with live badges) + Spotlight `⌘K` bar.
/// - Interactive gliding Agent Filter pill strip (`matchedGeometryEffect`) when multiple agents are connected.
/// - Redesigned `MacConversationRow` cards with agent brand auras, live GPU equalizer bars, and hover quick actions.
/// - Project folders with 1-click hover `+` to start a conversation directly in that project.
struct MacSidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var onOpenSwitcher: () -> Void
    var onOpenQuota: () -> Void

    @State private var search = ""
    @State private var uncapped: Set<String> = []
    @State private var activeThreadsExpanded = true
    @State private var expanded: Set<String> = []
    @State private var expansionLoaded = false
    @State private var quickCreatingFolder: String?
    @FocusState private var sidebarFocused: Bool
    @Namespace private var selectionNS
    @Namespace private var filterNS

    @AppStorage("agentFilter") private var filter = "all"
    @AppStorage("showThreadSessionsInSidebar") private var showThreadSessions = false
    @AppStorage("expandedProjectFolders") private var expandedRaw: String?

    private static let generalFolder = "leash.general"
    private var team: TeamModel { .shared }

    private struct FolderGroup: Identifiable {
        let id: String
        let agent: String
        let folder: String
        let items: [SessionSummary]
    }

    private enum ScrollID: Hashable {
        case team
        case thread(String)
        case needsYou(String)
        case active(String)
        case folder(String, String)
    }

    private var searching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }
    private var multiAgent: Bool { model.agents.count > 1 }
    private var filterAgent: AgentInfo? { multiAgent ? model.agents.first(where: { $0.id == filter }) : nil }
    private var showsAllAgents: Bool { multiAgent && filterAgent == nil }

    private var selectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.14) : .snappy(duration: 0.24, extraBounce: 0.05)
    }

    private func folderKey(_ s: SessionSummary) -> String {
        if model.folderTitle(s.cwd, agent: s.agent).isGeneral { return Self.generalFolder }
        let p = model.shortPath(s.cwd, agent: s.agent)
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }

    private func computeSnapshot() -> (all: [SessionSummary], needsYou: [SessionSummary], working: [SessionSummary], folders: [FolderGroup]) {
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
            if hiddenThreadSids.contains(s.id) && s.id != sel && s.pendingCount == 0 { continue }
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

    private func isExpanded(_ id: String) -> Bool { searching || expanded.contains(id) }

    private func visibleItems(_ g: FolderGroup) -> (shown: [SessionSummary], hidden: Int) {
        let cap = 5
        if searching || g.items.count <= cap + 2 || uncapped.contains(g.id) { return (g.items, 0) }
        let shown = Array(g.items.prefix(cap)) + g.items.dropFirst(cap).filter(\.running)
        return (shown, g.items.count - shown.count)
    }

    var body: some View {
        let snap = computeSnapshot()
        let board = team.board
        let folderIDs = Set(snap.folders.map(\.id))

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    // 1. Top Bento Workspace Deck (Home + Team + Quick Jump)
                    workspaceBentoDeck(board)
                        .padding(.bottom, 6)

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

    // MARK: - Compact Liquid Glass Navigation Bar (Home / Team)

    private func workspaceBentoDeck(_ board: TeamBoard) -> some View {
        let isHome = navigation.selection == nil
        let isTeam = MacNavigation.isTeam(navigation.selection)
        let teamAlerts = board.needsYouCount

        return GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                navPill(
                    title: "首页",
                    symbol: "sparkles",
                    tint: Theme.accent,
                    selected: isHome,
                    badge: nil
                ) {
                    navigation.select(nil)
                }

                navPill(
                    title: "团队",
                    symbol: "person.3.fill",
                    tint: AgentAura.color(for: "agy"),
                    selected: isTeam,
                    badge: teamAlerts > 0 ? teamAlerts : nil
                ) {
                    select(MacNavigation.teamTag)
                }
                .id(ScrollID.team)
            }
        }
    }

    private func navPill(
        title: LocalizedStringKey,
        symbol: String,
        tint: Color,
        selected: Bool,
        badge: Int?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(selected ? tint : Theme.textSecondary)
                Text(title)
                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let badge, badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Theme.attention, in: .capsule)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(selected ? tint.opacity(0.18) : .clear).interactive(), in: .capsule)
    }

    // MARK: - Interactive Agent Filter Strip

    @ViewBuilder private var agentFilterStrip: some View {
        let equalWidth = model.agents.count <= 3
        Group {
            if equalWidth {
                HStack(spacing: 2) {
                    filterPill(id: "all", label: String(localized: "All"), color: Theme.accent, ready: true, fillWidth: true)
                    ForEach(model.agents) { a in
                        filterPill(id: a.id, label: Self.shortAgentName(a), color: AgentAura.color(for: a.id), ready: a.isReady, fillWidth: true)
                    }
                }
                .padding(3)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        filterPill(id: "all", label: String(localized: "All"), color: Theme.accent, ready: true, fillWidth: false)
                        ForEach(model.agents) { a in
                            filterPill(id: a.id, label: Self.shortAgentName(a), color: AgentAura.color(for: a.id), ready: a.isReady, fillWidth: false)
                        }
                    }
                    .padding(3)
                }
            }
        }
        .glassEffect(.regular, in: .capsule)
    }

    private func filterPill(id: String, label: String, color: Color, ready: Bool, fillWidth: Bool) -> some View {
        let active = (id == "all" && filterAgent == nil) || filterAgent?.id == id
        return Button {
            withAnimation(Motion.quick) { filter = id }
        } label: {
            HStack(spacing: 4) {
                if id != "all" {
                    Circle()
                        .fill(ready ? color : Theme.textTertiary.opacity(0.45))
                        .frame(width: 5.5, height: 5.5)
                }
                Text(verbatim: label)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, fillWidth ? 4 : 8)
            .frame(maxWidth: fillWidth ? .infinity : nil)
            .frame(height: 24)
            .background {
                if active {
                    Capsule()
                        .fill(Theme.bgRaised.opacity(0.92))
                        .shadow(color: .black.opacity(0.10), radius: 3, y: 1)
                        .matchedGeometryEffect(id: "agentFilterPill", in: filterNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private static func shortAgentName(_ a: AgentInfo) -> String {
        if a.id == "claude" { return "Claude" }
        if a.id == "codex" { return "Codex" }
        if a.id == "agy" { return "Agy" }
        return a.label
    }

    // MARK: - Conversation Row

    private func conversationRow(_ s: SessionSummary, scrollID: ScrollID, showFolder: Bool = false, nested: Bool = false) -> some View {
        let unread = model.isUnread(s)
        let selected = navigation.selection == s.id
        let folder = showFolder ? model.folderTitle(s.cwd, agent: s.agent).title : nil
        return MacConversationRow(
            session: s,
            showAgent: showsAllAgents,
            nested: nested,
            draft: model.drafts[s.id],
            unread: unread,
            selected: selected,
            folderLabel: folder,
            selectionNS: selectionNS,
            onSelect: { select(s.id) },
            onOpenInSplit: { navigation.openSplitView(sessionId: s.id) },
            onToggleUnread: { withAnimation(Motion.quick) { model.setUnread(s.id, !unread) } }
        )
        .id(scrollID)
    }

    private func priorityHeader(title: LocalizedStringKey, count: Int, tint: Color, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11))
            Text(title).font(.system(size: 11.5, weight: .semibold))
            Spacer(minLength: 6)
            Text(count, format: .number)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(tint.opacity(0.14), in: .capsule)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 3)
    }

    // MARK: - Minimal Liquid Glass Footer Dock

    private var footerStatusLabel: String {
        if !model.isConfigured { return String(localized: "未配对") }
        if !model.isConnected { return model.statusText }
        let readyCount = model.agents.filter(\.isReady).count
        if readyCount > 0 { return "\(readyCount) 个 Agent 就绪" }
        return String(localized: "已连接")
    }

    private var sidebarFooter: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                Button { openSettings() } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(model.statusColor)
                            .frame(width: 7, height: 7)
                            .shadow(color: model.statusColor.opacity(0.55), radius: 3)
                        Text(verbatim: footerStatusLabel)
                            .font(Theme.MacFont.sidebarFooter)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .help(Text(model.statusText))

                Button { openSettings() } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .help(Text("Settings (⌘,)"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Section & Status Helpers

    private func sectionHeader(title: Text, systemImage: String, count: Int, open: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 10)
                Image(systemName: systemImage).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
                title.font(Theme.MacFont.sidebarSection).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Spacer(minLength: 6)
                Text(count, format: .number).font(Theme.MacFont.sidebarMeta.monospacedDigit()).foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .macHover(cornerRadius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .animation(Motion.quick, value: open)
    }

    private var downAgents: [AgentInfo] {
        if model.agents.isEmpty {
            return model.agentState == "ready" ? [] : [AgentInfo(id: "agy", label: "Antigravity", state: model.agentState, error: model.agentError, home: nil, name: nil, imageInput: false)]
        }
        return model.agents.filter { !$0.isReady }
    }

    @ViewBuilder private var statusCard: some View {
        if !model.isConfigured {
            VStack(alignment: .leading, spacing: 5) {
                Button { navigation.select(nil) } label: {
                    Label("Pair your computer", systemImage: "link")
                }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.accent)
                Text("Run `leash pair` in Terminal, then paste the pairing link.")
                    .font(Theme.MacFont.sidebarMeta)
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
            .padding(.top, 4)
        } else if case .failed(let msg) = model.connection {
            Label(msg, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.danger)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.top, 4)
        } else if model.isConnected && !downAgents.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(downAgents) { a in
                    HStack(spacing: 8) {
                        if a.state == "starting" { ActivitySpinner(size: 13) } else { AgentIcon(agent: a.id, size: 15) }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.state == "starting" ? "Starting \(a.label)…" : "\(a.label) offline")
                                .font(.system(size: 12, weight: .medium))
                            if let e = a.error { Text(verbatim: e).font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary).lineLimit(2) }
                        }
                        Spacer(minLength: 4)
                        if a.state == "down" {
                            Button("Restart") { model.restartAgent(a.id) }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
            .padding(.top, 4)
        }
    }

    private func select(_ id: String) {
        navigation.select(id)
        sidebarFocused = true
    }

    private func quickNewInFolder(_ group: FolderGroup) {
        guard quickCreatingFolder == nil else { return }
        quickCreatingFolder = group.id
        Task {
            defer { quickCreatingFolder = nil }
            do {
                let id = try await model.newSession(cwd: group.folder, agent: group.agent)
                navigation.select(id)
                MacToastCenter.shared.show(String(localized: "New chat in \(model.folderTitle(group.folder, agent: group.agent).title)"), systemImage: "sparkles")
            } catch {
                MacToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
            }
        }
    }

    private func loadExpansion(firstFolder: String?) {
        guard !expansionLoaded else { return }
        if let raw = expandedRaw {
            expanded = Set(raw.split(separator: "\n").map(String.init))
            expansionLoaded = true
        } else if let firstFolder {
            expanded = [firstFolder]
            expansionLoaded = true
        }
    }

    private func moveSelection(_ step: Int, snap: (all: [SessionSummary], needsYou: [SessionSummary], working: [SessionSummary], folders: [FolderGroup]), proxy: ScrollViewProxy) {
        var items: [(tag: String, scrollID: ScrollID)] = [(MacNavigation.teamTag, .team)]
        if activeThreadsExpanded {
            items += team.board.open.map { (MacNavigation.threadTag($0.id), .thread($0.id)) }
        }
        items += snap.needsYou.map { ($0.id, .needsYou($0.id)) }
        items += snap.working.map { ($0.id, .active($0.id)) }
        for g in snap.folders where isExpanded(g.id) {
            items += visibleItems(g).shown.map { ($0.id, .folder(g.id, $0.id)) }
        }
        guard !items.isEmpty else { return }
        let next: Int
        if let current = navigation.selection, let i = items.firstIndex(where: { $0.tag == current }) {
            next = min(max(i + step, 0), items.count - 1)
        } else {
            next = step > 0 ? 0 : items.count - 1
        }
        navigation.select(items[next].tag)
        withAnimation(Motion.quick) {
            proxy.scrollTo(items[next].scrollID)
        }
    }
}

// MARK: - Spatial Conversation Row (Comfortable 13pt Size + Clean Level-2 Nesting)

private struct MacConversationRow: View {
    let session: SessionSummary
    let showAgent: Bool
    let nested: Bool
    let draft: String?
    let unread: Bool
    let selected: Bool
    let folderLabel: String?
    let selectionNS: Namespace.ID
    let onSelect: () -> Void
    let onOpenInSplit: () -> Void
    let onToggleUnread: () -> Void

    @State private var hovered = false

    private var aura: Color { AgentAura.color(for: session.agent) }
    private var needsYou: Bool { session.pendingCount > 0 }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                // Clean, proportional leading glyph (bare icon when nested so child never visually outweighs its folder)
                Group {
                    if needsYou {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.attention)
                    } else if session.running {
                        MacLiveEqualizer(tint: aura, height: 11)
                    } else {
                        AgentIcon(agent: session.agent, size: nested ? 14.5 : 15)
                    }
                }
                .frame(width: nested ? 18 : 24, height: nested ? 18 : 24)
                .background {
                    if !nested {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(needsYou ? Theme.attention.opacity(0.16) : (session.running ? aura.opacity(0.14) : Theme.macHoverBg))
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if unread && !needsYou {
                            Circle()
                                .fill(Theme.accent)
                                .frame(width: 6, height: 6)
                                .transition(Motion.pop)
                        }
                        Text(session.displayTitle)
                            .font(.system(size: 13, weight: selected || unread ? .semibold : (nested ? .regular : .medium)))
                            .foregroundStyle(selected || unread ? Theme.textPrimary : Theme.textPrimary.opacity(nested ? 0.88 : 0.96))
                            .lineLimit(1)
                    }

                    HStack(spacing: 5) {
                        if let folderLabel {
                            Text(verbatim: folderLabel)
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
                        if let draft, !draft.isEmpty {
                            Text("Draft: \(draft)")
                                .foregroundStyle(Theme.attention)
                                .lineLimit(1)
                        } else if let thread = session.thread {
                            Label(thread, systemImage: "arrow.triangle.branch")
                                .foregroundStyle(Theme.accent)
                                .lineLimit(1)
                        } else if let d = session.updatedAt {
                            if folderLabel != nil { Text(verbatim: "·").foregroundStyle(Theme.textTertiary) }
                            Text(d, format: .relative(presentation: .named))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11))
                }

                Spacer(minLength: 4)

                if needsYou {
                    Text("\(session.pendingCount)")
                        .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(Theme.attention, in: .capsule)
                } else if session.lockedBy != nil {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.macSelectedBg)
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(aura.opacity(0.3), lineWidth: 0.85)
                        }
                        .matchedGeometryEffect(id: "macSidebarSelection", in: selectionNS)
                } else if needsYou {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.attention.opacity(hovered ? 0.13 : 0.07))
                } else if hovered {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.macHoverBg)
                }
            }
            .overlay(alignment: .leading) {
                if selected {
                    Capsule()
                        .fill(aura)
                        .frame(width: 2.5, height: 16)
                        .padding(.leading, 2)
                        .matchedGeometryEffect(id: "macSidebarAccentBar", in: selectionNS)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
        .contextMenu {
            Button(action: onOpenInSplit) {
                Label("在分屏中打开", systemImage: "rectangle.split.1x2")
            }
            Divider()
            Button(action: onToggleUnread) {
                if unread { Label("Mark as Read", systemImage: "envelope.open.fill") }
                else { Label("Mark as Unread", systemImage: "envelope.badge.fill") }
            }
        }
    }
}

/// Level-3 quiet tertiary disclosure aligned cleanly under nested conversation rows.
private struct MacSidebarShowMoreButton: View {
    let total: Int
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text("展开全部 \(total) 条")
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .font(.system(size: 12, weight: .regular))
            .foregroundStyle(hovered ? Theme.accent : Theme.textTertiary)
            .padding(.horizontal, 8)
            .frame(height: 28, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .macHover(cornerRadius: 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
    }
}

/// Level-1 Project Folder Header: clearly larger & stronger (14pt Semibold) than nested Level-2 rows (13pt Regular).
private struct MacFolderSectionHeader: View {
    let title: String
    let isGeneral: Bool
    let count: Int
    let open: Bool
    let runningCount: Int
    let unreadCount: Int
    let creating: Bool
    let canCreate: Bool
    let searching: Bool
    let canCollapseAll: Bool
    let canExpandAll: Bool
    let onToggle: () -> Void
    let onQuickNew: () -> Void
    let onCollapseAll: () -> Void
    let onExpandAll: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 10)
                    Image(systemName: isGeneral ? "tray.fill" : "folder.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(isGeneral ? Theme.textSecondary : Theme.accent.opacity(0.88))
                    Text(verbatim: title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !open {
                        if runningCount > 0 { MacLiveEqualizer(tint: Theme.running, height: 10) }
                        if unreadCount > 0 {
                            Circle().fill(Theme.accent).frame(width: 6, height: 6)
                                .transition(Motion.pop)
                        }
                    }
                    if !hovered && !creating {
                        Text(count, format: .number)
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                            .contentTransition(.numericText())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if creating {
                ProgressView().controlSize(.mini).frame(width: 22, height: 22)
            } else if hovered && canCreate {
                Button(action: onQuickNew) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 22, height: 22)
                        .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.pressable)
                .help(Text("New conversation in \(title)"))
                .transition(Motion.pop)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .macHover(cornerRadius: 8)
        .padding(.top, open ? 8 : 2)
        .onHover { inside in withAnimation(Motion.quick) { hovered = inside } }
        .animation(Motion.quick, value: open)
        .contextMenu {
            if canCreate {
                Button("New Conversation in \(title)", systemImage: "square.and.pencil", action: onQuickNew)
                Divider()
            }
            if !searching {
                Button("Collapse All", systemImage: "rectangle.compress.vertical", action: onCollapseAll)
                    .disabled(!canCollapseAll)
                Button("Expand All", systemImage: "rectangle.expand.vertical", action: onExpandAll)
                    .disabled(!canExpandAll)
            }
        }
    }
}
