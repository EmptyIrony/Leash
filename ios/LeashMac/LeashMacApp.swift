import AppKit
import Observation
import SwiftUI

/// Leash for Mac: the iPhone app's model and views in a window. A sidebar of conversations, the chat beside it,
/// Settings in its own window, and the usual menu commands. The look is Leash's own on both; the behaviour here is
/// the Mac's (pointer, keyboard, menus, a title bar).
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
            MacRootView()
                .environment(model)
                .environment(navigation)
                .onOpenURL { model.open($0) }
                .frame(minWidth: 740, minHeight: 520)
                .background { MainWindowOpener() }
        }
        .defaultSize(width: 1280, height: 800)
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

/// What the window shows, shared with the menu bar's commands.
@Observable
@MainActor
final class MacNavigation {
    /// The sidebar selection: Team (`teamTag`), a Team thread (`threadTag(id)`), or a conversation (`sessionId`).
    var selection: String?
    var showNew = false
    /// File > New Thread… / New Schedule…: the Team view opens that sheet.
    var teamNew: TeamNewRequest?
    /// Active tab inside Team workspace.
    var teamTab: TeamTab = .board

    static let teamTag = "leash.team"
    static let threadTagPrefix = "leash.thread:"

    static func isTeam(_ selection: String?) -> Bool { selection == teamTag }
    static func threadTag(_ id: String) -> String { threadTagPrefix + id }
    static func threadID(from selection: String?) -> String? {
        guard let s = selection, s.hasPrefix(threadTagPrefix) else { return nil }
        return String(s.dropFirst(threadTagPrefix.count))
    }
    static func isTeamArea(_ selection: String?) -> Bool { isTeam(selection) || threadID(from: selection) != nil }

    var selectedThreadID: String? { Self.threadID(from: selection) }

    func openTeam(tab: TeamTab = .board) {
        teamTab = tab
        if !Self.isTeamArea(selection) || tab != .board {
            selection = Self.teamTag
        }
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
            Button("New Thread…") { openTeam(.thread) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Schedule…") { openTeam(.schedule) }
                .keyboardShortcut("n", modifiers: [.command, .option])
        }
        CommandGroup(after: .sidebar) {
            Button("Refresh") { Task { await model.refreshSessions() } }
                .keyboardShortcut("r")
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
        let model = AppModel.shared
        model.refreshActivity()
        model.startPresenceClock()
        trackDockBadge()
        trackOpenRequests()
        trackTeamAlerts()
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

    /// A hand-over or a thread that waits for you posts a notification while Leash is not in front (TeamAlerts).
    private func trackTeamAlerts() {
        _ = withObservationTracking {
            AppModel.shared.teamBoard
        } onChange: {
            Task { @MainActor [weak self] in self?.trackTeamAlerts() }
        }
        TeamAlerts.shared.update()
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
