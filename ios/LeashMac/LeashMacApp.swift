import AppKit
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
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1120, height: 760)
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

/// What the window shows, shared with the menu bar's commands.
@Observable
@MainActor
final class MacNavigation {
    /// The conversation in the detail column.
    var selection: String?
    var showNew = false
}

struct LeashCommands: Commands {
    let model: AppModel
    let navigation: MacNavigation

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Conversation") { navigation.showNew = true }
                .keyboardShortcut("n")
        }
        CommandGroup(after: .sidebar) {
            Button("Refresh") { Task { await model.refreshSessions() } }
                .keyboardShortcut("r")
        }
    }
}

@MainActor
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        model.appActiveChanged(NSApp.isActive)
        model.startPresenceClock()
    }

    func applicationDidBecomeActive(_ notification: Notification) { AppModel.shared.appActiveChanged(true) }
    func applicationDidResignActive(_ notification: Notification) { AppModel.shared.appActiveChanged(false) }
}
