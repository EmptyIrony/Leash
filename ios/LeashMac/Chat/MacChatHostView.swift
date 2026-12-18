import AppKit
import SwiftUI

/// Native macOS Studio Chat Host with Dual-Axis Adaptive Split Deck:
/// - On portrait / vertical monitors (`effectiveInspectorPlacement == .bottom`), docks the Workspace Split Panel
///   cleanly beneath the conversation with a silky draggable resize handle (ideal for full-width diffs, files, or a
///   second live conversation on tall screens!).
/// - On landscape / widescreen monitors (`effectiveInspectorPlacement == .trailing`), uses Apple's native side-by-side
///   `.inspector(...)`.
/// - User can flip Bottom ↔ Right anytime with 1 click (`⌘⌥L`) and close anytime (`×` or `⌘⌥I`).
struct MacChatHostView: View {
    let sessionId: String
    var openSession: (String) -> Void

    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @State private var escalateTarget: TeamMember?
    @State private var handOverProposal: TeamHandover?
    @State private var headerWidth: CGFloat = 760
    @State private var dragStartRatio: CGFloat?
    private var team: TeamModel { .shared }
    private var compactHeader: Bool { headerWidth < 580 }

    private var summary: SessionSummary? {
        model.sessions.first { $0.id == sessionId }
    }

    private var store: ChatStore {
        model.store(for: sessionId)
    }

    private var owningThread: TeamThread? {
        let board = team.board
        if let found = board.thread(forSession: sessionId) { return found }
        if let tid = summary?.threadId { return board.thread(tid) }
        return nil
    }

    private var otherMembers: [TeamMember] {
        let agent = summary?.agent ?? store.agent
        return team.board.members.filter { $0.id != agent }
    }

    private var aura: Color { AgentAura.color(for: store.agent) }
    private var auraSecondary: Color { AgentAura.secondary(for: store.agent) }

    private var isBottomMode: Bool { navigation.effectiveInspectorPlacement == .bottom }
    private var showBottomDeck: Bool { navigation.showInspector && isBottomMode }

    private var trailingInspectorBinding: Binding<Bool> {
        Binding(
            get: { navigation.showInspector && !isBottomMode },
            set: { open in
                if !isBottomMode { navigation.showInspector = open }
            }
        )
    }

