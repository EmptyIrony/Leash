import AppKit
import SwiftUI

/// Tabs inside the adaptive Workspace Split Panel (docks Bottom on portrait, Right on landscape).
enum MacInspectorTab: String, CaseIterable, Hashable {
    case changes
    case files
    case split

    var title: LocalizedStringKey {
        switch self {
        case .changes: "改动"
        case .files: "文件"
        case .split: "双屏"
        }
    }

    func symbol(isBottom: Bool) -> String {
        switch self {
        case .changes: "plus.forwardslash.minus"
        case .files: "folder"
        case .split: isBottom ? "rectangle.split.1x2" : "rectangle.split.2x1"
        }
    }
}

/// Content currently inspected in the Preview tab (either a file or a turn's diffs).
enum MacInspectorTarget: Identifiable {
    case file(String)
    case changes(TurnChanges)

    var id: String {
        switch self {
        case .file(let p): "file:\(p)"
        case .changes(let c): "changes:\(c.id.uuidString)"
        }
    }
}

/// Adaptive Workspace Split Panel (⌘⌥I):
/// - Portrait screens → sleek Top/Bottom vertical split deck with draggable resize bar.
/// - Landscape screens → Apple HIG Right Side inspector.
/// - Switchable anytime with 1 click (`Auto` / `Bottom` / `Right`), and always 1 click to close (`×`).
struct MacInspectorPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation

    let store: ChatStore
    let isBottomDocked: Bool
    var onCommitChanges: ((TurnChanges) -> Void)?
    var onOpenQuota: () -> Void
    var onSwapSession: ((String) -> Void)?

    @Namespace private var tabNS

    var body: some View {
        @Bindable var navigation = navigation
        VStack(spacing: 0) {
            // Liquid Glass floating header controls (tabs + dock orientation + close circle)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 2) {
                        ForEach(MacInspectorTab.allCases, id: \.self) { tab in
                            let active = navigation.inspectorTab == tab
                            let hasDot = (tab == .split && navigation.splitSessionId != nil)
                            Button {
                                withAnimation(Motion.quick) {
                                    navigation.inspectorTab = tab
                                    if tab == .split { navigation.inspectorTarget = nil }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: tab.symbol(isBottom: isBottomDocked))
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(tab.title)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                        .lineLimit(1)
                                    if hasDot && !active {
                                        Circle()
                                            .fill(Theme.accent)
                                            .frame(width: 4.5, height: 4.5)
                                    }
                                }
                                .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                                .padding(.horizontal, isBottomDocked ? 12 : 8)
                                .frame(maxWidth: isBottomDocked ? nil : .infinity)
                                .frame(height: 26)
                                .background {
                                    if active {
                                        Capsule()
                                            .fill(Theme.bgRaised.opacity(0.92))
                                            .shadow(color: .black.opacity(0.09), radius: 3, y: 1)
                                            .matchedGeometryEffect(id: "inspectorTab", in: tabNS)
                                    }
                                }
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .glassEffect(.regular, in: .capsule)

                    if isBottomDocked {
                        Spacer(minLength: 4)
                    }

                    // Liquid Glass dock placement switcher (Auto / Bottom / Right)
                    Menu {
                        Picker("分屏位置", selection: Binding(
                            get: { navigation.inspectorPlacement },
                            set: { next in withAnimation(Motion.layout) { navigation.inspectorPlacement = next } }
                        )) {
                            Label("自动适配横竖屏", systemImage: "rectangle.and.arrow.up.right.and.arrow.down.left").tag(MacInspectorPlacement.auto)
                            Label("上下分屏（适合竖屏）", systemImage: "rectangle.split.1x2").tag(MacInspectorPlacement.bottom)
                            Label("左右分屏（适合横屏）", systemImage: "rectangle.split.2x1").tag(MacInspectorPlacement.trailing)
                        }
                    } label: {
                        Image(systemName: isBottomDocked ? "rectangle.righthalf.inset.filled" : "rectangle.bottomhalf.inset.filled")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    } primaryAction: {
                        navigation.toggleInspectorDockPosition()
                    }
                    .customLabelMenu()
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help(Text(isBottomDocked ? "切换为右侧分屏 (⌘⌥L · 右键选自动适配)" : "切换为上下分屏 (⌘⌥L · 右键选自动适配)"))

                    // Liquid Glass Close circle
                    Button {
                        withAnimation(Motion.layout) { navigation.showInspector = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help(Text("关闭分屏面板 (⌘⌥I)"))
                    .accessibilityLabel(Text("Close Split Panel"))
                }
            }
            .padding(.horizontal, isBottomDocked ? 14 : 10)
            .padding(.vertical, 8)

            Rectangle().fill(Theme.macHairline).frame(height: 1)

            Group {
                if navigation.inspectorTab == .split {
                    MacSplitConversationTab(
                        primarySessionId: store.sessionId,
                        isBottomDocked: isBottomDocked,
                        onSwapToPrimary: onSwapSession
                    )
                } else if let target = navigation.inspectorTarget {
                    MacInspectorPreviewTab(
                        store: store,
                        target: target,
                        onBack: { withAnimation(Motion.quick) { navigation.inspectorTarget = nil } },
                        onInspectFile: { path in navigation.inspectFile(path) },
                        onCommitChanges: onCommitChanges
                    )
                } else {
                    switch navigation.inspectorTab {
                    case .changes:
                        MacInspectorChangesTab(
                            store: store,
                            isWide: isBottomDocked,
                            onInspectChanges: { changes in navigation.inspectChanges(changes) },
                            onOpenFiles: { withAnimation(Motion.quick) { navigation.inspectorTab = .files } },
                            onCommitChanges: onCommitChanges
                        )
                    case .files:
                        MacInspectorFilesTab(
                            rootPath: store.cwd,
                            agent: store.agent,
                            sessionId: store.sessionId,
                            onSelectFile: { path in navigation.inspectFile(path) }
                        )
                    case .split:
                        EmptyView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.macCanvas)
    }
}

// MARK: - Split View Tab (Dual Live Conversation on Portrait Top/Bottom OR Landscape Left/Right!)

private struct MacSplitConversationTab: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation

    let primarySessionId: String
    let isBottomDocked: Bool
    var onSwapToPrimary: ((String) -> Void)?

    private var candidateSessions: [SessionSummary] {
        model.sessions.filter { $0.id != primarySessionId }
    }

    private var activeSplitSession: SessionSummary? {
        if let id = navigation.splitSessionId, id != primarySessionId,
           let found = model.sessions.first(where: { $0.id == id }) {
            return found
        }
        return candidateSessions.first(where: \.running) ?? candidateSessions.first
    }

    var body: some View {
        VStack(spacing: 0) {
            // Compact sub-bar to choose which second conversation runs in this split pane + 1-click Swap!
            HStack(spacing: 8) {
                if let current = activeSplitSession {
                    Menu {
                        ForEach(candidateSessions.prefix(16)) { s in
                            Button {
                                navigation.splitSessionId = s.id
                            } label: {
                                HStack {
                                    Text(verbatim: "\(s.displayTitle) · \(model.folderTitle(s.cwd, agent: s.agent).title)")
                                    if s.id == current.id { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            AgentIcon(agent: current.agent, size: 13)
                            Text(current.displayTitle)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            if current.running {
                                MacLiveEqualizer(tint: AgentAura.color(for: current.agent), height: 9)
                            }
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .macHover(cornerRadius: 6)
                        .contentShape(Rectangle())
                    }
                    .customLabelMenu()

                    Spacer(minLength: 4)

                    if let onSwapToPrimary {
                        Button {
                            let oldPrimary = primarySessionId
                            let nextPrimary = current.id
                            navigation.splitSessionId = oldPrimary
                            onSwapToPrimary(nextPrimary)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: isBottomDocked ? "arrow.up.arrow.down" : "arrow.left.arrow.right")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("对调")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .macHover(cornerRadius: 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(Text(isBottomDocked ? "上下对调主副会话" : "左右对调主副会话"))
                    }
                } else {
                    Text("双屏对比")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.macSunkenBg.opacity(0.6))

            Rectangle().fill(Theme.macHairline).frame(height: 1)

            if let target = activeSplitSession {
                ChatView(
                    store: model.store(for: target.id),
                    openSession: { id in navigation.splitSessionId = id },
                    embedded: true,
                    onInspectFile: { path in navigation.inspectFile(path) },
                    onInspectChanges: { changes in navigation.inspectChanges(changes) }
                )
                .id(target.id)
            } else {
                ContentUnavailableView {
                    Label("暂无其他会话可分屏", systemImage: isBottomDocked ? "rectangle.split.1x2" : "rectangle.split.2x1")
                } description: {
                    Text("开启第二个对话后，可以在这里上下或左右同时盯两个 Agent 干活。")
                }
            }
        }
    }
}

// MARK: - Changes & Activity Tab (Zero duplication — strictly session artifacts: Diffs, Plan, Subagents, compact turn metrics)

private struct MacInspectorChangesTab: View {
    let store: ChatStore
    let isWide: Bool
    let onInspectChanges: (TurnChanges) -> Void
    let onOpenFiles: () -> Void
    var onCommitChanges: ((TurnChanges) -> Void)?

    private var allTurnChanges: [TurnChanges] {
        store.displayItems().compactMap {
            if case .changes(let c) = $0 { return c }
            return nil
        }
    }

    private var latestStats: TurnStats? {
        for e in store.entries.reversed() {
            if case .stats(let s) = e { return s }
        }
        return nil
    }

    private var activePlan: PlanItem? {
        for e in store.entries.reversed() {
            if case .plan(let p) = e, !p.entries.isEmpty { return p }
        }
        return nil
    }

    var body: some View {
        let hasArtifacts = !allTurnChanges.isEmpty || activePlan != nil || !store.runningSubagents.isEmpty
        if !hasArtifacts && latestStats == nil {
            ContentUnavailableView {
                Label("暂无改动", systemImage: "plus.forwardslash.minus")
            } description: {
                Text("本轮代码改动、执行计划与子任务会直接汇集在这里。")
            } actions: {
                if store.cwd != nil {
                    Button("浏览项目文件", action: onOpenFiles)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let stats = latestStats {
                        compactTelemetryBar(stats)
                    }

                    if isWide && !allTurnChanges.isEmpty && (activePlan != nil || !store.runningSubagents.isEmpty) {
                        HStack(alignment: .top, spacing: 12) {
                            changesCard.frame(maxWidth: .infinity)
                            VStack(alignment: .leading, spacing: 12) {
                                if let plan = activePlan { planCard(plan) }
                                if !store.runningSubagents.isEmpty { subagentsCard }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        if !allTurnChanges.isEmpty { changesCard }
                        if let plan = activePlan { planCard(plan) }
                        if !store.runningSubagents.isEmpty { subagentsCard }
                    }
                }
                .padding(12)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        }
    }

    private func compactTelemetryBar(_ s: TurnStats) -> some View {
        HStack(spacing: 12) {
            if let tps = s.tokensPerSecond {
                metricInline(label: "速率", value: String(format: "%.0f tok/s", tps), tint: Theme.accent)
            }
            if let ttft = s.ttftMs {
                metricInline(label: "首字", value: ttft >= 1000 ? String(format: "%.1fs", Double(ttft) / 1000) : "\(ttft)ms", tint: Theme.textPrimary)
            }
            if let out = s.outputTokens {
                metricInline(label: "输出", value: compactNumber(out), tint: Theme.textPrimary)
            }
            if let ms = s.durationMs {
                metricInline(label: "耗时", value: ms >= 1000 ? String(format: "%.1fs", Double(ms) / 1000) : "\(ms)ms", tint: Theme.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
    }

    private func metricInline(label: String, value: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
    }

    private func planCard(_ plan: PlanItem) -> some View {
        let doneCount = plan.entries.filter { $0.status == "completed" }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("执行计划")
                    .font(Theme.MacFont.sidebarSection)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text("\(doneCount)/\(plan.entries.count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.accent)
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(plan.entries) { entry in
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: entry.status == "completed" ? "checkmark.circle.fill" : (entry.status == "in_progress" ? "circle.dashed.inset.filled" : "circle"))
                            .font(.system(size: 12))
                            .foregroundStyle(entry.status == "completed" ? Theme.success : (entry.status == "in_progress" ? Theme.accent : Theme.textTertiary))
                            .padding(.top, 1)
                        Text(verbatim: entry.content)
                            .font(.system(size: 12))
                            .foregroundStyle(entry.status == "completed" ? Theme.textTertiary : Theme.textPrimary)
                            .strikethrough(entry.status == "completed")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
        }
    }

    private var changesCard: some View {
        let latest = allTurnChanges.last!
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("已改动 \(latest.files.count) 个文件")
                    .font(Theme.MacFont.sidebarSection)
                    .foregroundStyle(Theme.textSecondary)
                ChangeCounts(adds: latest.adds, dels: latest.dels)
                Spacer()
                if latest.canCommit, let onCommitChanges {
                    Button("Commit") { onCommitChanges(latest) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
                Button("查看 Diff") { onInspectChanges(latest) }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .buttonStyle(.plain)
            }

            VStack(spacing: 2) {
                ForEach(latest.files.prefix(12)) { f in
                    let rel = f.relative(to: store.cwd)
                    Button { onInspectChanges(latest) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: f.deleted ? "trash" : (f.created ? "doc.badge.plus" : "doc.text"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(f.deleted ? Theme.danger : (f.created ? Theme.success : Theme.textSecondary))
                            Text(verbatim: (rel as NSString).lastPathComponent)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if f.adds + f.dels > 0 { ChangeCounts(adds: f.adds, dels: f.dels) }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .macHover(cornerRadius: 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
        }
    }

    private var subagentsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("子 Agent 运行中")
                .font(Theme.MacFont.sidebarSection)
                .foregroundStyle(Theme.textSecondary)
            ForEach(store.runningSubagents) { sub in
                HStack(spacing: 8) {
                    MacLiveEqualizer(tint: Theme.accent, height: 11)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: sub.displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Text(verbatim: sub.secondaryLine)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(10)
                .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent.opacity(0.28)) }
            }
        }
    }
}

// MARK: - Files Tab

private struct MacInspectorFilesTab: View {
    @Environment(AppModel.self) private var model
    let rootPath: String?
    let agent: String
    let sessionId: String
    let onSelectFile: (String) -> Void

    @State private var currentPath: String = ""
    @State private var result: BrowseResult?
    @State private var loading = false
    @State private var error: String?
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        if let parent = result?.parent, !parent.isEmpty { navigate(to: parent) }
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .macHover(cornerRadius: 6)
                    }
                    .buttonStyle(.plain)
                    .disabled(result?.parent == nil || currentPath == rootPath)
                    .opacity((result?.parent == nil || currentPath == rootPath) ? 0.35 : 1)

                    Text(verbatim: (currentPath as NSString).lastPathComponent.isEmpty ? currentPath : (currentPath as NSString).lastPathComponent)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    if let local = MacFinder.localPath(currentPath, agent: agent, sessionId: sessionId) {
                        Button { MacFinder.reveal(local) } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 24, height: 24)
                                .macHover(cornerRadius: 6)
                        }
                        .buttonStyle(.plain)
                        .help(Text("在 Finder 中显示"))
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                    TextField("过滤文件名…", text: $filter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !filter.isEmpty {
                        Button { filter = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
            }
            .padding(10)

            Rectangle().fill(Theme.macHairline).frame(height: 1)

            if rootPath == nil || rootPath?.isEmpty == true {
                ContentUnavailableView("无关联项目目录", systemImage: "folder")
            } else if loading && result == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView("无法读取目录", systemImage: "exclamationmark.triangle", description: Text(verbatim: error))
            } else if let r = result {
                let q = filter.trimmingCharacters(in: .whitespaces)
                let dirs = q.isEmpty ? r.dirs : r.dirs.filter { $0.localizedCaseInsensitiveContains(q) }
                let files = q.isEmpty ? r.files : r.files.filter { $0.localizedCaseInsensitiveContains(q) }

                if dirs.isEmpty && files.isEmpty {
                    ContentUnavailableView("空目录", systemImage: "folder")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(dirs, id: \.self) { d in
                                let full = (r.path as NSString).appendingPathComponent(d)
                                Button { navigate(to: full) } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "folder.fill")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(Theme.accent)
                                        Text(verbatim: d)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(Theme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                                    .macHover(cornerRadius: 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(files, id: \.self) { f in
                                let full = (r.path as NSString).appendingPathComponent(f)
                                Button { onSelectFile(full) } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: Self.icon(for: f))
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.textSecondary)
                                        Text(verbatim: f)
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(Theme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(height: 30)
                                    .macHover(cornerRadius: 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    ShowInFinderButton(path: full, agent: agent, sessionId: sessionId)
                                    Button("复制路径", systemImage: "doc.on.doc") {
                                        Platform.copy(full)
                                        MacToastCenter.shared.show(String(localized: "已复制路径"), systemImage: "doc.on.doc")
                                    }
                                }
                            }
                        }
                        .padding(8)
                    }
                }
            }
        }
        .onAppear {
            if let rootPath, !rootPath.isEmpty, currentPath != rootPath { navigate(to: rootPath) }
        }
        .onChange(of: rootPath) { _, next in
            if let next, !next.isEmpty { navigate(to: next) }
        }
    }

    private func navigate(to path: String) {
        currentPath = path
        filter = ""
        loading = true
        error = nil
        Task {
            defer { loading = false }
            do { result = try await model.browse(path, agent: agent) }
            catch { self.error = error.localizedDescription }
        }
    }

    private static func icon(for name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "swift", "rs", "ts", "tsx", "js", "mjs", "py", "kt", "go", "c", "h", "cpp", "cs": return "chevron.left.forwardslash.chevron.right"
        case "md", "txt", "rtf": return "doc.richtext"
        case "json", "yaml", "yml", "toml", "plist", "xml": return "curlybraces"
        case "png", "jpg", "jpeg", "svg", "gif", "webp", "heic": return "photo"
        case "sh", "zsh", "command": return "terminal"
        default: return "doc"
        }
    }
}

// MARK: - Inline Preview View (File or Diff with 1-click Back)

private struct MacInspectorPreviewTab: View {
    let store: ChatStore
    let target: MacInspectorTarget
    let onBack: () -> Void
    let onInspectFile: (String) -> Void
    var onCommitChanges: ((TurnChanges) -> Void)?

    @State private var expandedFiles: Set<String> = []

    var body: some View {
        switch target {
        case .file(let path):
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 24, height: 24)
                            .macHover(cornerRadius: 6)
                    }
                    .buttonStyle(.plain)
                    .help(Text("返回列表"))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: (path as NSString).lastPathComponent)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                        Text(verbatim: path)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if let local = MacFinder.localPath(path, agent: store.agent, sessionId: store.sessionId) {
                        Button { MacFinder.reveal(local) } label: {
                            Image(systemName: "arrow.up.forward.square")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textSecondary)
                                .frame(width: 24, height: 24)
                                .macHover(cornerRadius: 6)
                        }
                        .buttonStyle(.plain)
                        .help(Text("在 Finder 中显示"))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.macSunkenBg.opacity(0.6))

                Rectangle().fill(Theme.macHairline).frame(height: 1)

                FileViewer(path: path, agent: store.agent, sessionId: store.sessionId, embedded: true)
                    .id(path)
            }

        case .changes(let changes):
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(width: 24, height: 24)
                            .macHover(cornerRadius: 6)
                    }
                    .buttonStyle(.plain)
                    .help(Text("返回改动列表"))

                    HStack(spacing: 8) {
                        Text("\(changes.files.count) 个文件已修改")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        ChangeCounts(adds: changes.adds, dels: changes.dels)
                    }
                    Spacer()
                    if changes.canCommit, let onCommitChanges {
                        Button("Commit") { onCommitChanges(changes) }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Theme.macSunkenBg.opacity(0.6))

                Rectangle().fill(Theme.macHairline).frame(height: 1)

                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(changes.files) { f in
                            let open = expandedFiles.contains(f.path) || changes.files.count <= 3
                            let rel = f.relative(to: store.cwd)
                            VStack(alignment: .leading, spacing: 6) {
                                Button {
                                    withAnimation(Motion.disclose) {
                                        if expandedFiles.contains(f.path) { expandedFiles.remove(f.path) } else { expandedFiles.insert(f.path) }
                                    }
                                } label: {
                                    HStack(spacing: 7) {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(Theme.textTertiary)
                                            .rotationEffect(.degrees(open ? 90 : 0))
                                        Text(verbatim: (rel as NSString).lastPathComponent)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(Theme.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        if f.adds + f.dels > 0 { ChangeCounts(adds: f.adds, dels: f.dels) }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if open {
                                    let blocks = f.tools.flatMap(\.diffs)
                                    if blocks.isEmpty {
                                        Text(f.deleted ? "文件已删除" : "无内联 Diff")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(Theme.textTertiary)
                                    } else {
                                        ForEach(Array(blocks.enumerated()), id: \.offset) { _, d in
                                            DiffView(path: d.path, old: d.old, new: d.new, openFile: onInspectFile)
                                        }
                                    }
                                }
                            }
                            .padding(10)
                            .background(Theme.macSunkenBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.macSunkenBorder) }
                        }
                    }
                    .padding(10)
                }
            }
        }
    }
}
