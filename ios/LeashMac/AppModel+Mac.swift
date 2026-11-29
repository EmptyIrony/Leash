import Foundation

/// What the iPhone app ties to its scene phase and to iOS suspending it, as it is on a Mac: the app keeps running
/// whether or not it is in front, so there is nothing to keep alive and nothing to close before a suspension.
extension AppModel {
    /// Leash came to the front or went behind another app. Behind, it posts its own notifications (LocalNotifier).
    func appActiveChanged(_ active: Bool) {
        sceneActive = active
        updatePresence()
        guard active else { return }
        foreground()
        notifier.refresh()
        // back to the chat a turn finished in: that counts as opening it (a notification click that brought the app
        // forward to another conversation hasn't shown this one)
        if let sid = visibleSessionId, openRequest == nil { markSeen(sid) }
    }

    /// The bridge holds Bark pushes to the phone back only for a client that is on screen. A Mac counts while Leash
    /// is in front and someone is using the Mac; left alone with Leash in front, it must not keep the phone quiet.
    func updatePresence() {
        link.visible = sceneActive && Platform.userIsPresent
    }

    /// Nothing tells an app that its user walked away: look every few seconds.
    func startPresenceClock() {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                self?.updatePresence()
            }
        }
    }

    /// A Mac app is never suspended: the connection (and a tailnet node) can always run.
    var connectionWanted: Bool { true }

    /// On iPhone this holds a background task around work the system woke the app for. Nothing to hold here.
    func backgroundWork<T>(_ body: () async -> T) async -> T {
        await body()
    }
}
