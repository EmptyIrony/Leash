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
                    .background { MacWindowReader { MacAppDelegate.mainWindow = $0 } }
            }
        }
        .defaultSize(width: 1100, height: 860)
        .commands {
            SidebarCommands()
            LeashCommands(model: model, navigation: navigation)
        }

        Window("Projects", id: MacProjectsState.windowID) {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                EmptyView()
            } else {
                MacProjectsWindow()
                    .environment(model)
                    .environment(navigation)
                    .onOpenURL { model.open($0) }
                    .frame(minWidth: 520, minHeight: 560)
                    .background { MainWindowOpener() }
                    .background { MacWindowReader { MacAppDelegate.projectsWindow = $0 } }
            }
        }
        // tall: made for a portrait monitor. The system brings its frame and screen back
        .defaultSize(width: 820, height: 1180)

        Settings {
            MacSettingsView()
                .environment(model)
        }
    }
}

/// Hands the window's own "open" action to the app delegate, which has to bring the window back after it was closed.
private struct MainWindowOpener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear.onAppear { MacAppDelegate.openMainWindow = { openWindow(id: "main") } }
    }
}

/// Tells which window a view landed in.
private struct MacWindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    final class Reader: NSView {
        var found: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found?(window) }
        }
    }

    func makeNSView(context: Context) -> Reader {
        let v = Reader(frame: .zero)
        v.found = found
        return v
    }

    func updateNSView(_ nsView: Reader, context: Context) { nsView.found = found }
}

@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    static var openMainWindow: (() -> Void)?
    static weak var mainWindow: NSWindow?
    static weak var projectsWindow: NSWindow?

    /// The separate Projects window is on screen: a project asked for from outside opens there.
    static var projectsWindowIsUp: Bool { projectsWindow?.isVisible == true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let model = AppModel.shared
        model.refreshActivity()
        model.startPresenceClock()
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

    /// The Dock icon counts what waits for the user, also while the window is closed: requests, and the project tasks
    /// that wait for something else (a decision, a failure).
    private func trackDockBadge() {
        let waiting = withObservationTracking {
            let tasks = AppModel.shared.projectsBoard?.projects.flatMap(\.tasks) ?? []
            return AppModel.shared.pending.count + tasks.filter { $0.needsYou && $0.wait?.requestKey == nil }.count
        } onChange: {
            Task { @MainActor [weak self] in self?.trackDockBadge() }
        }
        NSApp.dockTile.badgeLabel = waiting > 0 ? String(waiting) : nil
    }

    /// A notification click asks for a conversation (AppModel.openRequest); with the window closed nobody is there
    /// to show it, so the window comes back first and picks the request up as it appears. A project goes to the Projects
    /// window when that is open.
    private func trackOpenRequests() {
        let request = withObservationTracking {
            AppModel.shared.openRequest
        } onChange: {
            Task { @MainActor [weak self] in self?.trackOpenRequests() }
        }
        guard let request else { return }
        if request.projectId != nil, Self.projectsWindowIsUp {
            Self.projectsWindow?.makeKeyAndOrderFront(nil)
        } else if Self.mainWindow?.isVisible != true {
            Self.openMainWindow?()
        }
    }
}
