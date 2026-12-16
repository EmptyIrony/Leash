import SwiftUI

#if os(iOS)
/// The iPhone's top level when Team is available: Chats and Team as peer tabs, each with its own stack.
enum IOSTab: Hashable { case chats, team }

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path = NavigationPath()
    @State private var teamPath = NavigationPath()
    @State private var tab: IOSTab = .chats
    @State private var showSettings = false
    @State private var showNew = false
    @State private var showParallelRace = false
    @State private var gateDismissed = false
    @State private var showIgnition = false
    @State private var ignitionReplay = false
    @State private var ignitionHasRun = false
    @State private var pendingReplayIgnition = false
    @State private var bootGateWasShown = false
    /// Whether the last bridge kept Team threads: until this launch's bridge says (ready), the layout starts as it was
    /// instead of starting as one stack and switching to tabs a moment later.
    @AppStorage("teamTabs") private var lastTeamTabs = false

    private var showBootGate: Bool {
        !gateDismissed && model.tailnet.enabled && !model.bypassTailnetForTesting && model.isConfigured
    }

    /// Chats | Team tabs: the bridge keeps Team threads, or the sample board is on (Settings).
    private var teamAvailable: Bool {
        if TeamModel.shared.forcesSample { return true }
        return model.agents.isEmpty ? lastTeamTabs : model.teamSupported
    }

    var body: some View {
        ZStack {
            SpaceBackground()

            Group {
                if teamAvailable { tabs } else { chatsStack(inTabBar: false) }
            }
            .scaleEffect(showBootGate && !reduceMotion ? 0.96 : 1)
            .opacity(showBootGate ? 0 : 1)
            .allowsHitTesting(!showBootGate)
            .accessibilityHidden(showBootGate)

            if showBootGate {
                TailnetBootView(
                    isSettingsPresented: showSettings,
                    onOpenSettings: { showSettings = true },
                    onDismissGate: {
                        withAnimation(Motion.layout) { gateDismissed = true }
                    }
                )
                .transition(reduceMotion ? .opacity : .scale(scale: 1.04).combined(with: .opacity))
            }

            IOSToastOverlay()
                .zIndex(30)

            if showIgnition {
                IOSIgnitionOverlay(
                    agents: model.agents,
                    replayMode: ignitionReplay
                ) {
                    showIgnition = false
                    ignitionReplay = false
                }
                .zIndex(50)
            }
        }
        .animation(Motion.layout, value: showBootGate)
        .onChange(of: tab) { _, _ in Haptics.selection() }
        .sheet(isPresented: $showSettings, onDismiss: {
            if pendingReplayIgnition {
                pendingReplayIgnition = false
                ignitionReplay = true
                showIgnition = true
            }
        }) {
            SettingsView(onReplayIgnition: {
                pendingReplayIgnition = true
                showSettings = false
            })
        }
        .sheet(isPresented: $showNew) {
            NewSessionView { id in
                // One motion, like Messages: the chat is pushed in place under the sheet without animation,
                // then the sheet slides down to reveal it.
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { tab = .chats; path.append(id) }
                showNew = false
            }
            .sheetDetents([.medium, .large])
        }
        .sheet(isPresented: $showParallelRace) {
            IOSParallelRaceSheet { id in
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { tab = .chats; path.append(id) }
                showParallelRace = false
            }
            .sheetDetents([.large])
        }
        .onAppear {
            LeashSoundEngine.shared.warmUp()
            if !model.isConfigured {
                gateDismissed = true
                showSettings = true
            } else if !model.tailnet.enabled {
                gateDismissed = true
            } else if case .connected = model.tailnet.status {
                gateDismissed = true
            } else {
                bootGateWasShown = true
            }
            triggerColdBootIgnitionIfNeeded()
        }
        .onChange(of: model.openRequest, initial: true) { _, request in
            consumeOpenRequest(request)
        }
        .onChange(of: showBootGate) { _, gating in
            if gating { bootGateWasShown = true }
            if !gating {
                consumeOpenRequest(model.openRequest)
            }
        }
        .onChange(of: model.tailnet.enabled) { _, on in
            if !on { gateDismissed = true }
        }
        .onChange(of: model.isConfigured) { _, configured in
            if !configured { gateDismissed = true }
        }
        .onChange(of: model.teamSupported) { _, on in if !model.agents.isEmpty { lastTeamTabs = on } }
        .onChange(of: model.agents.isEmpty) { _, empty in if !empty { lastTeamTabs = model.teamSupported } }
    }

    /// The conversation list and the conversations pushed over it. In the tab bar a pushed conversation hides the
    /// tabs (its composer sits at the bottom edge).
    private func chatsStack(inTabBar: Bool) -> some View {
        NavigationStack(path: $path) {
            SessionListView(
                showSettings: $showSettings,
                showNew: $showNew,
                showRace: $showParallelRace,
                inTabBar: inTabBar
            )
                .navigationDestination(for: String.self) { id in
                    ChatView(store: model.store(for: id), openSession: { next in
                        // Replace, don't stack: Back from the other conversation returns to the list.
                        withAnimation(Motion.layout) { path = NavigationPath([next]) }
                    }, openTeamThread: inTabBar ? routeToThread : nil)
                    // Swapping the stack's only conversation for another (the banner above, a Bark tap, the Live
                    // Activity) keeps the same slot, so without this SwiftUI reuses the view and its @State: the
                    // composer's draft would follow into the other conversation. A new id leaves first (saving the
                    // draft under its own conversation) and opens the next one fresh.
                    .id(id)
                    .toolbar(inTabBar ? .hidden : .automatic, for: .tabBar)
                }
                .navigationDestination(for: FolderRoute.self) {
                    FolderSessionsView(route: $0)
                        .toolbar(inTabBar ? .hidden : .automatic, for: .tabBar)
                }
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: IOSTab.chats) {
                chatsStack(inTabBar: true)
            }
            Tab("Team", systemImage: "person.3", value: IOSTab.team) {
                teamStack
            }
            .badge(TeamModel.shared.board.needsYouCount)
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }

    /// The Team board, the threads pushed over it, and conversations opened from a thread (Back returns to it).
    private var teamStack: some View {
        NavigationStack(path: $teamPath) {
            IOSTeamHomeView(showSettings: $showSettings,
                            openThread: { teamPath.append(TeamThreadRoute(id: $0)) },
                            openSession: { teamPath.append($0) })
                .navigationDestination(for: TeamThreadRoute.self) { r in
                    IOSTeamThreadView(threadID: r.id, openSession: { teamPath.append($0) })
                        .id(r.id)
                        .toolbar(.hidden, for: .tabBar)
                }
                .navigationDestination(for: String.self) { id in
                    ChatView(store: model.store(for: id), openSession: { teamPath.append($0) }, openTeamThread: routeToThread)
                        .id(id)
                        .toolbar(.hidden, for: .tabBar)
                }
        }
    }

    private func consumeOpenRequest(_ request: OpenRequest?) {
        guard !showBootGate, let request else { return }
        ignitionHasRun = true
        model.openRequest = nil
        // a Team notification (leash://thread); without Team on screen there is nowhere to show it
        if let tid = request.threadId {
            if teamAvailable { routeToThread(tid) }
            return
        }
        route(to: request.sessionId)
    }

    /// A Bark tap or the Live Activity: show that conversation with the list under it, so Back always leads to the
    /// list and repeated taps never deepen the stack.
    private func route(to id: String) {
        showSettings = false
        showNew = false
        showParallelRace = false
        tab = .chats
        guard model.visibleSessionId != id else { return }
        if path.isEmpty {
            path.append(id)
        } else {
            withAnimation(Motion.layout) { path = NavigationPath([id]) }
        }
    }

    /// A thread from a Team notification, a conversation's Team strip or a new thread made from a conversation:
    /// the Team tab with that thread over the board.
    private func triggerColdBootIgnitionIfNeeded() {
        guard !ignitionHasRun, !showBootGate, !bootGateWasShown, model.isConfigured else { return }
        guard model.openRequest == nil else { ignitionHasRun = true; return }
        guard !model.bypassTailnetForTesting else { return }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        ignitionHasRun = true
        guard IOSIgnitionOverlay.isEnabled else { return }
        ignitionReplay = false
        showIgnition = true
    }

    private func routeToThread(_ id: String) {
        showSettings = false
        showNew = false
        showParallelRace = false
        tab = .team
        if teamPath.isEmpty {
            teamPath.append(TeamThreadRoute(id: id))
        } else {
            withAnimation(Motion.layout) { teamPath = NavigationPath([TeamThreadRoute(id: id)]) }
        }
    }
}
#endif

