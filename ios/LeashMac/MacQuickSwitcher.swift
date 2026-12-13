import AppKit
import Observation
import SwiftUI

// MARK: - Toast feedback (subtle floating Liquid Glass pill at top-center)

@Observable
@MainActor
final class MacToastCenter {
    static let shared = MacToastCenter()

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        let message: String
        let systemImage: String
        let tint: Color
    }

    private(set) var current: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    func show(_ message: String, systemImage: String = "checkmark.circle.fill", tint: Color = Theme.accent) {
        dismissTask?.cancel()
        withAnimation(Motion.layout) {
            current = Toast(message: message, systemImage: systemImage, tint: tint)
        }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.1))
            guard !Task.isCancelled else { return }
            withAnimation(Motion.quick) { self?.current = nil }
        }
    }
}

struct MacToastOverlay: View {
    private var center: MacToastCenter { .shared }

    var body: some View {
        ZStack(alignment: .top) {
            if let toast = center.current {
                HStack(spacing: 8) {
                    Image(systemName: toast.systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(toast.tint)
                    Text(verbatim: toast.message)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: .capsule)
                .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
                .padding(.top, 12)
                .transition(Motion.banner)
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }
}

// MARK: - Spotlight-style Quick Switcher & Command Bar (⌘K)

struct MacQuickSwitcher: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @Environment(\.openSettings) private var openSettings

    @Binding var isPresented: Bool
    var onOpenQuota: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var fieldFocused: Bool
    @Namespace private var highlightNS
    private var team: TeamModel { .shared }

    private enum EntryKind {
        case session(SessionSummary)
        case thread(TeamThread)
        case action(ActionItem)
    }

    private struct ActionItem {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let tint: Color
        let shortcut: String?
        let keywords: String
        let run: @MainActor () -> Void
    }

    private struct Entry: Identifiable {
        let id: String
        let kind: EntryKind
        let score: Int
    }

    private var entries: [Entry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out: [Entry] = []

        // 1. High-priority actions (always discoverable on empty query, or fuzzy-matched when typing)
        let actions = buildActions()
        for (idx, act) in actions.enumerated() {
            if q.isEmpty {
                // Keep empty view focused: top 5 essential actions below recent conversations
                if idx < 5 { out.append(Entry(id: "act:\(act.id)", kind: .action(act), score: 40 - idx)) }
            } else if let s = fuzzyScore(query: q, in: "\(act.title) \(act.subtitle) \(act.keywords)") {
                out.append(Entry(id: "act:\(act.id)", kind: .action(act), score: s + 25))
            }
        }

        // 2. Conversations (needs-you & running boosted)
        for (idx, s) in model.sessions.enumerated() {
            let folder = model.shortPath(s.cwd, agent: s.agent)
            let agentName = model.agentLabel(s.agent)
            if q.isEmpty {
                if idx < 10 {
                    let boost = (s.pendingCount > 0 ? 500 : (s.running ? 250 : 100)) - idx
                    out.append(Entry(id: "ses:\(s.id)", kind: .session(s), score: boost))
                }
            } else if let score = fuzzyScore(query: q, in: "\(s.displayTitle) \(folder) \(agentName)") {
                let boost = s.pendingCount > 0 ? 40 : (s.running ? 20 : 0)
                out.append(Entry(id: "ses:\(s.id)", kind: .session(s), score: score + boost))
            }
        }

        // 3. Team threads
        let board = team.board
        for t in board.open {
            if q.isEmpty {
                out.append(Entry(id: "thr:\(t.id)", kind: .thread(t), score: 150))
            } else if let score = fuzzyScore(query: q, in: "\(t.label) \(t.title) team thread \(t.holder ?? "")") {
                out.append(Entry(id: "thr:\(t.id)", kind: .thread(t), score: score + 15))
            }
        }

        return out.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.id < b.id
        }
        .prefix(18)
        .map { $0 }
    }

    private func buildActions() -> [ActionItem] {
        var list: [ActionItem] = [
            ActionItem(
                id: "new-chat",
                title: String(localized: "New Conversation"),
                subtitle: String(localized: "Start a fresh session in any project folder"),
                symbol: "square.and.pencil",
                tint: Theme.accent,
                shortcut: "⌘N",
                keywords: "new chat conversation create start"
            ) {
                navigation.showNew = true
            },
            ActionItem(
                id: "voice-input",
                title: String(localized: "Toggle Voice Input"),
                subtitle: String(localized: "Dictate directly into the active composer (Chinese / English)"),
                symbol: "mic.fill",
                tint: Theme.danger,
                shortcut: "⌘⇧M",
                keywords: "voice mic speech dictate 语音 麦克风"
            ) {
                navigation.voiceToggleTick += 1
            },
            ActionItem(
                id: "dual-split",
                title: String(localized: "Open Dual-Chat Split View"),
                subtitle: navigation.effectiveInspectorPlacement == .bottom
                    ? String(localized: "Stack two live conversations vertically (Top / Bottom)")
                    : String(localized: "View two live conversations side by side"),
                symbol: navigation.effectiveInspectorPlacement == .bottom ? "rectangle.split.1x2" : "rectangle.split.2x1",
                tint: Theme.accent,
                shortcut: "⌘⇧\\",
                keywords: "split dual two chat portrait bottom top 上下 分屏 双屏"
            ) {
                navigation.openSplitView()
            },
            ActionItem(
                id: "switch-split-dock",
                title: navigation.effectiveInspectorPlacement == .bottom
                    ? String(localized: "Dock Split Panel to Right")
                    : String(localized: "Dock Split Panel to Bottom"),
                subtitle: String(localized: "Switch between Portrait Top/Bottom and Landscape Side-by-Side"),
                symbol: navigation.effectiveInspectorPlacement == .bottom ? "rectangle.righthalf.inset.filled" : "rectangle.bottomhalf.inset.filled",
                tint: Theme.textSecondary,
                shortcut: "⌘⌥L",
                keywords: "dock bottom right portrait landscape layout 上下 左右 分屏"
            ) {
                navigation.toggleInspectorDockPosition()
            },
            ActionItem(
                id: "toggle-inspector",
                title: navigation.showInspector ? String(localized: "Hide Workspace Inspector") : String(localized: "Show Workspace Inspector"),
                subtitle: String(localized: "Telemetry rings, project files, and live diff preview"),
                symbol: "sidebar.right",
                tint: Theme.accent,
                shortcut: "⌘⌥I",
                keywords: "inspector sidebar right panel files diff telemetry context"
            ) {
                withAnimation(Motion.layout) { navigation.showInspector.toggle() }
            },
            ActionItem(
                id: "browse-files",
                title: String(localized: "Browse Project Files"),
                subtitle: String(localized: "Open the conversation's folder tree in the Inspector"),
                symbol: "folder.fill",
                tint: Theme.accent,
                shortcut: "⌘⇧F",
                keywords: "files folder explorer tree project browse"
            ) {
                withAnimation(Motion.layout) {
                    navigation.inspectorTab = .files
                    navigation.showInspector = true
                }
            },
            ActionItem(
                id: "team-board",
                title: String(localized: "Open Team Board"),
                subtitle: String(localized: "See all agents, active threads, and hand-overs"),
                symbol: "person.3.fill",
                tint: AgentAura.color(for: "agy"),
                shortcut: "⌘⇧0",
                keywords: "team board orbit agents threads"
            ) {
                navigation.openTeam(tab: .board)
            },
            ActionItem(
                id: "quota",
                title: String(localized: "View Quota & Capacity"),
                subtitle: String(localized: "Check remaining usage windows across agents"),
                symbol: "gauge.with.dots.needle.67percent",
                tint: Theme.success,
                shortcut: "⌘⇧Q",
                keywords: "quota usage capacity limit tokens"
            ) {
                onOpenQuota()
            },
            ActionItem(
                id: "schedules",
                title: String(localized: "Open Schedules"),
                subtitle: String(localized: "Manage recurring automated agent runs"),
                symbol: "clock.badge.checkmark",
                tint: Theme.running,
                shortcut: "⌘⇧9",
                keywords: "schedule cron timer automation"
            ) {
                navigation.openTeam(tab: .schedules)
            },
            ActionItem(
                id: "settings",
                title: String(localized: "Open Settings"),
                subtitle: String(localized: "Bridge connection, agents, notifications, shortcuts"),
                symbol: "gearshape",
                tint: Theme.textSecondary,
                shortcut: "⌘,",
                keywords: "settings preferences pair bridge token notifications"
            ) {
                openSettings()
            },
            ActionItem(
                id: "new-thread",
                title: String(localized: "New Team Thread…"),
                subtitle: String(localized: "Launch a collaborative multi-agent thread"),
                symbol: "plus.bubble",
                tint: AgentAura.color(for: "claude"),
                shortcut: "⌘⇧N",
                keywords: "new thread team handoff relay"
            ) {
                navigation.openTeam(tab: .board)
                navigation.teamNew = .thread
            },
            ActionItem(
                id: "new-schedule",
                title: String(localized: "New Schedule…"),
                subtitle: String(localized: "Schedule a prompt to run automatically"),
                symbol: "calendar.badge.plus",
                tint: AgentAura.color(for: "codex"),
                shortcut: "⌘⌥N",
                keywords: "new schedule cron recurring"
            ) {
                navigation.openTeam(tab: .schedules)
                navigation.teamNew = .schedule
            },
            ActionItem(
                id: "refresh",
                title: String(localized: "Refresh Conversations"),
                subtitle: String(localized: "Sync latest conversations and quotas from bridge"),
                symbol: "arrow.clockwise",
                tint: Theme.textSecondary,
                shortcut: "⌘R",
                keywords: "refresh reload sync"
            ) {
                Task {
                    await model.refreshSessions()
                    await model.refreshQuota(force: true)
                    MacToastCenter.shared.show(String(localized: "Synced with bridge"), systemImage: "arrow.clockwise")
                }
            },
            ActionItem(
                id: "zoom-in",
                title: String(localized: "Bigger Reading Text"),
                subtitle: String(localized: "Increase transcript and composer font size"),
                symbol: "textformat.size.larger",
                tint: Theme.textSecondary,
                shortcut: "⌘+",
                keywords: "zoom font bigger larger text"
            ) {
                MacTextScale.shared.zoomIn()
            },
            ActionItem(
                id: "zoom-reset",
                title: String(localized: "Reset Text Size"),
                subtitle: String(localized: "Restore default 15 pt reading size"),
                symbol: "textformat.size",
                tint: Theme.textSecondary,
                shortcut: "⌘0",
                keywords: "zoom font reset actual size"
            ) {
                MacTextScale.shared.reset()
            }
        ]

        if let pending = model.pending.values.sorted(by: { $0.key < $1.key }).first, let sid = pending.sessionId {
            list.insert(
                ActionItem(
                    id: "next-approval",
                    title: String(localized: "Jump to Pending Approval"),
                    subtitle: pending.toolTitle,
                    symbol: "hand.raised.fill",
                    tint: Theme.attention,
                    shortcut: "⌘⇧U",
                    keywords: "approval attention pending permission question"
                ) {
                    navigation.select(sid)
                },
                at: 0
            )
        }
        return list
    }

    var body: some View {
        let items = entries
        ZStack {
            // Subtle dimming scrim; click outside dismisses smoothly
            Color.black.opacity(0.24)
                .ignoresSafeArea()
                .onTapGesture { close() }

            VStack(spacing: 0) {
                // Search header
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Theme.accent)
                    TextField("Jump to a conversation, thread, or action…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textPrimary)
                        .focused($fieldFocused)
                        .onSubmit { executeSelected(items) }
                        .onKeyPress(.upArrow) { move(-1, count: items.count); return .handled }
                        .onKeyPress(.downArrow) { move(1, count: items.count); return .handled }
                        .onKeyPress(.escape) { close(); return .handled }
                    if !query.isEmpty {
                        Button {
                            query = ""
                            selectedIndex = 0
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                    Text("ESC")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.macHairline) }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                Rectangle().fill(Theme.macHairline).frame(height: 1)

                // Results list
                if items.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "sparkle.magnifyingglass")
                            .font(.system(size: 22))
                            .foregroundStyle(Theme.textTertiary)
                        Text("No matching conversations or commands")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, entry in
                                    let isSelected = idx == min(selectedIndex, max(0, items.count - 1))
                                    row(entry, selected: isSelected)
                                        .id(entry.id)
                                        .onTapGesture {
                                            selectedIndex = idx
                                            execute(entry)
                                        }
                                        .onHover { hovering in
                                            if hovering && selectedIndex != idx {
                                                selectedIndex = idx
                                            }
                                        }
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 380)
                        .onChange(of: selectedIndex) { _, newIdx in
                            guard items.indices.contains(newIdx) else { return }
                            proxy.scrollTo(items[newIdx].id)
                        }
                    }
                }

