import AppKit
import CoreGraphics

/// Whether someone is at this Mac to see what Leash posts: the screen is unlocked and awake, no screen saver runs, and
/// this login is the one on the console (not switched away from). Otherwise the alerts go to the phone: its own Leash,
/// or Bark through the bridge. Idle input doesn't count: someone reading a long reply is still there.
///
/// Every check asks the system as it is now (the presence clock asks every 15 s), so a missed notification can't leave
/// it stuck on "away". The lock, sleep and screen saver notifications only make a change take effect at once.
@MainActor
final class DeskPresence {
    static let shared = DeskPresence()

    private var started = false

    var isPresent: Bool { reasonAway == nil }

    /// Why nobody counts as here (nil: someone is), for the bridge's log and Settings.
    var reasonAway: String? {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        // the lock key is only in the dictionary while locked
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { return "locked" }
        if session?[kCGSessionOnConsoleKey] as? Bool == false { return "another user" }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return "display asleep" }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "com.apple.ScreenSaver.Engine" }) {
            return "screen saver"
        }
        return nil
    }

    /// Hear about the screen locking, sleeping or switching users; `changed` runs after each.
    func start(changed: @escaping @MainActor () -> Void) {
        guard !started else { return }
        started = true
        let names: [(NotificationCenter, Notification.Name)] = [
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked")),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screensaver.didstart")),
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screensaver.didstop")),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidResignActiveNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidBecomeActiveNotification),
        ]
        for (center, name) in names {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                // the session dictionary can lag the notification by a moment: look again shortly after
                Task { @MainActor in
                    changed()
                    try? await Task.sleep(for: .seconds(1))
                    changed()
                }
            }
        }
    }
}
