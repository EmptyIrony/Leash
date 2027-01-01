import AppKit
import SwiftUI

/// Reliable AppKit mouse-down observer that detects clicks anywhere inside a split pane
/// (including AppKit `NSTextView` composers and `NSScrollView` transcripts) without consuming events.
struct MacPaneFocusDetector: NSViewRepresentable {
    let onFocus: () -> Void

    final class Coordinator {
        var onFocus: () -> Void
        var monitor: Any?
        weak var view: NSView?

        init(onFocus: @escaping () -> Void) { self.onFocus = onFocus }

        func install(on view: NSView) {
            self.view = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let v = self.view, let win = v.window,
                      event.window === win, win.attachedSheet == nil,
                      !v.isHiddenOrHasHiddenAncestor else { return event }
                let pt = v.convert(event.locationInWindow, from: nil)
                if v.bounds.contains(pt) {
                    Task { @MainActor [onFocus = self.onFocus] in onFocus() }
                }
                return event
            }
        }

        func uninstall() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { uninstall() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onFocus: onFocus) }

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        context.coordinator.install(on: v)
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onFocus = onFocus
        context.coordinator.install(on: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }
}

// MARK: - Split View Tab (Dual Live Conversation on Portrait Top/Bottom OR Landscape Left/Right!)

struct MacSplitConversationTab: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation

    let primarySessionId: String
    let isBottomDocked: Bool
    var onSwapToPrimary: ((String) -> Void)?

    private var isFocused: Bool { navigation.isSplitActive && navigation.focusedPane == .split }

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
                Circle()
                    .fill(isFocused ? Theme.accent : Theme.textTertiary.opacity(0.35))
                    .frame(width: 6.5, height: 6.5)
                    .help(Text(isFocused ? "当前聚焦分屏：点击左侧对话将在此打开" : "点击此分屏以聚焦"))
                if let current = activeSplitSession {
                    Menu {
                        ForEach(candidateSessions.prefix(16)) { s in
                            Button {
                                navigation.splitSessionId = s.id
                                navigation.focusPane(.split)
                            } label: {
                                HStack {
                                    Text(verbatim: "\(s.displayTitle) · \(model.folderTitle(s).title)")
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
                            onSwapToPrimary(current.id)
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
            .background(isFocused ? Theme.accent.opacity(0.07) : Theme.macSunkenBg.opacity(0.6))

            Rectangle()
                .fill(isFocused ? Theme.accent.opacity(0.55) : Theme.macHairline)
                .frame(height: isFocused ? 1.5 : 1)

            if let target = activeSplitSession {
                ChatView(
                    store: model.store(for: target.id),
                    openSession: { id in navigation.splitSessionId = id },
                    embedded: true,
                    onInspectFile: { path in
                        if navigation.splitSessionId != target.id { navigation.splitSessionId = target.id }
                        navigation.inspectFile(path, sessionId: target.id)
                    },
                    onInspectChanges: { changes in
                        if navigation.splitSessionId != target.id { navigation.splitSessionId = target.id }
                        navigation.inspectChanges(changes, sessionId: target.id)
                    }
                )
                .id(target.id)
                .onAppear {
                    if navigation.splitSessionId != target.id {
                        navigation.splitSessionId = target.id
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("暂无其他会话可分屏", systemImage: isBottomDocked ? "rectangle.split.1x2" : "rectangle.split.2x1")
                } description: {
                    Text("开启第二个对话后，可以在这里上下或左右同时盯两个 Agent 干活。")
                }
            }
        }
        .background {
            MacPaneFocusDetector { navigation.focusPane(.split) }
        }
        .overlay(alignment: .top) {
            if isFocused {
                Rectangle()
                    .fill(Theme.accent)
                    .frame(height: 2)
                    .allowsHitTesting(false)
            }
        }
    }
}