    var body: some View {
        let board = team.board
        let thread = owningThread

        GeometryReader { geo in
            let totalH = max(geo.size.height, 420)
            let clampedRatio = min(max(navigation.bottomSplitRatio, 0.24), 0.64)
            let bottomH = showBottomDeck ? min(max(totalH * clampedRatio, 220), totalH - 220) : 0

            VStack(spacing: 0) {
                ChatView(
                    store: store,
                    openSession: openSession,
                    onInspectFile: { path in navigation.inspectFile(path) },
                    onInspectChanges: { changes in navigation.inspectChanges(changes) },
                    onOpenUsage: { navigation.openUsage() },
                    voiceToggleTick: navigation.voiceToggleTick
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    MacPaneFocusDetector { navigation.focusPane(.primary) }
                }
                .overlay(alignment: .top) {
                    if navigation.isSplitActive && navigation.focusedPane == .primary {
                        Rectangle()
                            .fill(Theme.accent)
                            .frame(height: 2)
                            .allowsHitTesting(false)
                    }
                }
                .safeAreaBar(edge: .top, spacing: 0) {
                    if let thread {
                        teamThreadRibbon(thread: thread, board: board)
                    }
                }

                if showBottomDeck {
                    MacVerticalSplitHandle(
                        onDragChanged: { dy in
                            if dragStartRatio == nil { dragStartRatio = clampedRatio }
                            let base = dragStartRatio ?? clampedRatio
                            let next = base - (dy / totalH)
                            navigation.bottomSplitRatio = min(max(next, 0.24), 0.64)
                        },
                        onDragEnded: {
                            dragStartRatio = nil
                        },
                        onReset: {
                            withAnimation(Motion.layout) { navigation.bottomSplitRatio = 0.42 }
                        }
                    )

                    inspectorView(isBottom: true)
                        .frame(maxWidth: .infinity)
                        .frame(height: bottomH)
                        .background {
                            Rectangle()
                                .fill(Theme.macCanvas)
                                .shadow(color: .black.opacity(0.08), radius: 14, y: -4)
                                .allowsHitTesting(false)
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Motion.layout, value: showBottomDeck)
        }
        .onChange(of: sessionId) {
            escalateTarget = nil
            handOverProposal = nil
            MacLinkMenu.sessionId = sessionId
            navigation.clearInspectorTarget()
        }
        .onAppear { MacLinkMenu.sessionId = sessionId }
        .inspector(isPresented: trailingInspectorBinding) {
            inspectorView(isBottom: false)
                .inspectorColumnWidth(min: 270, ideal: 330, max: 480)
        }
        .toolbar {
            if thread == nil, (model.teamSupported || team.isSample), !otherMembers.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        ForEach(otherMembers) { m in
                            Button {
                                escalateTarget = m
                            } label: {
                                Label { Text("Hand Over to \(m.name)…") } icon: { AgentIcon(agent: m.id, size: 14) }
                            }
                        }
                    } label: {
                        Label("Hand Over", systemImage: "arrow.triangle.swap")
                    }
                    .help(Text("Turn this conversation into a Team thread and hand it over to another agent"))
                    .popover(item: $escalateTarget, arrowEdge: .bottom) { target in
                        MacEscalatePopover(
                            sessionId: sessionId,
                            fromAgent: summary?.agent ?? store.agent,
                            fromName: board.name(summary?.agent ?? store.agent),
                            title: store.title ?? summary?.displayTitle ?? String(localized: "Conversation"),
                            to: target
                        ) { newThreadID in
                            escalateTarget = nil
                            navigation.openThread(newThreadID)
                        } cancel: {
                            escalateTarget = nil
                        }
                    }
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    if navigation.showInspector && navigation.inspectorTab == .split {
                        withAnimation(Motion.layout) { navigation.showInspector = false }
                    } else {
                        navigation.openSplitView()
                    }
                } label: {
                    Label("双屏对话", systemImage: isBottomMode ? "rectangle.split.1x2" : "rectangle.split.2x1")
                }
                .help(Text(isBottomMode ? "上下双屏对话 (⌘⇧\\)" : "左右双屏对话 (⌘⇧\\)"))
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    withAnimation(Motion.layout) { navigation.showInspector.toggle() }
                } label: {
                    Label(
                        navigation.showInspector ? "关闭分屏" : "工作台面板",
                        systemImage: isBottomMode ? "rectangle.bottomhalf.inset.filled" : "sidebar.right"
                    )
                }
                .help(Text(navigation.showInspector ? "关闭工作台面板 (⌘⌥I)" : "打开工作台面板 (⌘⌥I · 竖屏自动上下分屏，横屏自动右侧分屏)"))
            }
        }
    }

    private func inspectorView(isBottom: Bool) -> some View {
        MacInspectorPanel(
            store: store,
            isBottomDocked: isBottom,
            onCommitChanges: { c in
                let paths = c.files.map { $0.relative(to: store.cwd) }.joined(separator: ", ")
                model.send(store, text: String(localized: "Commit the changes from your last turn: \(paths)"), images: [])
                MacToastCenter.shared.show(String(localized: "已让 Agent 提交改动"), systemImage: "checkmark.circle.fill")
            },
            onOpenQuota: { navigation.showQuota = true },
            onSwapSession: { nextId in openSession(nextId) }
        )
    }

    // MARK: - Minimal Team Thread Ribbon (only shown when this chat belongs to a Team thread)

    private func teamThreadRibbon(thread: TeamThread, board: TeamBoard) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "person.3.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                    if !compactHeader {
                        TeamRelayChain(thread: thread, board: board, compact: true)
                            .fixedSize()
                    }
                    Button("打开协作面板") { navigation.openThread(thread.id) }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 11)
                .frame(height: 30)
                .glassEffect(.regular.interactive(), in: .capsule)

                Spacer(minLength: 6)

                if !thread.merged, thread.handoff == nil, !board.members.filter({ $0.id != thread.holder }).isEmpty {
                    Menu {
                        ForEach(board.members.filter { $0.id != thread.holder }) { m in
                            Button("Hand Over to \(m.name)") {
                                handOverProposal = TeamHandover(thread: thread.id, to: m.id)
                            }
                        }
                    } label: {
                        Text("Hand Over")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 11)
                            .frame(height: 30)
                    }
                    .customLabelMenu()
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .popover(item: $handOverProposal, arrowEdge: .bottom) { h in
                        if let target = board.member(h.to) {
                            TeamHandoverPopover(thread: thread, to: target, fromName: thread.holder.map { board.name($0) }) { q, folder in
                                try await team.handOver(h.thread, to: h.to, question: q, folder: folder)
                                handOverProposal = nil
                                navigation.openThread(thread.id)
                            } cancel: { handOverProposal = nil }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
    }
}

