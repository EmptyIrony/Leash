import SwiftUI

extension MacSidebarView {
    // MARK: - Compact Liquid Glass Navigation Bar (Home / Team)

    func workspaceBentoDeck(_ board: TeamBoard) -> some View {
        let isHome = navigation.selection == nil
        let isTeam = MacNavigation.isTeam(navigation.selection)
        let isUsage = MacNavigation.isUsage(navigation.selection)
        let teamAlerts = board.needsYouCount

        return GlassEffectContainer(spacing: 5) {
            VStack(spacing: 5) {
                projectsPill
                HStack(spacing: 5) {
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

                    navPill(
                        title: "Usage",
                        symbol: "chart.bar.xaxis",
                        tint: Theme.success,
                        selected: isUsage,
                        badge: nil
                    ) {
                        navigation.openUsage()
                    }
                }
            }
        }
    }

    func navPill(
        title: LocalizedStringKey,
        symbol: String,
        tint: Color,
        selected: Bool,
        badge: Int?,
        height: CGFloat = 32,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(selected ? tint : Theme.textSecondary)
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let badge, badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4.5).padding(.vertical, 1)
                        .background(Theme.attention, in: .capsule)
                }
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(selected ? tint.opacity(0.18) : .clear).interactive(), in: .capsule)
    }

    // MARK: - Interactive Agent Filter Strip

    @ViewBuilder var agentFilterStrip: some View {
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

    func filterPill(id: String, label: String, color: Color, ready: Bool, fillWidth: Bool) -> some View {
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

    static func shortAgentName(_ a: AgentInfo) -> String {
        if a.id == "claude" { return "Claude" }
        if a.id == "codex" { return "Codex" }
        if a.id == "agy" { return "Agy" }
        return a.label
    }

    // MARK: - Conversation Row

    private var resolvedSplitSessionId: String? {
        guard navigation.isSplitActive, let primary = navigation.selection else { return nil }
        if let id = navigation.splitSessionId, id != primary, model.sessions.contains(where: { $0.id == id }) {
            return id
        }
        let others = model.sessions.filter { $0.id != primary }
        return (others.first(where: \.running) ?? others.first)?.id
    }

    func conversationRow(_ s: SessionSummary, scrollID: ScrollID, showFolder: Bool = false, nested: Bool = false) -> some View {
        let unread = model.isUnread(s)
        let splitId = resolvedSplitSessionId
        let selected: Bool = if navigation.isSplitActive && navigation.focusedPane == .split {
            splitId == s.id
        } else {
            navigation.selection == s.id
        }
        let inOtherPane = navigation.isSplitActive && !selected && (s.id == navigation.selection || s.id == splitId)
        let folder = showFolder ? model.folderTitle(s.cwd, agent: s.agent).title : nil
        return MacConversationRow(
            session: s,
            showAgent: showsAllAgents,
            nested: nested,
            draft: model.drafts[s.id],
            unread: unread,
            selected: selected,
            inOtherPane: inOtherPane,
            folderLabel: folder,
            selectionNS: selectionNS,
            onSelect: { selectConversation(s.id) },
            onOpenInSplit: { navigation.openSplitView(sessionId: s.id) },
            onToggleUnread: { withAnimation(Motion.quick) { model.setUnread(s.id, !unread) } }
        )
        .id(scrollID)
    }

    func priorityHeader(title: LocalizedStringKey, count: Int, tint: Color, symbol: String) -> some View {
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

    var footerStatusLabel: String {
        if !model.isConfigured { return String(localized: "未配对") }
        if !model.isConnected { return model.statusText }
        let readyCount = model.agents.filter(\.isReady).count
        if readyCount == 1 { return String(localized: "1 agent ready") }
        if readyCount > 1 { return String(localized: "\(readyCount) agents ready") }
        return String(localized: "已连接")
    }

    var sidebarFooter: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                Button { openSettings() } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(model.statusColor)
                            .frame(width: 7, height: 7)
                            .shadow(color: model.statusColor.opacity(0.55), radius: 3)
                        if model.isConnected, model.linkPathBadgeText != nil {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 0) {
                                    LinkPathBadgeText(path: model.linkPath, latencyMs: model.linkLatencyMs)
                                    Text(verbatim: " · ").foregroundStyle(Theme.textSecondary)
                                    Text(verbatim: footerStatusLabel).foregroundStyle(Theme.textSecondary)
                                }
                                .font(Theme.MacFont.sidebarFooter)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                                LinkPathBadgeText(path: model.linkPath, latencyMs: model.linkLatencyMs)
                                    .font(Theme.MacFont.sidebarFooter)
                            }
                        } else {
                            Text(verbatim: footerStatusLabel)
                                .font(Theme.MacFont.sidebarFooter)
                                .foregroundStyle(Theme.textSecondary)
                                .lineLimit(1)
                        }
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

    func sectionHeader(title: Text, systemImage: String, count: Int, open: Bool, toggle: @escaping () -> Void) -> some View {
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

    var downAgents: [AgentInfo] {
        if model.agents.isEmpty {
            return model.agentState == "ready" ? [] : [AgentInfo(id: "agy", label: "Antigravity", state: model.agentState, error: model.agentError, home: nil, name: nil, imageInput: false)]
        }
        return model.agents.filter { !$0.isReady }
    }

    @ViewBuilder var statusCard: some View {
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
                            if let e = a.error { Text(verbatim: e.text).font(.system(size: 10.5)).foregroundStyle(Theme.textSecondary).lineLimit(2) }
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

    func select(_ id: String) {
        navigation.select(id)
        sidebarFocused = true
    }

    func selectConversation(_ id: String) {
        navigation.openConversation(id, fallbackSplitId: resolvedSplitSessionId)
        sidebarFocused = true
    }

    func quickNewInFolder(_ group: FolderGroup) {
        guard quickCreatingFolder == nil else { return }
        quickCreatingFolder = group.id
        Task {
            defer { quickCreatingFolder = nil }
            do {
                let id = try await model.newSession(cwd: group.folder, agent: group.agent)
                navigation.openConversation(id, fallbackSplitId: resolvedSplitSessionId)
                MacToastCenter.shared.show(String(localized: "New chat in \(model.folderTitle(group.folder, agent: group.agent).title)"), systemImage: "sparkles")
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

    func moveSelection(_ step: Int, snap: (all: [SessionSummary], needsYou: [SessionSummary], working: [SessionSummary], folders: [FolderGroup]), proxy: ScrollViewProxy) {
        var items: [(tag: String, scrollID: ScrollID)] = [(MacNavigation.projectsTag, .projects), (MacNavigation.teamTag, .team)]
        if projectsExpanded || searching {
            items += sidebarProjects.map { (MacNavigation.projectTag($0.id), .project($0.id)) }
        }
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
