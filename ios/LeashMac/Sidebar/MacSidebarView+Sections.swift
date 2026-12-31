import SwiftUI

extension MacSidebarView {
    // MARK: what is listed

    var outline: MacSidebarOutline {
        let hiddenThreads: Set<String> = (!searching && !showThreadSessions) ? team.board.activeSessionIds : []
        let selection = navigation.selection
        return MacSidebarOutline(
            sessions: model.sessions, query: search, agent: filterAgent?.id, open: expanded, uncapped: uncapped,
            isHidden: { s in
                s.hiddenInConversationList(hiddenThreadSids: hiddenThreads, searching: searching,
                                           showThreadSessions: showThreadSessions, selection: selection)
            },
            folder: { s in
                if let ws = s.workspace {
                    let cleanRoot = ws.root.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
                    let title = s.folderName.isEmpty ? ws.root : s.folderName
                    return .init(id: "peer:\(ws.peerId):\(cleanRoot)", title: title)
                }
                let name = model.folderTitle(s.cwd, agent: s.agent)
                // one "General": every agent's home directory
                if name.isGeneral { return .init(id: "leash.general", title: name.title, isGeneral: true) }
                let path = model.shortPath(s.cwd, agent: s.agent)
                return .init(id: path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path, title: name.title)
            }
        )
    }

    /// The projects under way; those that a search finds by their name or a task's.
    var shownProjects: [Project] {
        let q = search.trimmed
        guard !q.isEmpty else { return projects.projects }
        return projects.projects.filter { p in
            p.name.localizedCaseInsensitiveContains(q) || p.tasks.contains { $0.title.localizedCaseInsensitiveContains(q) }
        }
    }

    // MARK: sections

    @ViewBuilder var pages: some View {
        let selection = navigation.selection
        MacSidebarRow(title: Text("Home"), selected: selection == nil, selectionNS: selectionNS, action: { select(nil) }) {
            MacSidebarSymbol(name: "house")
        }
        .id(MacSidebarOutline.Row.home)
        MacSidebarRow(title: Text("Team"), selected: MacNavigation.isTeam(selection), selectionNS: selectionNS,
                      action: { select(MacNavigation.teamTag) }) {
            MacSidebarSymbol(name: "person.2")
        } trailing: {
            if team.board.needsYouCount > 0 {
                MacProjectWaitingCount(count: team.board.needsYouCount).transition(Motion.pop)
            }
        }
        .id(MacSidebarOutline.Row.team)
        MacSidebarRow(title: Text("Usage"), selected: MacNavigation.isUsage(selection), selectionNS: selectionNS,
                      action: { select(MacNavigation.usageTag) }) {
            MacSidebarSymbol(name: "chart.bar")
        }
        .id(MacSidebarOutline.Row.usage)
    }

    @ViewBuilder func threadsSection(_ threads: [TeamThread]) -> some View {
        if !threads.isEmpty {
            MacSidebarLabel(title: "Active Threads", count: threads.count) {
                Button { withAnimation(Motion.disclose) { threadsOpen.toggle() } } label: {
                    MacSidebarChevron(open: threadsOpen)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, -6)
                .accessibilityLabel(threadsOpen ? Text("Collapse") : Text("Expand"))
            }
            if threadsOpen {
                ForEach(threads) { t in
                    let tag = MacNavigation.threadTag(t.id)
                    MacSidebarThreadRow(thread: t, board: team.board, selected: navigation.selection == tag, showsDetails: showsDetails,
                                        selectionNS: selectionNS) { select(tag) }
                        .id(MacSidebarOutline.Row.thread(t.id))
                }
            }
        }
    }