/// Precision-machined draggable vertical split divider for Portrait Top/Bottom mode.
/// Hover illuminates the capsule pill and switches pointer to `resizeUpDown`; double-click resets to golden 42%.
private struct MacVerticalSplitHandle: View {
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    let onReset: () -> Void

    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Theme.bgRaised)
            Rectangle()
                .fill(hovering || dragging ? Theme.accent.opacity(0.45) : Theme.macHairline)
                .frame(height: hovering || dragging ? 1.5 : 1)
            Capsule()
                .fill(dragging ? Theme.accent : (hovering ? Theme.textSecondary.opacity(0.75) : Theme.textTertiary.opacity(0.35)))
                .frame(width: hovering || dragging ? 48 : 34, height: 3.5)
        }
        .frame(height: 11)
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(Motion.quick) { hovering = inside }
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    dragging = true
                    onDragChanged(value.translation.height)
                }
                .onEnded { _ in
                    dragging = false
                    onDragEnded()
                }
        )
        .onTapGesture(count: 2, perform: onReset)
        .help(Text("拖动调整上下分屏比例 · 双击重置为默认比例"))
    }
}

/// Promotes a standalone conversation into a Team thread and hands it over to another agent.
private struct MacEscalatePopover: View {
    let sessionId: String
    let fromAgent: String
    let fromName: String
    let title: String
    let to: TeamMember
    var done: (String) -> Void
    var cancel: () -> Void

    @State private var question = ""
    @State private var folder = ""
    @State private var needsFolder = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                AgentIcon(agent: fromAgent, size: 16)
                Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(Theme.accent)
                AgentIcon(agent: to.id, size: 16)
                Text("Hand “\(title)” to \(to.name)")
                    .font(.headline)
                    .lineLimit(1)
            }
            TextField("What should \(to.name) work on?", text: $question, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(.roundedBorder)
                .onSubmit(go)
            if needsFolder {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Folder on \(to.name)’s computer", text: $folder)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(go)
                    Text("\(to.name) works on another computer. Name the folder there that has this project; Leash remembers it.")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .transition(Motion.reveal)
            }
            Label {
                Text("Creates a Team thread from this conversation. \(fromName) writes a handoff note first, then \(to.name) picks up from it.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "doc.text")
            }
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Hand Over", action: go)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled(busy || (needsFolder && folder.trimmingCharacters(in: .whitespaces).isEmpty))
            }
        }
        .padding(16)
        .frame(width: 390)
        .animation(Motion.layout, value: needsFolder)
        .onAppear { folder = to.home ?? "" }
    }

    private func go() {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                let tid = try await TeamModel.shared.promoteAndHandOver(
                    sessionId: sessionId,
                    fromAgent: fromAgent,
                    to: to.id,
                    question: question,
                    folder: needsFolder ? folder.trimmingCharacters(in: .whitespaces) : nil
                )
                done(tid)
            } catch let e as BridgeError where e.code == BridgeError.needsFolder {
                needsFolder = true
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
