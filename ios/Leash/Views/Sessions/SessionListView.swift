import SwiftUI

struct SessionListView: View {
    @Environment(AppModel.self) var model
    @Binding var showSettings: Bool
    @Binding var showNew: Bool
    #if os(macOS)
    /// The conversation shown in the window's detail column (the Mac's sidebar selects; the iPhone's list pushes).
    @Binding var selection: String?
    /// Folders whose "Show All" was clicked: the sidebar opens them in place instead of pushing a list.
    @State var uncapped: Set<String> = []
    /// Active thread sessions are shown under Active Threads above; hide duplicates in folder groups by default.
    @AppStorage("showThreadSessionsInSidebar") var showThreadSessions = false
    /// Disclosure state for the Active Threads sidebar section.
    @State var activeThreadsExpanded = true
    /// The sidebar takes ↑ / ↓ once a row was clicked.
    @FocusState var sidebarFocused: Bool
    /// Glides the calm selection pill and leading accent bar smoothly from the previous row to the new one.
    @Namespace var selectionNS
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    #endif
    #if os(iOS)
    /// The Chats tab next to Team (RootView): compose and search move to the navigation bar, clear of the tab bar, and
    /// conversations of open Team threads live in Team unless Settings › Team says otherwise.
    @Binding var showRace: Bool
    var inTabBar = false
    @AppStorage("showThreadSessionsInChats") var showThreadSessions = false
    #endif
    @State var search = ""
    @State var showQuota = false
    /// The quota sheet zooms out of (and back into) the toolbar rings.
    @Namespace var quotaZoom
    @AppStorage("agentFilter") var filter = "all"
    /// Open folder sections (group ids). @State drives the disclosure animation; mirrored to defaults below.
    @State var expanded: Set<String> = []
    @State var expansionLoaded = false
    #if os(macOS)
    // folders are project directories on the Mac (merged across agents), so their ids differ from the phone's
    @AppStorage("expandedProjectFolders") var expandedRaw: String?
    #else
    @AppStorage("expandedFolders") var expandedRaw: String?
    #endif

    var multiAgent: Bool { model.agents.count > 1 }
    /// The agent the list is narrowed to; nil shows every agent (also when the saved one is no longer connected).
    var filterAgent: AgentInfo? { multiAgent ? model.agents.first(where: { $0.id == filter }) : nil }
    /// Every agent's conversations are listed, so each row and folder says whose it is.
    var showsAllAgents: Bool { multiAgent && filterAgent == nil }

