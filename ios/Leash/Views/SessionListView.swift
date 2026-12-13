import SwiftUI

struct SessionListView: View {
    @Environment(AppModel.self) private var model
    @Binding var showSettings: Bool
    @Binding var showNew: Bool
    #if os(macOS)
    /// The conversation shown in the window's detail column (the Mac's sidebar selects; the iPhone's list pushes).
    @Binding var selection: String?
    /// Folders whose "Show All" was clicked: the sidebar opens them in place instead of pushing a list.
    @State private var uncapped: Set<String> = []
    /// Active thread sessions are shown under Active Threads above; hide duplicates in folder groups by default.
    @AppStorage("showThreadSessionsInSidebar") private var showThreadSessions = false
    /// Disclosure state for the Active Threads sidebar section.
    @State private var activeThreadsExpanded = true
    /// The sidebar takes ↑ / ↓ once a row was clicked.
    @FocusState private var sidebarFocused: Bool
    /// Glides the calm selection pill and leading accent bar smoothly from the previous row to the new one.
    @Namespace private var selectionNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif
    #if os(iOS)
    /// The Chats tab next to Team (RootView): compose and search move to the navigation bar, clear of the tab bar, and
    /// conversations of open Team threads live in Team unless Settings › Team says otherwise.
    var inTabBar = false
    @AppStorage("showThreadSessionsInChats") private var showThreadSessions = false
    #endif
    @State private var search = ""
    @State private var showQuota = false
    /// The quota sheet zooms out of (and back into) the toolbar rings.
    @Namespace private var quotaZoom
    @AppStorage("agentFilter") private var filter = "all"
    /// Open folder sections (group ids). @State drives the disclosure animation; mirrored to defaults below.
    @State private var expanded: Set<String> = []
    @State private var expansionLoaded = false
    #if os(macOS)
    // folders are project directories on the Mac (merged across agents), so their ids differ from the phone's
    @AppStorage("expandedProjectFolders") private var expandedRaw: String?
    #else
    @AppStorage("expandedFolders") private var expandedRaw: String?
    #endif

    private var multiAgent: Bool { model.agents.count > 1 }
    /// The agent the list is narrowed to; nil shows every agent (also when the saved one is no longer connected).
    private var filterAgent: AgentInfo? { multiAgent ? model.agents.first(where: { $0.id == filter }) : nil }
    /// Every agent's conversations are listed, so each row and folder says whose it is.
    private var showsAllAgents: Bool { multiAgent && filterAgent == nil }

    private var filtered: [SessionSummary] {
        #if os(macOS)
        let hiddenThreadSids: Set<String> = (!searching && !showThreadSessions) ? TeamModel.shared.board.activeSessionIds : []
        #else
        let hiddenThreadSids: Set<String> = (inTabBar && !searching && !showThreadSessions) ? TeamModel.shared.board.activeSessionIds : []
        #endif
        return model.sessions.filter { s in
            #if os(macOS)
            if hiddenThreadSids.contains(s.id) && s.id != selection && s.pendingCount == 0 { return false }
            #else
            if hiddenThreadSids.contains(s.id) && s.pendingCount == 0 { return false }
            #endif
            return (filterAgent == nil || s.agent == filterAgent?.id) &&
            (search.isEmpty || s.displayTitle.localizedCaseInsensitiveContains(search) || s.cwd.localizedCaseInsensitiveContains(search))
        }
    }

    private var needsYou: [SessionSummary] { filtered.filter { $0.pendingCount > 0 } }
    #if os(macOS)
    /// Sessions currently running a turn (not blocked on an approval), promoted above the project folders.
    private var activeSessions: [SessionSummary] { filtered.filter { $0.pendingCount == 0 && $0.running } }
    #endif

    #if os(macOS)
    /// The one "General" folder: every agent's home directory.
    private static let generalFolder = "leash.general"

    /// A project directory as a folder id, whichever agent works in it; agents' home directories share "General".
    /// Normalizes via `shortPath` so the same home-relative project (e.g. `~/workspace/Leash`) merges across local
    /// macOS and remote Linux agents whose absolute home prefixes differ.
    private func folderKey(_ s: SessionSummary) -> String {
        if model.folderTitle(s.cwd, agent: s.agent).isGeneral { return Self.generalFolder }
        let p = model.shortPath(s.cwd, agent: s.agent)
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }
    #endif

    /// Sections keyed by agent + folder ("General" = the agent's home directory); on the Mac by folder alone, its
    /// rows newest first across agents (each row shows its agent's mark).
    private var grouped: [FolderGroup] { groups(of: filtered) }

    private func groups(of list: [SessionSummary]) -> [FolderGroup] {
        var order: [String] = []
        var map: [String: [SessionSummary]] = [:]
        #if os(macOS)
        for s in list where s.pendingCount == 0 && !s.running {
            let k = folderKey(s)
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(s)
        }
        #else
        for s in list where s.pendingCount == 0 {
            let k = s.agent + "|" + s.cwd
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(s)
        }
        #endif
        return order.compactMap { k in
            guard let items = map[k], let first = items.first else { return nil }
            return FolderGroup(id: k, agent: first.agent, folder: first.cwd, items: items)
        }
    }