    func projectsSection(_ shown: [Project]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MacSidebarProjectsRow(
                open: projectsOpen && !shown.isEmpty,
                onToggle: shown.isEmpty || searching ? nil : { withAnimation(Motion.disclose) { projectsExpanded.toggle() } },
                waiting: projects.waitingCount,
                canCreate: projects.canCreate,
                selected: MacNavigation.isProjects(navigation.selection),
                selectionNS: selectionNS,
                onSelect: { select(MacNavigation.projectsTag) },
                onNew: { navigation.projects.sheet = .newProject }
            )
            .id(MacSidebarOutline.Row.projects)
            MacSidebarChildren(open: projectsOpen && !shown.isEmpty, count: shown.count, label: Text("Projects"),
                               marked: shown.firstIndex { navigation.selection == MacNavigation.projectTag($0.id) }
                                   .map { ($0, .project(shown[$0].id)) }) {
                ForEach(shown) { p in
                    let tag = MacNavigation.projectTag(p.id)
                    MacSidebarProjectRow(project: p, waiting: projects.waiting(in: p).count, selected: navigation.selection == tag,
                                         selectionNS: selectionNS) { select(tag) }
                        .contextMenu { MacProjectMenuItems(project: p, state: navigation.projects) }
                }
            }
        }
        .padding(.top, MacSidebarMetrics.sectionGap)
    }

    @ViewBuilder func foldersSection(_ outline: MacSidebarOutline, panes: Panes) -> some View {
        if !outline.folders.isEmpty || outline.filterIsEmpty {
            MacSidebarLabel(title: "Conversations") {
                if model.agents.count > 1 {
                    MacSidebarAgentFilter(agents: model.agents, active: filterAgent?.id) { id in
                        withAnimation(Motion.layout) { filter = id ?? "all" }
                    }
                }
            }
        }
        ForEach(outline.folders) { folder in
            VStack(alignment: .leading, spacing: 0) {
                folderRow(folder, all: outline.folders)
                MacSidebarChildren(open: folder.isOpen, count: folder.shown.count + (folder.hidden > 0 ? 1 : 0),
                                   label: Text("Conversations in \(folder.title)"),
                                   marked: folder.shown.firstIndex { panes.isSelected($0.id) }
                                       .map { ($0, .conversation(folder: folder.id, id: folder.shown[$0].id)) }) {
                    ForEach(folder.shown) { conversationRow($0, panes: panes) }
                    if folder.hidden > 0 {
                        MacSidebarShowMoreRow(total: folder.items.count) {
                            withAnimation(Motion.disclose) { _ = uncapped.insert(folder.id) }
                        }
                    }
                }
            }
        }
        if outline.filterIsEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("No conversations for this filter")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                Button("Show All Agents") { withAnimation(Motion.layout) { filter = "all" } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.leading, MacSidebarMetrics.rowInset)
            .padding(.vertical, 8)
        }
    }

    // MARK: rows

    /// Which conversation each half of a split window shows.
    struct Panes {
        var focused: String?
        var other: String?
        func isSelected(_ id: String) -> Bool { focused == id }
    }

    var panes: Panes {
        guard navigation.isSplitActive else { return Panes(focused: navigation.selection) }
        let split = splitSessionId
        return navigation.focusedPane == .split
            ? Panes(focused: split, other: navigation.selection)
            : Panes(focused: navigation.selection, other: split)
    }

    private var splitSessionId: String? {
        guard navigation.isSplitActive, let primary = navigation.selection else { return nil }
        if let id = navigation.splitSessionId, id != primary, model.sessions.contains(where: { $0.id == id }) { return id }
        let others = model.sessions.filter { $0.id != primary }
        return (others.first(where: \.running) ?? others.first)?.id
    }

    /// `listed`: over the folders, among the conversations that wait or work.
    func conversationRow(_ s: SessionSummary, panes: Panes, listed: Bool = false) -> some View {
        let unread = model.isUnread(s)
        return MacConversationRow(
            session: s,
            level: listed ? 0 : 1,
            folder: listed ? model.folderTitle(s.cwd, agent: s.agent).title : nil,
            draft: model.drafts[s.id]?.isEmpty == false,
            unread: unread,
            selected: panes.isSelected(s.id),
            inOtherPane: panes.other == s.id,
            showsDetails: showsDetails,
            selectionNS: selectionNS,
            onSelect: {
                navigation.openConversation(s.id, fallbackSplitId: splitSessionId)
                sidebarFocused = true
            },
            onOpenInSplit: { navigation.openSplitView(sessionId: s.id) },
            onToggleUnread: { withAnimation(Motion.quick) { model.setUnread(s.id, !unread) } }
        )
    }

    private func folderRow(_ folder: MacSidebarOutline.Folder, all: [MacSidebarOutline.Folder]) -> some View {
        let peerOnline = folder.workspace.map { ws in model.workspacePeers.contains { $0.peerId == ws.peerId && $0.online } } ?? true
        let canCreate = model.isReady(folder.agent) && creatingIn == nil && peerOnline
        return MacSidebarFolderRow(
            folder: folder,
            peerOnline: peerOnline,
            unread: folder.items.contains { model.isUnread($0) },
            creating: creatingIn == folder.id,
            canCreate: canCreate,
            selectionNS: selectionNS,
            onToggle: {
                guard !searching else { return }
                withAnimation(Motion.disclose) {
                    if expanded.contains(folder.id) { expanded.remove(folder.id) } else { expanded.insert(folder.id) }
                }
            },
            onNew: { newConversation(in: folder) }
        )
        .contextMenu {
            if canCreate {
                Button("New Conversation in \(folder.title)", systemImage: "square.and.pencil") { newConversation(in: folder) }
                Divider()
            }
            if !searching {
                Button("Collapse All", systemImage: "rectangle.compress.vertical") {
                    withAnimation(Motion.disclose) { expanded.subtract(all.map(\.id)) }
                }
                .disabled(!all.contains(where: \.isOpen))
                Button("Expand All", systemImage: "rectangle.expand.vertical") {
                    withAnimation(Motion.disclose) { expanded.formUnion(all.map(\.id)) }
                }
                .disabled(all.allSatisfy(\.isOpen))
            }
        }
    }

    // MARK: what is wrong

    private var downAgents: [AgentInfo] {
        if model.agents.isEmpty {
            return model.agentState == "ready" ? [] : [AgentInfo(id: "agy", label: "Antigravity", state: model.agentState, error: model.agentError, home: nil, name: nil, imageInput: false)]
        }
        return model.agents.filter { !$0.isReady }
    }

    @ViewBuilder var statusCard: some View {
        if !model.isConfigured {
            card {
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
            }
        } else if case .failed(let message) = model.connection {
            card {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.danger)
            }
        } else if model.isConnected && !downAgents.isEmpty {
            card {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(downAgents) { downAgent($0) }
                }
            }
        }
    }

    private func card(@ViewBuilder content: () -> some View) -> some View {
        content()
            .padding(MacSidebarMetrics.rowInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.macHoverBg, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .padding(.top, 8)
    }

    private func downAgent(_ a: AgentInfo) -> some View {
        HStack(spacing: MacSidebarMetrics.iconGap) {
            Group {
                if a.state == "starting" { ActivitySpinner(size: 13) } else { AgentIcon(agent: a.id, size: 14.5) }
            }
            .frame(width: MacSidebarMetrics.iconColumn)
            VStack(alignment: .leading, spacing: 1) {
                Text(a.state == "starting" ? "Starting \(a.label)…" : "\(a.label) offline")
                    .font(.system(size: 12, weight: .medium))
                if let e = a.error {
                    Text(verbatim: e.text).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            if a.state == "down" {
                Button("Restart") { model.restartAgent(a.id) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
    }

    // MARK: footer

    var footer: some View {
        MacSidebarFooter(status: footerStatus, statusColor: model.statusColor, help: model.statusText,
                         path: model.isConnected ? model.linkPath : nil, latencyMs: model.isConnected ? model.linkLatencyMs : nil) { openSettings() }
    }

    private var footerStatus: String {
        if !model.isConfigured { return String(localized: "未配对") }
        if !model.isConnected { return model.statusText }
        let ready = model.agents.filter(\.isReady).count
        if ready == 1 { return String(localized: "1 agent ready") }
        if ready > 1 { return String(localized: "\(ready) agents ready") }
        return String(localized: "已连接")
    }

    // MARK: actions

    func select(_ tag: String?) {
        navigation.select(tag)
        sidebarFocused = true
    }

    private func newConversation(in folder: MacSidebarOutline.Folder) {
        guard creatingIn == nil else { return }
        creatingIn = folder.id
        Task {
            defer { creatingIn = nil }
            do {
                let id = try await model.newSession(cwd: folder.path, agent: folder.agent, workspace: folder.workspace)
                navigation.openConversation(id, fallbackSplitId: splitSessionId)
                MacToastCenter.shared.show(String(localized: "New chat in \(folder.title)"), systemImage: "sparkles")
            } catch {
                MacToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
            }
        }
    }

    func loadExpansion(firstFolder: String?) {
        guard !expansionLoaded else { return }
        if let raw = expandedRaw {
            expanded = Set(raw.split(separator: "\n").map(String.init))
            expansionLoaded = true
        } else if let firstFolder {
            expanded = [firstFolder]
            expansionLoaded = true
        }
    }

    func walk(_ step: Int, outline: MacSidebarOutline, threads: [TeamThread], projects: [Project]) {
        let rows = outline.rows(threads: threadsOpen ? threads.map(\.id) : [], projects: projectsOpen ? projects.map(\.id) : [])
        guard let next = MacSidebarOutline.neighbour(of: navigation.selection, step: step, in: rows) else { return }
        navigation.select(next.tag)
        walkedTo = next
    }
}
