import AppKit
import Observation
import SwiftUI

/// Leash for Mac: native macOS command center for AI coding agents.
@main
struct LeashMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared
    @State private var navigation = MacNavigation()

    init() {
        // a click on a notification (or its Allow / Deny) can arrive before any window: the delegate exists from launch
        LocalNotifier.shared.start()
    }

    var body: some Scene {
        Window("Leash", id: "main") {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                EmptyView()
            } else {
                MacRootView()
                    .environment(model)
                    .environment(navigation)
                    .onOpenURL { model.open($0) }
                    .frame(minWidth: 520, minHeight: 560)
                    .background { MainWindowOpener() }
            }
        }
        .defaultSize(width: 1100, height: 860)
        .commands {
            SidebarCommands()
            LeashCommands(model: model, navigation: navigation)
        }

        Settings {
            MacSettingsView()
                .environment(model)
        }
    }
}

/// Which tab the Team workspace shows.
enum TeamTab: String, Hashable, CaseIterable {
    case board, schedules, done
}

/// Where the Workspace Inspector / Split Deck docks: automatically Bottom on portrait screens and Right on landscape.
enum MacInspectorPlacement: String, CaseIterable, Hashable {
    case auto
    case bottom
    case trailing
}

enum MacSplitPane: String, Hashable {
    case primary
    case split
}

