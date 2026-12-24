import SwiftUI

/// The main macOS window: dedicated high-performance sidebar beside the active workspace (Projects / Launchpad / Chat / Team),
/// topped with Spotlight-style Quick Switcher (⌘K), browser-style Back/Forward navigation, and floating Toast feedback.
struct MacRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var showIgnition = false
    private static var didPlayColdIgnition = false

    var body: some View {
        @Bindable var navigation = navigation
        @Bindable var projects = navigation.projects
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MacSidebarView(
                onOpenSwitcher: { withAnimation(Motion.quick) { navigation.showQuickSwitcher = true } },
                onOpenQuota: { navigation.showQuota = true }
            )
            .navigationSplitViewColumnWidth(min: 204, ideal: 226, max: 300)
        } detail: {
            NavigationStack(path: $projects.path) {
                detail
                    .macProjectDestinations()
                    .toolbar {
                        if (navigation.canGoBack || navigation.canGoForward) && navigation.selectedThreadID == nil {
                            ToolbarItemGroup(placement: .navigation) {
                                Button { navigation.goBack() } label: {
                                    Label("Back", systemImage: "chevron.left")
                                }
                                .disabled(!navigation.canGoBack)
                                .help(Text("Back (⌘[)"))

                                Button { navigation.goForward() } label: {
                                    Label("Forward", systemImage: "chevron.right")
                                }
                                .disabled(!navigation.canGoForward)
                                .help(Text("Forward (⌘])"))
                            }
                        }
                    }
            }
        }
        .macProjectsPages(navigation.projects, navigation: navigation)
        .sheet(isPresented: $navigation.showNew) {
            MacNewSessionSheet { id in
                navigation.showNew = false
                navigation.openConversation(id)
            }
        }
        .sheet(isPresented: $navigation.showQuota) {
            QuotaSheet()
        }
        .sheet(isPresented: $navigation.showDailyReceipt) {
            MacDailyReceiptSheet()
        }
        .sheet(isPresented: $navigation.showParallelRace) {
            MacParallelRaceSheet(
                initialPrompt: navigation.parallelRacePrompt,
                initialWorkspace: navigation.parallelRaceWorkspace,
                onAdopt: { sessionId in
                    navigation.showParallelRace = false
                    navigation.select(sessionId)
                },
                onDismiss: {
                    navigation.showParallelRace = false
                }
            )
        }
        .overlay {
            ZStack {
                if navigation.showQuickSwitcher {
                    MacQuickSwitcher(
                        isPresented: $navigation.showQuickSwitcher,
                        onOpenQuota: { navigation.showQuota = true }
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                }
            }
            .animation(Motion.quick, value: navigation.showQuickSwitcher)
            .zIndex(50)
        }
        .overlay {
            MacToastOverlay()
                .zIndex(60)
        }
        .overlay {
            if showIgnition {
                MacIgnitionOverlay(agents: model.agents) {
                    showIgnition = false
                }
                .id(navigation.ignitionReplayTick)
                .zIndex(80)
            }
        }
        .onAppear {
            MacAmbientPillController.shared.bind(model: model) { sid in
                navigation.openOwner(ofSession: sid)
            }
            let isTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            if !isTest, !Self.didPlayColdIgnition {
                Self.didPlayColdIgnition = true
                if MacIgnitionOverlay.isEnabled {
                    showIgnition = true
                }
            }
        }
        .onChange(of: navigation.ignitionReplayTick) { _, _ in
            showIgnition = true
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { sz in
            if abs(navigation.windowSize.width - sz.width) >= 1 || abs(navigation.windowSize.height - sz.height) >= 1 {
                navigation.windowSize = sz
            }
        }
        .onChange(of: navigation.showInspector) { _, open in
            // Only auto-collapse the left sidebar when forcing a Right Side inspector on a narrow window.
            // In Portrait Bottom Split mode, sidebar + top/bottom deck can coexist comfortably!
            if open && navigation.effectiveInspectorPlacement == .trailing && navigation.windowSize.width < 1080 && columnVisibility != .detailOnly {
                withAnimation(Motion.layout) { columnVisibility = .detailOnly }
            }
        }
        .onChange(of: model.openRequest, initial: true) { _, request in consume(request) }
    }

    @ViewBuilder private var detail: some View {
        if MacNavigation.isProjectsArea(navigation.selection) {
            MacProjectsArea(state: navigation.projects)
        } else if MacNavigation.isTeamArea(navigation.selection) {
            TeamView()
        } else if MacNavigation.isUsage(navigation.selection) {
            MacUsageWorkspaceView()
        } else if let id = navigation.selection {
            // one chat view across the selection: a switch hands it the next conversation (ChatView.switchConversation)
            // rather than rebuilding the toolbar, the composer and the window's layout around it
            MacChatHostView(sessionId: id, openSession: { navigation.select($0) })
        } else {
            MacWelcomeView(
                onOpenSwitcher: { withAnimation(Motion.quick) { navigation.showQuickSwitcher = true } },
                onOpenQuota: { navigation.showQuota = true }
            )
            .navigationTitle("Leash")
            .navigationSubtitle(model.statusText)
        }
    }

    /// A notification click or a leash://session (leash://thread, leash://project) link: show that conversation (Team
    /// thread, project). The Projects window takes the projects while it is open.
    private func consume(_ request: OpenRequest?) {
        guard let request, request.projectId == nil || !MacAppDelegate.projectsWindowIsUp else { return }
        model.openRequest = nil
        navigation.showNew = false
        navigation.showQuickSwitcher = false
        if let project = request.projectId {
            navigation.openProject(project, task: request.taskId)
        } else if let thread = request.threadId {
            navigation.openThread(thread)
        } else {
            navigation.select(request.sessionId)
        }
    }
}