    var filtered: [SessionSummary] {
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

    var needsYou: [SessionSummary] { filtered.filter { $0.pendingCount > 0 } }
    /// Sessions currently running a turn (not blocked on an approval), promoted above the project folders.
    var activeSessions: [SessionSummary] { filtered.filter { $0.pendingCount == 0 && $0.running } }

    #if os(macOS)
    /// The one "General" folder: every agent's home directory.
    static let generalFolder = "leash.general"

    /// A project directory as a folder id, whichever agent works in it; agents' home directories share "General".
    /// Normalizes via `shortPath` so the same home-relative project (e.g. `~/workspace/Leash`) merges across local
    /// macOS and remote Linux agents whose absolute home prefixes differ.
    func folderKey(_ s: SessionSummary) -> String {
        if model.folderTitle(s.cwd, agent: s.agent).isGeneral { return Self.generalFolder }
        let p = model.shortPath(s.cwd, agent: s.agent)
        return p.count > 1 && p.hasSuffix("/") ? String(p.dropLast()) : p
    }
    #endif

    /// Sections keyed by agent + folder ("General" = the agent's home directory); on the Mac by folder alone, its
    /// rows newest first across agents (each row shows its agent's mark).
    var grouped: [FolderGroup] { groups(of: filtered) }

    func groups(of list: [SessionSummary]) -> [FolderGroup] {
        var order: [String] = []
        var map: [String: [SessionSummary]] = [:]
        #if os(macOS)
        for s in list where s.pendingCount == 0 && !s.running {
            let k = folderKey(s)
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(s)
        }
        #else
        for s in list where s.pendingCount == 0 && !s.running {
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
    var searching: Bool { !search.isEmpty }
    func isExpanded(_ id: String) -> Bool { searching || model.bypassTailnetForTesting || expanded.contains(id) }

    #if os(iOS)
    func expansion(_ id: String) -> Binding<Bool> {
        Binding(get: { isExpanded(id) }, set: { open in
            guard !searching else { return }
            Haptics.selection()
            withAnimation(Motion.disclose) { if open { expanded.insert(id) } else { expanded.remove(id) } }
        })
    }
    #endif

    func setExpanded(_ ids: Set<String>) {
        withAnimation(Motion.disclose) { expanded = ids }
    }

    /// First launch: only the folder with the newest conversation starts open.
    func loadExpansion() {
        guard !expansionLoaded else { return }
        if let raw = expandedRaw {
            expanded = Set(raw.split(separator: "\n").map(String.init))
        } else if let first = grouped.first?.id {
            expanded = [first]
        } else { return }
        expansionLoaded = true
    }

    /// Big folders show their newest few inline and the rest behind "Show All" (Mail / Notes); running ones always show.
    func visibleItems(_ g: FolderGroup) -> (shown: [SessionSummary], hidden: Int) {
        let cap = 5
        if searching || g.items.count <= cap + 2 { return (g.items, 0) }
        #if os(macOS)
        if uncapped.contains(g.id) { return (g.items, 0) }
        #endif
        let shown = Array(g.items.prefix(cap)) + g.items.dropFirst(cap).filter(\.running)
        return (shown, g.items.count - shown.count)
    }

    /// The Mac's sidebar selects a conversation for the detail column; the iPhone's list pushes it.
    @ViewBuilder var list: some View {
        #if os(macOS)
        macSidebar
        #else
        List { sections }
        #endif
    }

    #if os(iOS)
    @ViewBuilder var sections: some View {
            // Single pass over sessions per render (previously filtered & grouped once per folder header: O(F × S)).
            let all = filtered
            let needs = all.filter { $0.pendingCount > 0 }
            let active = all.filter { $0.pendingCount == 0 && $0.running }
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
                    ForEach(needs) { s in row(s, showFolder: true) }
                } header: {
                    HStack(spacing: 6) {
                        Label("Needs you", systemImage: "hand.raised.fill")
                            .font(.subheadline.weight(.semibold)).textCase(nil)
                            .foregroundStyle(Theme.attention)
                        Spacer(minLength: 6)
                        Text(needs.count, format: .number)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            if !active.isEmpty {
                Section {
                    ForEach(active) { s in row(s, showFolder: true) }
                } header: {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.running).frame(width: 7, height: 7)
                        Text("Working")
                            .font(.subheadline.weight(.semibold)).textCase(nil)
                            .foregroundStyle(Theme.running)
                        Spacer(minLength: 6)
                        Text(active.count, format: .number)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                    }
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


    #if os(macOS)
    init(
        showSettings: Binding<Bool>,
        showNew: Binding<Bool>,
        selection: Binding<String?>
    ) {
        self._showSettings = showSettings
        self._showNew = showNew
        self._selection = selection
    }
    #else
    init(
        showSettings: Binding<Bool>,
        showNew: Binding<Bool>,
        showRace: Binding<Bool> = .constant(false),
        inTabBar: Bool = false
    ) {
        self._showSettings = showSettings
        self._showNew = showNew
        self._showRace = showRace
        self.inTabBar = inTabBar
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
        .onChange(of: expanded) { _, ids in if expansionLoaded && !model.bypassTailnetForTesting { expandedRaw = ids.sorted().joined(separator: "\n") } }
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
                if multiAgent && model.agentReady {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Haptics.selection()
                            showRace = true
                        } label: {
                            Image(systemName: "flag.checkered")
                        }
                        .accessibilityLabel("Parallel Race")
                    }
                }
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


    var firstUseEmpty: some View {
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
    func folderHeader(_ group: FolderGroup, allIDs ids: Set<String>) -> some View {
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

    func row(_ s: SessionSummary, showFolder: Bool = false) -> some View {
        let unread = model.isUnread(s)
        let folder: String? = {
            guard showFolder else { return nil }
            let t = model.folderTitle(s.cwd, agent: s.agent)
            return t.isGeneral ? nil : t.title
        }()
        return NavigationLink(value: s.id) {
            SessionRow(session: s, showAgent: showsAllAgents, draft: model.drafts[s.id], unread: unread, folderLabel: folder)
                .equatable()
        }
        .accessibilityIdentifier("session-row-\(s.id)")
        .listRowBackground(Theme.bgRaised)
        .readStateActions(s.id, unread: unread)
    }
    #endif

    var downAgents: [AgentInfo] {
        if model.agents.isEmpty {
            return model.agentState == "ready" ? [] : [AgentInfo(id: "agy", label: "Antigravity", state: model.agentState, error: model.agentError, home: nil, name: nil, imageInput: false)]
        }
        return model.agents.filter { !$0.isReady }
    }

    #if os(iOS)
    @ViewBuilder var statusCard: some View {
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