/// Connection status for toolbars: bridge glyph + a 7pt status dot.
struct ConnectionDot: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Image(systemName: "server.rack")
            .foregroundStyle(Theme.textPrimary)
            .overlay(alignment: .bottomTrailing) {
                Circle().fill(model.statusColor).frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Theme.bgBase, lineWidth: 1.5))
                    .offset(x: 3, y: 2)
            }
            .accessibilityLabel("Connection: " + model.statusText)
    }
}

/// Larger status pill (settings sheet).
struct ConnectionPill: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(model.statusColor).frame(width: 8, height: 8)
            Text(model.statusText).font(.caption.weight(.medium)).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Theme.hairline, in: Capsule())
    }
}

extension AppModel {
    var statusColor: Color {
        switch connection {
        case .connected:
            if !agents.isEmpty {
                if agents.allSatisfy(\.isReady) { return Theme.success }
                return agents.contains(where: \.isReady) ? Theme.attention : Theme.danger
            }
            return agentState == "ready" ? Theme.success : (agentState == "starting" ? Theme.attention : Theme.danger)
        case .connecting, .waiting: return Theme.attention
        case .failed: return Theme.danger
        case .idle: return Theme.textTertiary
        }
    }
    var statusText: String {
        let mac = macName.isEmpty ? "Bridge" : macName
        switch connection {
        case .connected:
            if agents.count > 1 {
                let ready = agents.filter(\.isReady).count
                return ready == agents.count ? String(localized: "\(mac) · \(ready) agents ready") : String(localized: "\(mac) · \(ready)/\(agents.count) agents ready")
            }
            switch agentState {
            case "ready": return String(localized: "\(mac) · agy ready")
            case "starting": return String(localized: "\(mac) · starting agy…")
            default: return String(localized: "\(mac) · agy down")
            }
        case .connecting: return String(localized: "Connecting…")
        case .waiting: return String(localized: "Reconnecting…")
        case .failed: return String(localized: "Not connected")
        case .idle: return String(localized: "Offline")
        }
    }
}
