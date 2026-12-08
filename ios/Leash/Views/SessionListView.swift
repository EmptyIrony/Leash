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
    /// Disclosure state for the Active Threads sidebar section (kept directly in List's owner to avoid NSOutlineView layout glitches).
    @State private var activeThreadsExpanded = true
    #endif
    @State private var search = ""
    @State private var showQuota = false
    /// The quota sheet zooms out of (and back into) the toolbar rings.
    @Namespace private var quotaZoom
    @AppStorage("agentFilter") private var filter = "all"
    /// Open folder sections (group ids). @State drives the disclosure animation; mirrored to defaults below.
    @State private var expanded: Set<String> = []
    @State private var expansionLoaded = false
    @AppStorage("expandedFolders") private var expandedRaw: String?

    private var multiAgent: Bool { model.agents.count > 1 }
    /// The agent the list is narrowed to; nil shows every agent (also when the saved one is no longer connected).
    private var filterAgent: AgentInfo? { multiAgent ? model.agents.first(where: { $0.id == filter }) : nil }
    /// Every agent's conversations are listed, so each row and folder says whose it is.
    private var showsAllAgents: Bool { multiAgent && filterAgent == nil }

    private var filtered: [SessionSummary] {
        #if os(macOS)
        let hiddenThreadSids: Set<String> = (!searching && !showThreadSessions) ? TeamModel.shared.board.activeSessionIds : []
        #endif
        return model.sessions.filter { s in
            #if os(macOS)
            if hiddenThreadSids.contains(s.id) && s.id != selection && s.pendingCount == 0 { return false }
            #endif
            return (filterAgent == nil || s.agent == filterAgent?.id) &&
            (search.isEmpty || s.displayTitle.localizedCaseInsensitiveContains(search) || s.cwd.localizedCaseInsensitiveContains(search))
        }
    }

    private var needsYou: [SessionSummary] { filtered.filter { $0.pendingCount > 0 } }

    /// Sections keyed by agent + folder ("General" = the agent's home directory).
    private var grouped: [FolderGroup] {
        var order: [String] = []
        var map: [String: [SessionSummary]] = [:]
        for s in filtered where s.pendingCount == 0 {
            let k = s.agent + "|" + s.cwd
            if map[k] == nil { order.append(k) }
            map[k, default: []].append(s)
        }
        return order.compactMap { k in
            guard let items = map[k], let first = items.first else { return nil }
            return FolderGroup(id: k, agent: first.agent, folder: first.cwd, items: items)
        }
    }

    // MARK: Collapsing (Notes / Files style: native sidebar disclosure)

    /// Search looks through every folder, so it shows them all open without touching what the user chose.
    private var searching: Bool { !search.isEmpty }
    private func isExpanded(_ id: String) -> Bool { searching || expanded.contains(id) }

    private func expansion(_ id: String) -> Binding<Bool> {
        Binding(get: { isExpanded(id) }, set: { open in
            guard !searching else { return }
            #if os(macOS)
            // NSOutlineView animates Section(isExpanded:) natively; layering a SwiftUI spring causes rows to overlap.
            if open { expanded.insert(id) } else { expanded.remove(id) }
            #else
            withAnimation(Motion.disclose) { if open { expanded.insert(id) } else { expanded.remove(id) } }
            #endif
        })
    }

    private func setExpanded(_ ids: Set<String>) {
        #if os(macOS)
        expanded = ids
        #else
        withAnimation(Motion.disclose) { expanded = ids }
        #endif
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
        List(selection: $selection) { sections }
            // Prevent SwiftUI spring transactions (e.g. teamBoard / sessions updates) from triggering NSOutlineView
            // animated batch diffs that leave evicted rows overlapping incoming rows at the same index.
            .transaction { t in
                t.disablesAnimations = true
                t.animation = nil
            }
        #else
        List { sections }
        #endif
    }

    @ViewBuilder private var sections: some View {
            #if os(macOS)
            // who is doing what across the agents, above their conversations (LeashMac/TeamView.swift)
            TeamSidebarSection()
            let openThreads = TeamModel.shared.board.open
            if !openThreads.isEmpty {
                Section(isExpanded: $activeThreadsExpanded) {
                    ForEach(openThreads) { t in
                        SidebarThreadRow(thread: t, board: TeamModel.shared.board)
                            .tag(MacNavigation.threadTag(t.id))
                    }
                } header: {
                    HStack(spacing: 6) {
                        Label("Active Threads", systemImage: "arrow.triangle.branch")
                            .sectionLabelStyle()
                            .lineLimit(1)
                        Spacer()
                        Text("\(openThreads.count)")
                            .font(.caption).monospacedDigit()
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            #endif
            #if os(iOS)
            // the Mac filters from the sidebar's toolbar (agentFilterMenu): agent names don't fit as segments there
            if multiAgent {
                Section {
                    Picker("Agent", selection: $filter) {
                        Text("All").tag("all")
                        ForEach(model.agents) { a in Text(verbatim: a.label).tag(a.id) }
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }
            #endif
            statusCard
            if !needsYou.isEmpty {
                Section {
                    ForEach(needsYou) { s in row(s) }
                } header: {
                    Label("Needs you", systemImage: "hand.raised.fill")
                        .font(.subheadline.weight(.semibold)).textCase(nil)
                        .foregroundStyle(Theme.attention)
                }
            }
            ForEach(grouped) { group in
                Section(isExpanded: expansion(group.id)) {
                    let v = visibleItems(group)
                    ForEach(v.shown) { s in row(s) }
                    if v.hidden > 0 {
                        #if os(macOS)
                        Button { _ = uncapped.insert(group.id) } label: {
                            Text("Show All (\(group.items.count))").foregroundStyle(Theme.accent)
                        }
                        .buttonStyle(.plain)
                        #else
                        NavigationLink(value: FolderRoute(agent: group.agent, folder: group.folder)) {
                            Text("Show All (\(group.items.count))").foregroundStyle(Theme.accent)
                        }
                        .listRowBackground(Theme.bgRaised)
                        #endif
                    }
                } header: {
                    folderHeader(group)
                }
            }
            // an agent picked in the filter has none (the overlay would sit on the picker)
            if !searching && filtered.isEmpty && !model.sessions.isEmpty && !model.sessionsLoading {
                Section { firstUseEmpty }
                    .listRowBackground(Color.clear)
            }
    }

    var body: some View {
        list
        .listStyle(.sidebar)
        .onAppear {
            loadExpansion()
            UserDefaults.standard.removeObject(forKey: "collapsedFolders")
        }
        .onChange(of: grouped.first?.id) { loadExpansion() }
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
                .sheetDetents([.medium, .large])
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
        .searchable(text: $search, prompt: "Search conversations")
        .searchToolbarBehavior(.minimize)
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
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                Button { showNew = true } label: { Image(systemName: "square.and.pencil") }
                    .disabled(!model.agentReady)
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

    /// How the link to the bridge is doing. Nothing to click: Settings is in the app menu (⌘,), and a failure also
    /// shows as a card at the top of the list.
    private var connectionRow: some View {
        HStack(spacing: 8) {
            Circle().fill(model.statusColor).frame(width: 8, height: 8)
            Text(model.statusText).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Connection: \(model.statusText)"))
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

    /// The sidebar list draws the disclosure chevron and makes the header toggle. Collapsed, the header shows how
    /// many conversations it holds and whether one is working. Long-press for Collapse All / Expand All.
    private func folderHeader(_ group: FolderGroup) -> some View {
        let (title, isGeneral) = model.folderTitle(group.folder, agent: group.agent)
        let open = isExpanded(group.id)
        let runningCount = group.items.filter(\.running).count
        let unreadCount = group.items.filter { model.isUnread($0) }.count
        let ids = Set(grouped.map(\.id))
        return HStack(spacing: 6) {
            #if os(macOS)
            // a Mac sidebar row leads with one glyph; the agent's fixed-colour mark follows the title
            Label(title, systemImage: isGeneral ? "tray" : "folder")
                .sectionLabelStyle()
                .lineLimit(1)
            if showsAllAgents { AgentIcon(agent: group.agent, size: 11) }
            #else
            if showsAllAgents { AgentIcon(agent: group.agent, size: 13) }
            Label(title, systemImage: isGeneral ? "tray" : "folder")
                .sectionLabelStyle()
            #endif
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
        #if os(macOS)
        return SessionRow(session: s, showAgent: showsAllAgents, draft: model.drafts[s.id], unread: unread)
            .tag(s.id)
            .readStateActions(s.id, unread: unread)
        #else
        return NavigationLink(value: s.id) {
            SessionRow(session: s, showAgent: showsAllAgents, draft: model.drafts[s.id], unread: unread)
        }
        .listRowBackground(Theme.bgRaised)
        .readStateActions(s.id, unread: unread)
        #endif
    }

    private var downAgents: [AgentInfo] {
        if model.agents.isEmpty {
            return model.agentState == "ready" ? [] : [AgentInfo(id: "agy", label: "Antigravity", state: model.agentState, error: model.agentError, home: nil, name: nil, imageInput: false)]
        }
        return model.agents.filter { !$0.isReady }
    }

    @ViewBuilder private var statusCard: some View {
        if !model.isConfigured {
            Section {
                #if os(macOS)
                Button { showSettings = true } label: { Label("Pair with the bridge", systemImage: "link") }
                #else
                Button { showSettings = true } label: { Label("Pair with the bridge", systemImage: "qrcode.viewfinder") }
                #endif
            } footer: {
                #if os(macOS)
                Text("Start the bridge, then paste its pairing link in Settings.")
                #else
                Text("Start the bridge, then scan its QR code.")
                #endif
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
    let id: String          // agent + "|" + cwd
    let agent: String
    let folder: String
    let items: [SessionSummary]
}

struct SessionRow: View {
    let session: SessionSummary
    var showAgent = false
    /// Text left unsent in the composer (AppModel.drafts).
    var draft: String?
    /// A turn ended here since it was last opened (AppModel.isUnread).
    var unread = false
    /// The row sits on the accent fill of a selected sidebar row (the Mac): ink turns white, as the system's rows do.
    @Environment(\.backgroundProminence) private var prominence
    private var onAccent: Bool { prominence == .increased }
    #if os(macOS)
    // the system's label levels follow the selection, an inactive window and the user's accent on their own; only
    // the fixed-colour pieces below need `onAccent`
    private var ink: HierarchicalShapeStyle { .primary }
    private var quietInk: HierarchicalShapeStyle { .secondary }
    #else
    private var ink: Color { Theme.textPrimary }
    private var quietInk: Color { Theme.textSecondary }
    #endif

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
    }
}