    // MARK: Collapsing (Notes / Files style: native sidebar disclosure)

    /// Search looks through every folder, so it shows them all open without touching what the user chose.
    private var searching: Bool { !search.isEmpty }
    private func isExpanded(_ id: String) -> Bool { searching || expanded.contains(id) }

    #if os(iOS)
    private func expansion(_ id: String) -> Binding<Bool> {
        Binding(get: { isExpanded(id) }, set: { open in
            guard !searching else { return }
            Haptics.selection()
            withAnimation(Motion.disclose) { if open { expanded.insert(id) } else { expanded.remove(id) } }
        })
    }
    #endif

    private func setExpanded(_ ids: Set<String>) {
        withAnimation(Motion.disclose) { expanded = ids }
    }

    /// First launch: only the folder with the newest conversation starts open.
    private func loadExpansion() {
        guard !expansionLoaded else { return }
        if let raw = expandedRaw {
            expanded = Set(raw.split(separator: "\n").map(String.init))
        } else if let first = grouped.first?.id {
            expanded = [first]
        } else { return }
        expansionLoaded = true
    }

    /// Big folders show their newest few inline and the rest behind "Show All" (Mail / Notes); running ones always show.
    private func visibleItems(_ g: FolderGroup) -> (shown: [SessionSummary], hidden: Int) {
        let cap = 5
        if searching || g.items.count <= cap + 2 { return (g.items, 0) }
        #if os(macOS)
        if uncapped.contains(g.id) { return (g.items, 0) }
        #endif
        let shown = Array(g.items.prefix(cap)) + g.items.dropFirst(cap).filter(\.running)
        return (shown, g.items.count - shown.count)
    }

    /// The Mac's sidebar selects a conversation for the detail column; the iPhone's list pushes it.
    @ViewBuilder private var list: some View {
        #if os(macOS)
        macSidebar
        #else
        List { sections }
        #endif
    }

