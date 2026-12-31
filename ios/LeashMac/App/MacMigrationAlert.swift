import AppKit

/// Tells the user when the earlier version's data did not come along, or not all of it: an app without a bridge, drafts
/// and waiting messages must not look as if they were lost.
@MainActor
enum MacMigrationAlert {
    static func showIfNeeded() {
        guard let outcome = MacContainerMigration.atLaunch, let text = text(for: outcome) else { return }
        // after the windows are up
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Your data from the earlier version is not here yet")
            alert.informativeText = text
            alert.addButton(withTitle: String(localized: "Try Again"))
            alert.addButton(withTitle: String(localized: "Later"))
            if case .incomplete = outcome { alert.addButton(withTitle: String(localized: "Don’t Ask Again")) }
            NSApp.activate()
            switch alert.runModal() {
            case .alertFirstButtonReturn: startAgain()
            case .alertThirdButtonReturn: MacContainerMigration.own?.finish()
            default: break
            }
        }
    }

    static func text(for outcome: MacContainerMigration.Outcome) -> String? {
        switch outcome {
        case .doneBefore, .nothingToMove, .moved: return nil
        case .otherCopyOpen:
            return String(localized: "Another copy of Leash is open. Quit it, then try again: your bridge, settings, drafts and unsent messages come along.")
        case .incomplete(let failed):
            guard !failed.contains(where: { $0.part == .everything }) else {
                return String(localized: "Leash could not read your bridge, settings, drafts and unsent messages. They are not lost. Try again, and allow access if macOS asks.")
            }
            let missing = failed.map { name($0.part) }.formatted(.list(type: .and))
            return String(localized: "Missing: \(missing). The earlier version’s data is still in place.")
        }
    }

    private static func name(_ part: MacContainerMigration.Part) -> String {
        switch part {
        case .everything, .preferences: String(localized: "settings and drafts")
        case .messages: String(localized: "unsent messages")
        case .tailscale: String(localized: "the built-in Tailscale login")
        case .files: String(localized: "the voice model")
        case .workspace: String(localized: "the local workspace settings")
        case .windows: String(localized: "window positions")
        }
    }

    /// The app has read its settings by now, and macOS asks again only after a new start.
    private static func startAgain() {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        // -n: `open` would only bring another copy to the front
        shell.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open -n "$2""#, "sh", "\(getpid())", Bundle.main.bundlePath]
        do { try shell.run() } catch { return NSSound.beep() }
        NSApp.terminate(nil)
    }
}
