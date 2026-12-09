import AppKit
import CoreGraphics

/// Whether someone is at this Mac to see what Leash posts: the screen is unlocked and awake, no screen saver runs, and
/// this login is the one on the console (not switched away from). Otherwise the alerts go to the phone: its own Leash,
/// or Bark through the bridge. Idle input doesn't count: someone reading a long reply is still there.
///
/// The session dictionary is read on every check (the presence clock asks every 15 s). The lock, sleep and screen
/// saver notifications only make a change take effect at once; the lock ones are not documented API, so if one never
/// arrives the clock still catches it.
@MainActor
final class DeskPresence {
    static let shared = DeskPresence()

    private var locked = false
    private var screensAsleep = false
    private var screenSaver = false
    private var started = false

    var isPresent: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let isLocked = session?["CGSSessionScreenIsLocked"] as? Bool ?? locked
        let onConsole = session?[kCGSessionOnConsoleKey] as? Bool ?? true
        return !isLocked && onConsole && !screensAsleep && !screenSaver
    }

    /// Hear about the screen locking, sleeping or switching users; `changed` runs after each.
    func start(changed: @escaping @MainActor () -> Void) {
        guard !started else { return }
        started = true
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ apply: @escaping @MainActor (DeskPresence) -> Void) {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in apply(DeskPresence.shared); changed() }
            }
        }
        on(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.locked = true }
        on(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.locked = false }
        on(distributed, Notification.Name("com.apple.screensaver.didstart")) { $0.screenSaver = true }
        on(distributed, Notification.Name("com.apple.screensaver.didstop")) { $0.screenSaver = false }
        on(workspace, NSWorkspace.screensDidSleepNotification) { $0.screensAsleep = true }
        on(workspace, NSWorkspace.screensDidWakeNotification) { $0.screensAsleep = false }
        on(workspace, NSWorkspace.sessionDidResignActiveNotification) { _ in }
        on(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { _ in }
    }
}