    #if os(iOS)
    @ViewBuilder private var sections: some View {
            // Single pass over sessions per render (previously filtered & grouped once per folder header: O(F × S)).
            let all = filtered
            let needs = all.filter { $0.pendingCount > 0 }
            let folders = groups(of: all)
            let folderIDs = Set(folders.map(\.id))

            // the Mac filters from the sidebar's toolbar (agentFilterMenu): agent names don't fit as segments there
            if multiAgent {
                Section {
                    Picker("Agent", selection: $filter) {
                        Text("All").tag("all")
                        ForEach(model.agents) { a in Text(verbatim: a.label).tag(a.id) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: filter) { _, _ in Haptics.selection() }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }
            statusCard
            if !needs.isEmpty {
                Section {
                    ForEach(needs) { s in row(s) }
                } header: {
                    Label("Needs you", systemImage: "hand.raised.fill")
                        .font(.subheadline.weight(.semibold)).textCase(nil)
                        .foregroundStyle(Theme.attention)
                }
            }
            ForEach(folders) { group in
                Section(isExpanded: expansion(group.id)) {
                    let v = visibleItems(group)
                    ForEach(v.shown) { s in row(s) }
                    if v.hidden > 0 {
                        NavigationLink(value: FolderRoute(agent: group.agent, folder: group.folder)) {
                            Text("Show All (\(group.items.count))").foregroundStyle(Theme.accent)
                        }
                        .listRowBackground(Theme.bgRaised)
                    }
                } header: {
                    folderHeader(group, allIDs: folderIDs)
                }
            }
            // an agent picked in the filter has none (the overlay would sit on the picker)
            if !searching && all.isEmpty && !model.sessions.isEmpty && !model.sessionsLoading {
                Section { firstUseEmpty }
                    .listRowBackground(Color.clear)
            }
    }
    #endif

    var body: some View {
        list
        .listStyle(.sidebar)
        .onAppear {
            loadExpansion()
            UserDefaults.standard.removeObject(forKey: "collapsedFolders")
        }
        .onChange(of: model.sessions.first?.id) { loadExpansion() }
        .onChange(of: expanded) { _, ids in if expansionLoaded { expandedRaw = ids.sorted().joined(separator: "\n") } }
        #if os(iOS)
        // the Mac's sidebar keeps the system's own glass: the space background is the detail column's
        .scrollContentBackground(.hidden)
        .background { SpaceBackground() }
        #endif
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .refreshable { await model.refreshSessions() }
        .overlay {
            if searching && filtered.isEmpty {
                ContentUnavailableView.search(text: search)
            } else if model.agentReady && model.sessions.isEmpty && !model.sessionsLoading {
                firstUseEmpty
            }
        }
        .sheet(isPresented: $showQuota) {
            QuotaSheet()
                .zoomTransition(sourceID: "quota", in: quotaZoom)
                #if os(iOS)
                .sheetDetents([.medium, .large])   // a Mac sheet sizes itself to the agents (MacQuotaSheet)
                #endif
        }
        .navigationTitle("Leash")
        .navigationSubtitle(model.statusText)
        #if os(macOS)
        // the field filters this list, so it sits on top of it (HIG: search in the sidebar when it filters the sidebar)
        .searchable(text: $search, placement: .sidebar, prompt: "Search conversations")
        // ambient status only; a bar, so the list fades out under it instead of showing through
        .safeAreaBar(edge: .bottom, spacing: 0) { connectionRow }
        .toolbar {
            if multiAgent {
                ToolbarItem(placement: .primaryAction) { agentFilterMenu }
            }
            // quota is status, not navigation: the chip under the composer shows it
            ToolbarItem(placement: .primaryAction) {
                Button { showNew = true } label: { Label("New Conversation", systemImage: "square.and.pencil") }
                    .disabled(!model.agentReady)
            }
        }
        #else
        .modifier(ChatsSearch(text: $search, inTabBar: inTabBar))
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showSettings = true } label: { ConnectionDot() }
            }
            if model.isConnected {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showQuota = true } label: { QuotaRings(pool: model.tightestPool, known: !model.quotas.isEmpty) }
                }
                .matchedTransitionSource(id: "quota", in: quotaZoom)
            }
            if inTabBar {
                // the floating tab bar owns the bottom edge: compose sits with the other actions on top
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNew = true } label: { Label("New Conversation", systemImage: "square.and.pencil") }
                        .disabled(!model.agentReady)
                }
            } else {
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button { showNew = true } label: { Image(systemName: "square.and.pencil") }
                        .disabled(!model.agentReady)
                }
            }
        }
        #endif
    }

    #if os(macOS)
    /// Which agent's conversations the sidebar lists, as Mail's filter button: in the toolbar it stays in view while
    /// the list scrolls, and it fills in while it hides some of them (the choice is remembered across launches).
    private var agentFilterMenu: some View {
        Menu {
            Picker("Agent", selection: $filter) {
                Text("All").tag("all")
                ForEach(model.agents) { a in Text(verbatim: a.label).tag(a.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Toggle("Show Active Thread Sessions", isOn: $showThreadSessions)
        } label: {
            Label("Agent", systemImage: filterAgent == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .help(filterAgent.map { Text(verbatim: $0.label) } ?? Text("All"))
    }

    /// How the link to the bridge is doing; a click opens Settings (also in the app menu, ⌘,).
    private var connectionRow: some View {
        Button { showSettings = true } label: {
            HStack(spacing: 7) {
                Circle().fill(model.statusColor).frame(width: 7, height: 7)
                Text(model.statusText).font(Theme.MacFont.sidebarFooter).foregroundStyle(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .macHover(cornerRadius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .frame(height: 32)
        .overlay(alignment: .top) { Rectangle().fill(Theme.macHairline).frame(height: 1) }
        .accessibilityLabel(Text("Connection: \(model.statusText)"))
    }

    // MARK: Mac sidebar

    /// Unique scroll-target identity per sidebar section so a session moving between `Needs you`, `Working`, and
    /// its project folder never collides on `.id(...)` inside the `ScrollViewReader`.
    private enum SidebarScrollID: Hashable {
        case team
        case thread(String)
        case needsYou(String)
        case active(String)
        case folder(String, String)
    }

    private var selectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.14) : .snappy(duration: 0.24, extraBounce: 0.04)
    }

    /// The Mac's sidebar is drawn here rather than by a sidebar List: a selected row takes a calm tint with an accent
    /// bar instead of the solid accent, read rows keep no empty unread gutter, and rows never overlap while the
    /// outline view animates its batch updates. Uses an eager `VStack` (folders are capped at 5 rows each) so SwiftUI
    /// never freezes stale recycled rows when sessions move between `Working` and their project folders, and glides
    /// the selection highlight smoothly with `matchedGeometryEffect`. ↑ / ↓ move selection once the list has focus.
    private var macSidebar: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    macSidebarRows
                }
                .padding(.horizontal, 8)
                .padding(.top, 4).padding(.bottom, 8)
                .animation(selectionAnimation, value: selection)
            }
            .focusable()
            .focused($sidebarFocused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { moveSelection(-1, proxy: proxy); return .handled }
            .onKeyPress(.downArrow) { moveSelection(1, proxy: proxy); return .handled }
        }
    }

    @ViewBuilder private var macSidebarRows: some View {
        let board = TeamModel.shared.board
        // one pass over the conversations per update: each folder header used to group them all again (a click on a
        // row re-runs this, so with many folders a selection cost tens of ms here)
        let all = filtered
        let needsYou = all.filter { $0.pendingCount > 0 }
        let activeSessions = all.filter { $0.pendingCount == 0 && $0.running }
        let folders = groups(of: all)
        let folderIDs = Set(folders.map(\.id))
        // who is doing what across the agents, above their conversations (LeashMac/TeamView.swift)
        MacSidebarRow(selected: MacNavigation.isTeam(selection), selectionNS: selectionNS, action: { select(MacNavigation.teamTag) }) {
            TeamSidebarRow()
        }
        .id(SidebarScrollID.team)
        let openThreads = board.open
        if !openThreads.isEmpty {
            macSectionHeader(title: Text("Active Threads"), systemImage: "arrow.triangle.branch", count: openThreads.count,
                             open: activeThreadsExpanded) {
                withAnimation(Motion.disclose) { activeThreadsExpanded.toggle() }
            }
            if activeThreadsExpanded {
                ForEach(openThreads) { t in
                    let tag = MacNavigation.threadTag(t.id)
                    MacSidebarRow(selected: selection == tag, selectionNS: selectionNS, action: { select(tag) }) {
                        SidebarThreadRow(thread: t, board: board, selected: selection == tag)
                    }
                    .id(SidebarScrollID.thread(t.id))
                }
            }
        }
        macStatusCard
        if !needsYou.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill").font(.system(size: 11))
                Text("Needs you").font(Theme.MacFont.sidebarSection)
                Spacer(minLength: 6)
                Text(needsYou.count, format: .number)
                    .font(Theme.MacFont.sidebarMeta.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            }
            .foregroundStyle(Theme.attention)
            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
            ForEach(needsYou) { s in macRow(s, scrollID: .needsYou(s.id), showFolder: true) }
        }
        if !activeSessions.isEmpty {
            HStack(spacing: 6) {
                Circle().fill(Theme.running).frame(width: 7, height: 7)
                Text("Working").font(Theme.MacFont.sidebarSection)
                Spacer(minLength: 6)
                Text(activeSessions.count, format: .number)
                    .font(Theme.MacFont.sidebarMeta.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            }
            .foregroundStyle(Theme.running)
            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
            ForEach(activeSessions) { s in macRow(s, scrollID: .active(s.id), showFolder: true) }
        }
        ForEach(folders) { group in
            macFolderHeader(group, allIDs: folderIDs)
            if isExpanded(group.id) {
                let v = visibleItems(group)
                ForEach(v.shown) { s in macRow(s, scrollID: .folder(group.id, s.id)) }
                if v.hidden > 0 {
                    Button { withAnimation(Motion.disclose) { _ = uncapped.insert(group.id) } } label: {
                        HStack(spacing: 3) {
                            Text("Show All (\(group.items.count))")
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .macHover(cornerRadius: 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        // an agent picked in the filter has none
        if !searching && all.isEmpty && !model.sessions.isEmpty && !model.sessionsLoading {
            firstUseEmpty.padding(.top, 24)
        }
    }

    private func select(_ id: String) {
        selection = id
        sidebarFocused = true
    }

    private func macRow(_ s: SessionSummary, scrollID: SidebarScrollID, showFolder: Bool = false) -> some View {
        let unread = model.isUnread(s)
        let selected = selection == s.id
        let folder = showFolder ? model.folderTitle(s.cwd, agent: s.agent).title : nil
        return MacSidebarRow(selected: selected, selectionNS: selectionNS, action: { select(s.id) }) {
            SessionRow(session: s, showAgent: showsAllAgents, draft: model.drafts[s.id], unread: unread, selected: selected, folderLabel: folder)
        }
        .readStateActions(s.id, unread: unread)
        .id(scrollID)
    }

    /// A small section title that opens and closes what is under it ("Active Threads").
    private func macSectionHeader(title: Text, systemImage: String, count: Int, open: Bool, toggle: @escaping () -> Void) -> some View {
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

    /// A project folder: a click anywhere on it opens or closes it. Collapsed, it says whether something in it is
    /// working or unread; its count always shows, quietly. Right-click for Collapse All / Expand All.
    private func macFolderHeader(_ group: FolderGroup, allIDs ids: Set<String>) -> some View {
        let (title, isGeneral) = model.folderTitle(group.folder, agent: group.agent)
        let open = isExpanded(group.id)
        let runningCount = group.items.filter(\.running).count
        let unreadCount = group.items.filter { model.isUnread($0) }.count
        return Button {
            guard !searching else { return }
            withAnimation(Motion.disclose) {
                if expanded.contains(group.id) { expanded.remove(group.id) } else { expanded.insert(group.id) }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.textTertiary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 10)
                Image(systemName: isGeneral ? "tray" : "folder").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                Text(verbatim: title).font(Theme.MacFont.sidebarSection).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Spacer(minLength: 6)
                if !open {
                    if runningCount > 0 { ActivitySpinner(size: 12) }
                    if unreadCount > 0 {
                        Circle().fill(Theme.accent).frame(width: 6, height: 6)
                            .accessibilityLabel(Text("\(unreadCount) unread"))
                            .transition(Motion.pop)
                    }
                }
                Text(group.items.count, format: .number)
                    .font(Theme.MacFont.sidebarMeta.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .macHover(cornerRadius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .animation(Motion.quick, value: open)
        .contextMenu {
            if !searching {
                Button("Collapse All", systemImage: "rectangle.compress.vertical") { setExpanded(expanded.subtracting(ids)) }
                    .disabled(ids.isDisjoint(with: expanded))
                Button("Expand All", systemImage: "rectangle.expand.vertical") { setExpanded(expanded.union(ids)) }
                    .disabled(ids.isSubset(of: expanded))
            }
        }
    }

    /// Every row ↑ / ↓ can land on, top to bottom as drawn, with its unique scroll-target id.
    private var macSelectableItems: [(tag: String, scrollID: SidebarScrollID)] {
        var items: [(String, SidebarScrollID)] = [(MacNavigation.teamTag, .team)]
        if activeThreadsExpanded {
            items += TeamModel.shared.board.open.map { (MacNavigation.threadTag($0.id), .thread($0.id)) }
        }
        let all = filtered
        items += all.filter { $0.pendingCount > 0 }.map { ($0.id, .needsYou($0.id)) }
        items += all.filter { $0.pendingCount == 0 && $0.running }.map { ($0.id, .active($0.id)) }
        for g in groups(of: all) where isExpanded(g.id) {
            items += visibleItems(g).shown.map { ($0.id, .folder(g.id, $0.id)) }
        }
        return items
    }

    private func moveSelection(_ step: Int, proxy: ScrollViewProxy) {
        let items = macSelectableItems
        guard !items.isEmpty else { return }
        let next: Int
        if let current = selection, let i = items.firstIndex(where: { $0.tag == current }) {
            next = min(max(i + step, 0), items.count - 1)
        } else {
            next = step > 0 ? 0 : items.count - 1
        }
        selection = items[next].tag
        withAnimation(Motion.quick) {
            proxy.scrollTo(items[next].scrollID)
        }
    }

    /// Pairing, connection and agent problems, as a quiet card at the top of the list.
    @ViewBuilder private var macStatusCard: some View {
        if !model.isConfigured {
            VStack(alignment: .leading, spacing: 4) {
                Button { showSettings = true } label: { Label("Pair with the bridge", systemImage: "link") }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.accent)
                Text("Start the bridge, then paste its pairing link in Settings.")
                    .font(Theme.MacFont.sidebarMeta).foregroundStyle(Theme.textSecondary)
            }
            .macSidebarCard()
        } else if case .failed(let msg) = model.connection {
            Label(msg, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Theme.danger)
                .macSidebarCard()
        } else if model.isConnected && !downAgents.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(downAgents) { a in
                    HStack(spacing: 8) {
                        if a.state == "starting" { ActivitySpinner(size: 14) } else { AgentIcon(agent: a.id, size: 16) }
                        VStack(alignment: .leading, spacing: 2) {
                            if a.state == "starting" { Text("Starting \(a.label)…") } else { Text("\(a.label) is not running") }
                            if let e = a.error { Text(verbatim: e).font(Theme.MacFont.sidebarMeta).foregroundStyle(Theme.textSecondary).lineLimit(3) }
                        }
                        .font(.system(size: 12.5))
                        Spacer(minLength: 4)
                        if a.state == "down" { Button("Restart") { model.restartAgent(a.id) }.buttonStyle(.bordered).controlSize(.small) }
                    }
                }
            }
            .macSidebarCard()
        } else if let e = model.sessionsError {
            Label(e, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(Theme.attention)
                .macSidebarCard()
        }
    }
    #endif

    private var firstUseEmpty: some View {
        ContentUnavailableView {
            Label("No conversations", systemImage: "bubble.left.and.bubble.right")
        } actions: {
            Button("New Conversation") { showNew = true }
                .buttonStyle(.borderedProminent)
                .disabled(!model.agentReady)
        }
    }

    #if os(iOS)
    /// The sidebar list draws the disclosure chevron and makes the header toggle. Collapsed, the header shows how
    /// many conversations it holds and whether one is working. Long-press for Collapse All / Expand All.
    private func folderHeader(_ group: FolderGroup, allIDs ids: Set<String>) -> some View {
        let (title, isGeneral) = model.folderTitle(group.folder, agent: group.agent)
        let open = isExpanded(group.id)
        let runningCount = group.items.filter(\.running).count
        let unreadCount = group.items.filter { model.isUnread($0) }.count
        return HStack(spacing: 6) {
            if showsAllAgents { AgentIcon(agent: group.agent, size: 13) }
            Label(title, systemImage: isGeneral ? "tray" : "folder")
                .sectionLabelStyle()
            Spacer(minLength: 8)
            if !open {
                if runningCount > 0 { ActivitySpinner(size: 12) }
                if unreadCount > 0 {
                    Circle().fill(Theme.accent).frame(width: 7, height: 7)
                        .accessibilityLabel(Text("\(unreadCount) unread"))
                        .transition(Motion.pop)
                }
                Text(group.items.count, format: .number)
                    .font(.subheadline).monospacedDigit()
                    .foregroundStyle(Theme.textTertiary)
                    .contentTransition(.numericText())
            }
        }
        .animation(Motion.quick, value: open)
        .contextMenu {
            if !searching {
                Button("Collapse All", systemImage: "rectangle.compress.vertical") { setExpanded(expanded.subtracting(ids)) }
                    .disabled(ids.isDisjoint(with: expanded))
                Button("Expand All", systemImage: "rectangle.expand.vertical") { setExpanded(expanded.union(ids)) }
                    .disabled(ids.isSubset(of: expanded))
            }
        }
    }

    private func row(_ s: SessionSummary) -> some View {
        let unread = model.isUnread(s)
        return NavigationLink(value: s.id) {
            SessionRow(session: s, showAgent: showsAllAgents, draft: model.drafts[s.id], unread: unread)
                .equatable()
        }
        .listRowBackground(Theme.bgRaised)
        .readStateActions(s.id, unread: unread)
    }
    #endif

    private var downAgents: [AgentInfo] {
        if model.agents.isEmpty {
            return model.agentState == "ready" ? [] : [AgentInfo(id: "agy", label: "Antigravity", state: model.agentState, error: model.agentError, home: nil, name: nil, imageInput: false)]
        }
        return model.agents.filter { !$0.isReady }
    }

    #if os(iOS)
    @ViewBuilder private var statusCard: some View {
        if !model.isConfigured {
            Section {
                Button { showSettings = true } label: { Label("Pair with the bridge", systemImage: "qrcode.viewfinder") }
            } footer: {
                Text("Start the bridge, then scan its QR code.")
            }
                .listRowBackground(Theme.bgRaised)
        } else if case .failed(let msg) = model.connection {
            Section { Label(msg, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.danger) }
                .listRowBackground(Theme.bgRaised)
        } else if model.isConnected && !downAgents.isEmpty {
            Section {
                ForEach(downAgents) { a in
                    HStack(spacing: 10) {
                        if a.state == "starting" { ActivitySpinner() } else { AgentIcon(agent: a.id, size: 18) }
                        VStack(alignment: .leading, spacing: 4) {
                            if a.state == "starting" { Text("Starting \(a.label)…") } else { Text("\(a.label) is not running") }
                            if let e = a.error { Text(verbatim: e).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(3) }
                        }
                        Spacer()
                        if a.state == "down" { Button("Restart") { model.restartAgent(a.id) }.buttonStyle(.bordered).controlSize(.small) }
                    }
                }
            }
            .listRowBackground(Theme.bgRaised)
        } else if let e = model.sessionsError {
            Section { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.attention) }
                .listRowBackground(Theme.bgRaised)
        }
    }
    #endif
}

extension View {
    /// Mail's leading swipe (full swipe toggles) and the same action in the context menu.
    func readStateActions(_ sessionId: String, unread: Bool) -> some View {
        modifier(ReadStateActions(sessionId: sessionId, unread: unread))
    }
}

private struct ReadStateActions: ViewModifier {
    @Environment(AppModel.self) private var model
    let sessionId: String
    let unread: Bool

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                button.tint(Theme.accent)
            }
            .contextMenu { button }
    }

    private var button: some View {
        Button {
            withAnimation(Motion.quick) { model.setUnread(sessionId, !unread) }
        } label: {
            if unread { Label("Mark as Read", systemImage: "envelope.open.fill") } else { Label("Mark as Unread", systemImage: "envelope.badge.fill") }
        }
    }
}

/// Push target for a folder's "Show All".
struct FolderRoute: Hashable {
    let agent: String
    let folder: String
}

extension AppModel {
    /// Section title for a working folder; the agent's home directory is "General".
    func folderTitle(_ folder: String, agent: String) -> (title: String, isGeneral: Bool) {
        let isGeneral = folder.isEmpty || folder == home(for: agent)
        return (isGeneral ? String(localized: "General") : (folder as NSString).lastPathComponent, isGeneral)
    }
}

#if os(iOS)
/// Every conversation in one folder, newest first.
struct FolderSessionsView: View {
    @Environment(AppModel.self) private var model
    let route: FolderRoute
    @State private var search = ""

    private var all: [SessionSummary] { model.sessions.filter { $0.agent == route.agent && $0.cwd == route.folder } }
    private var shown: [SessionSummary] {
        search.isEmpty ? all : all.filter { $0.displayTitle.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            ForEach(shown) { s in
                let unread = model.isUnread(s)
                NavigationLink(value: s.id) { SessionRow(session: s, draft: model.drafts[s.id], unread: unread) }
                    .listRowBackground(Theme.bgRaised)
                    .readStateActions(s.id, unread: unread)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { SpaceBackground() }
        .refreshable { await model.refreshSessions() }
        .overlay {
            if !search.isEmpty && shown.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .navigationTitle(model.folderTitle(route.folder, agent: route.agent).title)
        .navigationSubtitle(String(localized: "\(all.count) conversations"))
        .searchable(text: $search, prompt: "Search conversations")
    }
}
#endif

private struct FolderGroup: Identifiable {
    let id: String          // agent + "|" + cwd (iPhone); the folder alone, or "General" (Mac)
    let agent: String
    let folder: String
    let items: [SessionSummary]
}

struct SessionRow: View, Equatable {
    let session: SessionSummary
    var showAgent = false
    /// Text left unsent in the composer (AppModel.drafts).
    var draft: String?
    /// A turn ended here since it was last opened (AppModel.isUnread).
    var unread = false
    #if os(macOS)
    /// The Mac's sidebar row is selected: the title takes a heavier weight on the calm selection tint.
    var selected = false
    /// Project folder name shown when the row is promoted above its folder ("Needs you", "Working").
    var folderLabel: String? = nil
    #endif
    /// The row sits on the accent fill of a selected sidebar row (the Mac): ink turns white, as the system's rows do.
    @Environment(\.backgroundProminence) private var prominence

    static func == (lhs: SessionRow, rhs: SessionRow) -> Bool {
        #if os(macOS)
        return lhs.session == rhs.session && lhs.showAgent == rhs.showAgent && lhs.draft == rhs.draft
            && lhs.unread == rhs.unread && lhs.selected == rhs.selected && lhs.folderLabel == rhs.folderLabel
        #else
        return lhs.session == rhs.session && lhs.showAgent == rhs.showAgent && lhs.draft == rhs.draft && lhs.unread == rhs.unread
        #endif
    }
    private var onAccent: Bool { prominence == .increased }
    #if os(macOS)
    // the Mac's own sidebar draws a calm selection tint, so the inks stay as they are
    private var ink: Color { Theme.textPrimary }
    private var quietInk: Color { Theme.textTertiary }
    #else
    private var ink: Color { Theme.textPrimary }
    private var quietInk: Color { Theme.textSecondary }
    #endif

    #if os(macOS)
    /// Title over "agent · time"; no gutter is kept for the unread dot, it leads the title only when unread.
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if unread {
                        Circle().fill(Theme.accent)
                            .frame(width: 6, height: 6)
                            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 3 }
                            .accessibilityLabel(Text("Unread"))
                            .transition(Motion.pop)
                    }
                    Text(session.displayTitle)
                        .font(selected ? Theme.MacFont.sidebarTitle.weight(.semibold) : Theme.MacFont.sidebarTitle)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                }
                HStack(spacing: 5) {
                    if showAgent { AgentIcon(agent: session.agent, size: 12) }
                    if let folderLabel {
                        Text(verbatim: folderLabel)
                            .foregroundStyle(quietInk)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if session.thread != nil || draft != nil || session.updatedAt != nil {
                            Text(verbatim: "·").foregroundStyle(quietInk)
                        }
                    }
                    if let thread = session.thread { threadLine(thread) }
                    if let draft { draftLine(draft) }
                    if let d = session.updatedAt {
                        Text(d, format: .relative(presentation: .named))
                            .foregroundStyle(quietInk)
                            .fixedSize()
                            .layoutPriority(1)
                    }
                }
                .font(Theme.MacFont.sidebarMeta)
                .lineLimit(1)
            }
            .animation(Motion.quick, value: unread)
            Spacer(minLength: 4)
            ZStack { statusGlyph }
                .animation(Motion.quick, value: status)
        }
    }
    #else
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // Mail's unread dot, in a gutter every row keeps so titles never shift; it sits on the title's first line
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Circle().fill(onAccent ? .white : Theme.accent)
                    .frame(width: 9, height: 9)
                    .scaleEffect(unread ? 1 : 0.4)
                    .opacity(unread ? 1 : 0)
                    .accessibilityLabel(Text("Unread"))
                    .accessibilityHidden(!unread)
                VStack(alignment: .leading, spacing: 3) {
                    #if os(macOS)
                    // Single-line title keeps NSOutlineView row height deterministic across sidebar/inspector resizes.
                    Text(session.displayTitle).font(.body.weight(.medium)).foregroundStyle(ink).lineLimit(1)
                    #else
                    Text(session.displayTitle).font(.body.weight(.medium)).foregroundStyle(ink).lineLimit(2)
                    #endif
                    HStack(spacing: 5) {
                        if showAgent { AgentIcon(agent: session.agent, size: 11) }
                        if let thread = session.thread { threadLine(thread) }
                        if let draft { draftLine(draft) }
                        if let d = session.updatedAt {
                            Text(d, format: .relative(presentation: .named))
                                .foregroundStyle(quietInk)
                                .fixedSize()
                                .layoutPriority(1)
                        }
                    }
                    .font(.footnote)
                    .lineLimit(1)
                }
            }
            .animation(Motion.quick, value: unread)
            Spacer(minLength: 4)
            ZStack { statusGlyph }
                .animation(Motion.quick, value: status)
        }
        .padding(.vertical, 3)
    }
    #endif

    /// The Team thread this conversation is one agent's part of: its title after a team glyph.
    @ViewBuilder private func threadLine(_ title: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "person.3.fill").imageScale(.small)
            Text(verbatim: title).lineLimit(1).truncationMode(.tail)
        }
        .foregroundStyle(quietInk)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("In thread \(title)"))
        if session.updatedAt != nil { Text(verbatim: "·").foregroundStyle(quietInk) }
    }

    /// "Draft: first line of it ·" before the date, as Messages does: the word and its weight say it, no colour;
    /// only the snippet truncates.
    @ViewBuilder private func draftLine(_ text: String) -> some View {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let snippet = Text(verbatim: String(first.trimmingCharacters(in: .whitespaces).prefix(120)))
            .fontWeight(.regular)
            .foregroundStyle(quietInk)
        Text("Draft: \(snippet)")
            .fontWeight(.semibold)
            .foregroundStyle(ink)
            .lineLimit(1)
            .truncationMode(.tail)
        if session.updatedAt != nil { Text(verbatim: "·").foregroundStyle(quietInk) }
    }

    private enum Status: Equatable { case none, needsYou, running, locked }

    private var status: Status {
        if session.pendingCount > 0 { return .needsYou }
        if session.running { return .running }
        return session.lockedBy != nil ? .locked : .none
    }

    /// The trailing glyph cross-fades in place (ZStack, so old and new overlap) instead of popping.
    @ViewBuilder private var statusGlyph: some View {
        #if os(macOS)
        switch status {
        case .needsYou:
            Image(systemName: "hand.raised.fill").font(.system(size: 10.5)).foregroundStyle(Theme.attention)
                .frame(width: 22, height: 22)
                .background(Theme.attention.opacity(0.15), in: Circle())
                .transition(Motion.pop)
        case .running:
            ActivitySpinner(size: 14, color: Theme.textSecondary)
                .transition(Motion.pop)
        case .locked:
            Image(systemName: "lock.fill").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
                .frame(width: 22, height: 22)
                .accessibilityLabel(Text("Running on your computer"))
                .transition(Motion.pop)
        case .none:
            EmptyView()
        }
        #else
        switch status {
        case .needsYou:
            Image(systemName: "hand.raised.fill").font(.caption).foregroundStyle(onAccent ? .white : Theme.attention)
                .frame(width: 26, height: 26)
                .background(onAccent ? Color.white.opacity(0.2) : Theme.attention.opacity(0.15), in: Circle())
                .transition(Motion.pop)
        case .running:
            ActivitySpinner(size: 16, color: onAccent ? .white.opacity(0.8) : Theme.textSecondary)
                .transition(Motion.pop)
        case .locked:
            Image(systemName: "lock.fill").font(.caption).foregroundStyle(onAccent ? .white.opacity(0.8) : Theme.textTertiary)
                .frame(width: 26, height: 26)
                .accessibilityLabel(Text("Running on your computer"))
                .transition(Motion.pop)
        case .none:
            EmptyView()
        }
        #endif
    }
}

