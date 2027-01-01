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

/// Content currently inspected in the Preview tab (either a file or a turn's diffs), tied to the conversation it came from.
enum MacInspectorTarget: Identifiable {
    case file(String, sessionId: String)
    case changes(TurnChanges, sessionId: String)

    var sessionId: String {
        switch self {
        case .file(_, let sessionId): sessionId
        case .changes(_, let sessionId): sessionId
        }
    }

    var id: String {
        switch self {
        case .file(let p, let sessionId): "file:\(sessionId):\(p)"
        case .changes(let c, let sessionId): "changes:\(sessionId):\(c.id.uuidString)"
        }
    }

    /// Resolves the `ChatStore` that owns this target without retaining a store on `MacNavigation`.
    @MainActor
    func resolveStore(primary: ChatStore, in model: AppModel) -> ChatStore {
        sessionId == primary.sessionId ? primary : model.store(for: sessionId)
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
    var onCommitChanges: ((ChatStore, TurnChanges) -> Void)?
    var onOpenQuota: () -> Void
    var onSwapSession: ((String) -> Void)?

    static func commitPrompt(for changes: TurnChanges, cwd: String?) -> String {
        let paths = changes.files.map { $0.relative(to: cwd) }.joined(separator: ", ")
        return String(localized: "Commit the changes from your last turn: \(paths)")
    }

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
                } else if let target = navigation.activeInspectorTarget(primary: store.sessionId) {
                    let targetStore = target.resolveStore(primary: store, in: model)
                    MacInspectorPreviewTab(
                        store: targetStore,
                        target: target,
                        onBack: { withAnimation(Motion.quick) { navigation.inspectorTarget = nil } },
                        onInspectFile: { path in navigation.inspectFile(path, sessionId: target.sessionId) },
                        onCommitChanges: onCommitChanges.map { commit in { changes in commit(targetStore, changes) } }
                    )
                    .id(target.id)
                } else {
                    switch navigation.inspectorTab {
                    case .changes:
                        MacInspectorChangesTab(
                            store: store,
                            isWide: isBottomDocked,
                            onInspectChanges: { changes in navigation.inspectChanges(changes, sessionId: store.sessionId) },
                            onOpenFiles: { withAnimation(Motion.quick) { navigation.inspectorTab = .files } },
                            onCommitChanges: onCommitChanges.map { commit in { changes in commit(store, changes) } }
                        )
                    case .files:
                        MacInspectorFilesTab(
                            rootPath: store.cwd,
                            agent: store.agent,
                            sessionId: store.sessionId,
                            onSelectFile: { path in navigation.inspectFile(path, sessionId: store.sessionId) }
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