/// What the window shows, shared with the menu bar's commands, with browser-style Back / Forward history.
@Observable
@MainActor
final class MacNavigation {
    /// The sidebar selection: Team (`teamTag`), a Team thread (`threadTag(id)`), or a conversation (`sessionId`).
    var selection: String? {
        didSet {
            if selection == nil || Self.isTeamArea(selection) || Self.isUsage(selection) {
                focusedPane = .primary
            }
            guard !navigatingHistory, selection != oldValue else { return }
            if let oldValue {
                backStack.append(oldValue)
                if backStack.count > 40 { backStack.removeFirst() }
                forwardStack.removeAll()
            }
        }
    }
    var showNew = false
    /// Spotlight-style Quick Switcher & Command Bar (⌘K).
    var showQuickSwitcher = false
    /// Global Quota & Capacity sheet (⌘⇧Q).
    var showQuota = false
    /// Holographic Daily Debrief Receipt sheet (⌘⇧D).
    var showDailyReceipt = false
    /// Multi-Brain Parallel Race sheet (⌘⇧E).
    var showParallelRace = false
    var parallelRacePrompt = ""
    var parallelRaceWorkspace = "~"
    /// Incremented to replay the cold-boot Orbit Ignition sequence.
    var ignitionReplayTick = 0
    /// Native macOS Workspace Inspector / Split Deck (⌘⌥I): closed by default for maximum reading space.
    var showInspector = false {
        didSet { if !showInspector { focusedPane = .primary } }
    }
    var inspectorTab: MacInspectorTab = .changes {
        didSet { if inspectorTab != .split { focusedPane = .primary } }
    }
    var inspectorTarget: MacInspectorTarget?
    /// Preferred Inspector placement (Auto adapts live to portrait vs landscape window geometry).
    var inspectorPlacement: MacInspectorPlacement = {
        let raw = UserDefaults.standard.string(forKey: "macInspectorPlacement") ?? "auto"
        return MacInspectorPlacement(rawValue: raw) ?? .auto
    }() {
        didSet { UserDefaults.standard.set(inspectorPlacement.rawValue, forKey: "macInspectorPlacement") }
    }
    /// Live window dimensions reported by MacRootView to drive automatic portrait/landscape layout.
    var windowSize: CGSize = CGSize(width: 1100, height: 860)
    /// Height ratio of the Bottom Split Deck (persisted, default golden ~42%).
    var bottomSplitRatio: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "macBottomSplitRatio")
        return v > 0.2 ? CGFloat(v) : 0.42
    }() {
        didSet { UserDefaults.standard.set(Double(bottomSplitRatio), forKey: "macBottomSplitRatio") }
    }
    /// Optional second conversation pinned inside the Split tab (nil = auto-pick second session).
    var splitSessionId: String?
    /// Which split pane currently owns sidebar conversation clicks when Dual Split is active.
    var focusedPane: MacSplitPane = .primary

    /// True when two live conversations are currently displayed side-by-side / top-and-bottom.
    var isSplitActive: Bool {
        showInspector && inspectorTab == .split && selection != nil && !Self.isTeamArea(selection) && !Self.isUsage(selection)
    }

    func focusPane(_ pane: MacSplitPane) {
        let resolved: MacSplitPane = isSplitActive ? pane : .primary
        if focusedPane != resolved { focusedPane = resolved }
    }

    /// Open a conversation into whichever split pane is currently focused (swapping cleanly if already in the other pane).
    func openConversation(_ sessionId: String, fallbackSplitId: String? = nil) {
        guard isSplitActive else {
            focusedPane = .primary
            selection = sessionId
            return
        }
        let currentSplit = splitSessionId ?? fallbackSplitId
        if focusedPane == .split {
            if sessionId == selection {
                if let prevSplit = currentSplit, prevSplit != sessionId {
                    selection = prevSplit
                    splitSessionId = sessionId
                } else {
                    focusedPane = .primary
                }
            } else {
                splitSessionId = sessionId
            }
        } else {
            if sessionId == currentSplit, let prevPrimary = selection, prevPrimary != sessionId {
                splitSessionId = prevPrimary
                selection = sessionId
            } else {
                selection = sessionId
            }
        }
    }
    /// Incremented by ⌘⇧M to toggle live Voice Input in whichever composer is currently visible.
    var voiceToggleTick = 0
    /// File > New Thread… / New Schedule…: the Team view opens that sheet.
    var teamNew: TeamNewRequest?
    /// Active tab inside Team workspace.
    var teamTab: TeamTab = .board

    /// True when the window is tall/portrait or narrow enough that a top/bottom vertical split reads dramatically better.
    var isPortraitLayout: Bool {
        windowSize.height > windowSize.width * 1.02 || windowSize.width < 1020
    }

    /// Resolved placement honoring user preference or adapting automatically to portrait vs landscape.
    var effectiveInspectorPlacement: MacInspectorPlacement {
        switch inspectorPlacement {
        case .auto: return isPortraitLayout ? .bottom : .trailing
        case .bottom: return .bottom
        case .trailing: return .trailing
        }
    }

    func toggleInspectorDockPosition() {
        let next: MacInspectorPlacement = (effectiveInspectorPlacement == .bottom) ? .trailing : .bottom
        withAnimation(Motion.layout) {
            inspectorPlacement = next
            showInspector = true
        }
    }

    func openSplitView(sessionId: String? = nil) {
        if let sessionId { splitSessionId = sessionId }
        withAnimation(Motion.layout) {
            inspectorTab = .split
            showInspector = true
            focusedPane = .split
        }
    }

    private var backStack: [String] = []
    private var forwardStack: [String] = []
    @ObservationIgnored private var navigatingHistory = false

    static let teamTag = "leash.team"
    static let usageTag = "leash.usage"
    static let threadTagPrefix = "leash.thread:"

    static func isTeam(_ selection: String?) -> Bool { selection == teamTag }
    static func isUsage(_ selection: String?) -> Bool { selection == usageTag }
    static func threadTag(_ id: String) -> String { threadTagPrefix + id }
    static func threadID(from selection: String?) -> String? {
        guard let s = selection, s.hasPrefix(threadTagPrefix) else { return nil }
        return String(s.dropFirst(threadTagPrefix.count))
    }
    static func isTeamArea(_ selection: String?) -> Bool { isTeam(selection) || threadID(from: selection) != nil }

    var selectedThreadID: String? { Self.threadID(from: selection) }
    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    func select(_ target: String?) {
        selection = target
    }

    func goBack() {
        guard let prev = backStack.popLast() else { return }
        if let cur = selection { forwardStack.append(cur) }
        navigatingHistory = true
        selection = prev
        navigatingHistory = false
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        if let cur = selection { backStack.append(cur) }
        navigatingHistory = true
        selection = next
        navigatingHistory = false
    }

    func openTeam(tab: TeamTab = .board) {
        teamTab = tab
        if !Self.isTeamArea(selection) || tab != .board {
            selection = Self.teamTag
        }
    }

    func openUsage() {
        selection = Self.usageTag
    }

    func openThread(_ id: String) {
        if teamTab == .schedules { teamTab = .board }
        selection = Self.threadTag(id)
    }

    func closeThread() {
        if Self.threadID(from: selection) != nil {
            selection = Self.teamTag
        }
    }

    func inspectFile(_ path: String) {
        inspectorTarget = .file(path)
        if inspectorTab == .split { inspectorTab = .files }
        withAnimation(Motion.layout) { showInspector = true }
    }

    func inspectChanges(_ changes: TurnChanges) {
        inspectorTarget = .changes(changes)
        inspectorTab = .changes
        withAnimation(Motion.layout) { showInspector = true }
    }

    func clearInspectorTarget() {
        inspectorTarget = nil
    }

    func jumpToNextPending(in model: AppModel) {
        if let req = model.pending.values.sorted(by: { $0.key < $1.key }).first, let sid = req.sessionId {
            selection = sid
        } else if let t = TeamModel.shared.board.open.first(where: { $0.approval != nil }) {
            openThread(t.id)
        } else {
            MacToastCenter.shared.show(String(localized: "All caught up — no pending approvals"), systemImage: "checkmark.circle.fill", tint: Theme.success)
        }
    }
}