#if os(macOS)
/// A row of the Mac's sidebar: a hover fill, and when selected a calm accent tint with a 3 × 16 pt accent bar on its
/// leading edge that glides between rows via `matchedGeometryEffect` (no white-on-accent inversion).
struct MacSidebarRow<Content: View>: View {
    let selected: Bool
    let selectionNS: Namespace.ID
    let action: () -> Void
    let content: Content
    @State private var hovering = false

    init(selected: Bool, selectionNS: Namespace.ID, action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.selected = selected
        self.selectionNS = selectionNS
        self.action = action
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
        Button(action: action) {
            content
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if selected {
                        shape.fill(Theme.macSelectedBg)
                            .matchedGeometryEffect(id: "sidebar.selection.bg", in: selectionNS)
                    } else if hovering {
                        shape.fill(Theme.macHoverBg)
                    }
                }
                .overlay(alignment: .leading) {
                    if selected {
                        Capsule().fill(Theme.accent)
                            .frame(width: 3, height: 16)
                            .padding(.leading, 1)
                            .matchedGeometryEffect(id: "sidebar.selection.bar", in: selectionNS)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.pressable(scale: 0.985))
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension View {
    /// A quiet card at the top of the Mac's sidebar (pairing, connection and agent problems).
    func macSidebarCard() -> some View {
        self
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).strokeBorder(Theme.macSunkenBorder, lineWidth: 1))
            .padding(.top, 8)
    }
}
#endif

#if os(iOS)
/// Search for the conversation list: in the navigation bar next to the Team tab (the tab bar owns the bottom edge),
/// otherwise minimized into the bottom toolbar.
private struct ChatsSearch: ViewModifier {
    @Binding var text: String
    let inTabBar: Bool

    func body(content: Content) -> some View {
        if inTabBar {
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search conversations")
        } else {
            content
                .searchable(text: $text, prompt: "Search conversations")
                .searchToolbarBehavior(.minimize)
        }
    }
}
#endif
