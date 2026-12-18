#if os(macOS)
import SwiftUI

extension SessionListView {
    /// Which agent's conversations the sidebar lists, as Mail's filter button: in the toolbar it stays in view while
    /// the list scrolls, and it fills in while it hides some of them (the choice is remembered across launches).
    var agentFilterMenu: some View {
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
    var connectionRow: some View {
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
    enum SidebarScrollID: Hashable {
        case team
        case thread(String)
        case needsYou(String)
        case active(String)
        case folder(String, String)
    }

    var selectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.14) : .snappy(duration: 0.24, extraBounce: 0.04)
    }

    /// The Mac's sidebar is drawn here rather than by a sidebar List: a selected row takes a calm tint with an accent
    /// bar instead of the solid accent, read rows keep no empty unread gutter, and rows never overlap while the
    /// outline view animates its batch updates. Uses an eager `VStack` (folders are capped at 5 rows each) so SwiftUI
    /// never freezes stale recycled rows when sessions move between `Working` and their project folders, and glides
    /// the selection highlight smoothly with `matchedGeometryEffect`. ↑ / ↓ move selection once the list has focus.
    var macSidebar: some View {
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

    @ViewBuilder var macSidebarRows: some View {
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

    func select(_ id: String) {
        selection = id
        sidebarFocused = true
    }

    func macRow(_ s: SessionSummary, scrollID: SidebarScrollID, showFolder: Bool = false) -> some View {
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
    func macSectionHeader(title: Text, systemImage: String, count: Int, open: Bool, toggle: @escaping () -> Void) -> some View {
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
    func macFolderHeader(_ group: FolderGroup, allIDs ids: Set<String>) -> some View {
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
    var macSelectableItems: [(tag: String, scrollID: SidebarScrollID)] {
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

    func moveSelection(_ step: Int, proxy: ScrollViewProxy) {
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
    @ViewBuilder var macStatusCard: some View {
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
                            if let e = a.error { Text(verbatim: e.text).font(Theme.MacFont.sidebarMeta).foregroundStyle(Theme.textSecondary).lineLimit(3) }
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
}
#endif
