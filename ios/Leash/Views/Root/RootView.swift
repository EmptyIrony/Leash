import SwiftUI

#if os(iOS)
/// The iPhone's top level: peer tabs, each with its own stack. Team is there when it is available.
enum IOSTab: Hashable { case projects, chats, team }

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path = NavigationPath()
    @State private var teamPath = NavigationPath()
    @State private var projectsNav = IOSProjectsNavigator()
    @State private var tab: IOSTab = .projects
    @State private var showSettings = false
    @State private var showNew = false
    @State private var showParallelRace = false
    @State private var gateDismissed = false
    @State private var showIgnition = false
    @State private var ignitionHasRun = false
    @State private var pendingReplayIgnition = false
    @State private var bootGateWasShown = false
    /// Whether the last bridge kept Team threads: until this launch's bridge says (ready), the tabs start as they were
    /// instead of Team joining them a moment later.
    @AppStorage("teamTabs") private var lastTeamTabs = false

    private var showBootGate: Bool {
        !gateDismissed && model.tailnet.enabled && !model.bypassTailnetForTesting && model.isConfigured
    }

    /// The Team tab: the bridge keeps Team threads, or the sample board is on (Settings).
    private var teamAvailable: Bool {
        if TeamModel.shared.forcesSample { return true }
        return model.agents.isEmpty ? lastTeamTabs : model.teamSupported
    }

    // Split into pieces so the type checker stays fast.
    var body: some View {
        sheets(layers)
        .onAppear {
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
        .onChange(of: teamAvailable) { _, there in if !there, tab == .team { tab = .projects } }
    }

    private var layers: some View {
        ZStack {
            SpaceBackground()

            tabs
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

            IOSProjectFeedback()

            IOSToastOverlay()
                .zIndex(30)

            if showIgnition {
                IOSIgnitionOverlay(agents: model.agents) {
                    showIgnition = false
                }
                .zIndex(50)
            }
        }
        .animation(Motion.layout, value: showBootGate)
        .onChange(of: tab) { _, _ in Haptics.selection() }
    }

    private func sheets<Content: View>(_ content: Content) -> some View {
        content
        .sheet(isPresented: $showSettings, onDismiss: {
            if pendingReplayIgnition {
                pendingReplayIgnition = false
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
        .sheet(item: $projectsNav.file) { f in FileViewer(path: f.path, agent: f.agent, sessionId: f.sessionId) }
    }

    /// The conversation list and the conversations pushed over it. A pushed conversation hides the tabs (its composer
    /// sits at the bottom edge).
    private var chatsStack: some View {
        NavigationStack(path: $path) {
            SessionListView(
                showSettings: $showSettings,
                showNew: $showNew,
                showRace: $showParallelRace
            )
                .navigationDestination(for: String.self) { id in
                    ChatView(store: model.store(for: id), openSession: { next in
                        // Replace, don't stack: Back from the other conversation returns to the list.
                        withAnimation(Motion.layout) { path = NavigationPath([next]) }
                    }, openTeamThread: teamAvailable ? routeToThread : nil)
                    // Swapping the stack's only conversation for another (the banner above, a Bark tap, the Live
                    // Activity) keeps the same slot, so without this SwiftUI reuses the view and its @State: the
                    // composer's draft would follow into the other conversation. A new id leaves first (saving the
                    // draft under its own conversation) and opens the next one fresh.
                    .id(id)
                    .toolbar(.hidden, for: .tabBar)
                }
                .navigationDestination(for: FolderRoute.self) {
                    FolderSessionsView(route: $0)
                        .toolbar(.hidden, for: .tabBar)
                }
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Projects", systemImage: "point.3.filled.connected.trianglepath.dotted", value: IOSTab.projects) {
                IOSProjectsStack(nav: projectsNav, showSettings: $showSettings, openChats: { tab = .chats },
                                 openTeamThread: teamAvailable ? routeToThread : nil)
            }
            .badge(ProjectsModel.shared.waitingCount)
            Tab("Chats", systemImage: "bubble.left.and.bubble.right", value: IOSTab.chats) {
                chatsStack
            }
            if teamAvailable {
                Tab("Team", systemImage: "person.3", value: IOSTab.team) {
                    teamStack
                }
                .badge(TeamModel.shared.board.needsYouCount)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        // for project notes in the other tabs' conversations; the Projects stack sets its own
        .environment(\.projectRouter, projectsRouter)
    }

    /// From a conversation in Chats or Team to its project, in the Projects tab.
    private var projectsRouter: ProjectRouter {
        ProjectRouter(
            openProject: { id in routeToProject(id) },
            openTask: { id, task in routeToProject(id, task: task) },
            openReport: { id, report in
                routeToProject(id)
                projectsNav.openReport(id, report)
            },
            openNotes: { id in routeToProject(id, segment: .notes) },
            openSession: { sid in route(to: sid) },
            openFile: { path, agent, sid in projectsNav.file = IOSProjectFile(path: path, agent: agent, sessionId: sid) }
        )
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
        if let project = request.projectId {
            routeToProject(project, task: request.taskId)
            return
        }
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
        // on screen already, maybe in another tab: a project's coordinator, a task's conversation, a Team thread's
        guard model.visibleSessionId != id else { return }
        tab = .chats
        if path.isEmpty {
            path.append(id)
        } else {
            withAnimation(Motion.layout) { path = NavigationPath([id]) }
        }
    }

    /// A Projects notification, or a project's note in a conversation: the Projects tab with that project (and task) over
    /// Home.
    private func routeToProject(_ id: String, task: String? = nil, segment: IOSProjectSegment? = nil) {
        showSettings = false
        showNew = false
        showParallelRace = false
        projectsNav.showsNew = false
        projectsNav.file = nil
        ProjectTaskPresenter.shared.closeSheet()
        tab = .projects
        projectsNav.go(to: id, task: task, segment: segment)
    }

    private func triggerColdBootIgnitionIfNeeded() {
        guard !ignitionHasRun, !showBootGate, !bootGateWasShown, model.isConfigured else { return }
        guard model.openRequest == nil else { ignitionHasRun = true; return }
        guard !model.bypassTailnetForTesting else { return }
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        ignitionHasRun = true
        guard IOSIgnitionOverlay.isEnabled else { return }
        showIgnition = true
    }

    /// A thread from a Team notification, a conversation's Team strip or a new thread made from a conversation:
    /// the Team tab with that thread over the board.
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