                // Footer keyboard legend
                Rectangle().fill(Theme.macHairline).frame(height: 1)
                HStack(spacing: 14) {
                    keyHint("↑↓", String(localized: "Navigate"))
                    keyHint("↩", String(localized: "Open"))
                    keyHint("⌘K", String(localized: "Toggle"))
                    Spacer()
                    Text("\(items.count) results")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Theme.bgSunken.opacity(0.45))
            }
            .frame(width: 580)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.macCardBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.22), radius: 36, y: 18)
            .padding(.top, 72)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            selectedIndex = 0
            fieldFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
    }

    @ViewBuilder
    private func row(_ entry: Entry, selected: Bool) -> some View {
        HStack(spacing: 11) {
            switch entry.kind {
            case .session(let s):
                AgentIcon(agent: s.agent, size: 18)
                    .frame(width: 24, height: 24)
                    .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(s.displayTitle)
                            .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        if s.pendingCount > 0 {
                            Text("Needs you")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.attention)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Theme.attention.opacity(0.14), in: .capsule)
                        } else if s.running {
                            Text("Working")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(Theme.running)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Theme.running.opacity(0.14), in: .capsule)
                        }
                    }
                    Text(verbatim: "\(model.agentLabel(s.agent)) · \(model.shortPath(s.cwd, agent: s.agent))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if let d = s.updatedAt {
                    Text(d, format: .relative(presentation: .named))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }

            case .thread(let t):
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 24, height: 24)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: t.label)
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text("Team Thread · \(team.board.name(t.holder))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("Thread")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Theme.accent.opacity(0.10), in: .capsule)

            case .action(let act):
                Image(systemName: act.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(act.tint)
                    .frame(width: 24, height: 24)
                    .background(act.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: act.title)
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Text(verbatim: act.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let sc = act.shortcut {
                    Text(verbatim: sc)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.macHairline) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Theme.macSelectedBg)
                    .matchedGeometryEffect(id: "switcherSelection", in: highlightNS)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func keyHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: key)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 5).padding(.vertical, 1.5)
                .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.macHairline) }
            Text(verbatim: label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        withAnimation(Motion.quick) {
            selectedIndex = (selectedIndex + delta + count) % count
        }
    }

    private func executeSelected(_ items: [Entry]) {
        guard !items.isEmpty else { return }
        let idx = min(max(selectedIndex, 0), items.count - 1)
        execute(items[idx])
    }

    private func execute(_ entry: Entry) {
        close()
        switch entry.kind {
        case .session(let s): navigation.select(s.id)
        case .thread(let t): navigation.openThread(t.id)
        case .action(let act): act.run()
        }
    }

    private func close() {
        withAnimation(Motion.quick) { isPresented = false }
    }

    /// Lightweight subsequence + prefix fuzzy scorer (microseconds per item, zero regex).
    private func fuzzyScore(query: String, in target: String) -> Int? {
        let lower = target.lowercased()
        if lower.hasPrefix(query) { return 300 }
        if lower.contains(query) { return 200 - min(lower.count, 100) }
        var idx = lower.startIndex
        var matched = 0
        var streak = 0
        var score = 0
        for ch in query {
            guard let found = lower[idx...].firstIndex(of: ch) else { return nil }
            if found == idx { streak += 1; score += 10 + streak * 4 } else { streak = 0; score += 4 }
            idx = lower.index(after: found)
            matched += 1
        }
        return matched > 0 ? score : nil
    }
}