enum TeamNewRequest: Hashable { case thread, schedule }

struct LeashCommands: Commands {
    let model: AppModel
    let navigation: MacNavigation
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Conversation") {
                openWindow(id: "main")   // it may have been closed; Leash keeps running without it
                navigation.showNew = true
            }
            .keyboardShortcut("n")
            Button("Parallel Multi-Agent Race…") {
                openWindow(id: "main")
                navigation.parallelRacePrompt = ""
                navigation.showParallelRace = true
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            Button("New Thread…") { openTeam(.thread) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Schedule…") { openTeam(.schedule) }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Divider()
            Button("Quick Jump…") {
                openWindow(id: "main")
                withAnimation(Motion.quick) { navigation.showQuickSwitcher.toggle() }
            }
            .keyboardShortcut("k")
            Button("Voice Input") {
                openWindow(id: "main")
                navigation.voiceToggleTick += 1
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            Button(navigation.showInspector ? "Hide Split Panel" : "Show Split Panel") {
                withAnimation(Motion.layout) { navigation.showInspector.toggle() }
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            Button(navigation.effectiveInspectorPlacement == .bottom ? "Dock Panel to Right" : "Dock Panel to Bottom") {
                navigation.toggleInspectorDockPosition()
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
            Button("Split View (Dual Workspace)") {
                navigation.openSplitView()
            }
            .keyboardShortcut("\\", modifiers: [.command, .shift])
            Button("Browse Project Files") {
                withAnimation(Motion.layout) {
                    navigation.inspectorTab = .files
                    navigation.showInspector = true
                }
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            Divider()
            Button("Back") { navigation.goBack() }
                .keyboardShortcut("[")
                .disabled(!navigation.canGoBack)
            Button("Forward") { navigation.goForward() }
                .keyboardShortcut("]")
                .disabled(!navigation.canGoForward)
            Divider()
            Button("Next Pending Approval") {
                openWindow(id: "main")
                navigation.jumpToNextPending(in: model)
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            Button("Quota & Capacity") {
                openWindow(id: "main")
                navigation.showQuota = true
            }
            .keyboardShortcut("q", modifiers: [.command, .shift])
            Button("Token Usage & Cost") {
                openWindow(id: "main")
                navigation.openUsage()
            }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            Button("Daily Debrief Card") {
                openWindow(id: "main")
                navigation.showDailyReceipt = true
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Pin Ambient Floating Pill") {
                let pinned = MacAmbientPillController.shared.togglePinned()
                MacToastCenter.shared.show(
                    pinned ? String(localized: "Ambient pill pinned") : String(localized: "Ambient pill set to auto"),
                    systemImage: pinned ? "pin.fill" : "sparkles"
                )
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Refresh") {
                Task {
                    await model.refreshSessions()
                    await model.refreshQuota(force: true)
                    MacToastCenter.shared.show(String(localized: "Synced with bridge"), systemImage: "arrow.clockwise")
                }
            }
            .keyboardShortcut("r")
            Divider()
            // ⌘0 is the system's Actual Size (text zoom below), so Team and Schedules take Shift
            Button("Team") {
                openWindow(id: "main")
                navigation.openTeam(tab: .board)
            }
            .keyboardShortcut("0", modifiers: [.command, .shift])
            Button("Schedules") {
                openWindow(id: "main")
                navigation.openTeam(tab: .schedules)
            }
            .keyboardShortcut("9", modifiers: [.command, .shift])
            Button("Home Launchpad") {
                openWindow(id: "main")
                navigation.select(nil)
            }
            // temporary: try the board on its sample without agents (TeamModel.forcesSample)
            Toggle("Sample Team Board", isOn: Binding(get: { TeamModel.shared.forcesSample }, set: { on in
                withAnimation(Motion.layout) { TeamModel.shared.forcesSample = on }
                if on { openWindow(id: "main"); navigation.selection = MacNavigation.teamTag }
            }))
        }
        // View menu: the transcript's and the composer's text size, as in Safari, Mail and Notes
        CommandGroup(after: .toolbar) {
            Button("Bigger Text") { MacTextScale.shared.zoomIn() }
                .keyboardShortcut("=")
            Button("Smaller Text") { MacTextScale.shared.zoomOut() }
                .keyboardShortcut("-")
            Button("Actual Size") { MacTextScale.shared.reset() }
                .keyboardShortcut("0")
            Divider()
        }
    }
}

extension LeashCommands {
    /// Team, with a new thread's or schedule's sheet open.
    fileprivate func openTeam(_ what: TeamNewRequest) {
        openWindow(id: "main")
        navigation.openTeam(tab: what == .schedule ? .schedules : .board)
        navigation.teamNew = what
    }
}

/// Hands the window's own "open" action to the app delegate, which has to bring the window back after it was closed.
private struct MainWindowOpener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear.onAppear { MacAppDelegate.openMainWindow = { openWindow(id: "main") } }
    }
}

@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    static var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let model = AppModel.shared
        model.refreshActivity()
        model.startPresenceClock()
        LeashSoundEngine.shared.warmUp()
        trackDockBadge()
        trackOpenRequests()
        MacLinkMenu.install()
        // "in front" needs an open window: hear about it coming and going (after the change has happened)
        for name in [NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in AppModel.shared.refreshActivity() }
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) { AppModel.shared.refreshActivity() }
    func applicationDidResignActive(_ notification: Notification) { AppModel.shared.refreshActivity() }

    /// Leash watches agents and posts notifications, like Mail or Messages: closing the window leaves it running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A click on the Dock icon (or a notification) with the window closed brings it back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Self.openMainWindow?() }
        return true
    }

    /// The Dock icon counts the requests waiting for an answer, also while the window is closed.
    private func trackDockBadge() {
        let waiting = withObservationTracking {
            AppModel.shared.pending.count
        } onChange: {
            Task { @MainActor [weak self] in self?.trackDockBadge() }
        }
        NSApp.dockTile.badgeLabel = waiting > 0 ? String(waiting) : nil
    }

    /// A notification click asks for a conversation (AppModel.openRequest); with the window closed nobody is there
    /// to show it, so the window comes back first and picks the request up as it appears.
    private func trackOpenRequests() {
        let request = withObservationTracking {
            AppModel.shared.openRequest
        } onChange: {
            Task { @MainActor [weak self] in self?.trackOpenRequests() }
        }
        if request != nil, !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { Self.openMainWindow?() }
    }
}
