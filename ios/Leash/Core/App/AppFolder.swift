import Foundation

/// Where the app keeps its files (not its preferences).
enum AppFolder {
    /// On a Mac this app's folder in Application Support, which it shares with every other app and with other copies of
    /// Leash (a test build has its own bundle id). On an iPhone Application Support is the app's own already.
    static func support() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        #if os(macOS)
        let own = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        return own
        #else
        return base
        #endif
    }

    static let name = Bundle.main.bundleIdentifier ?? "dev.leash.personal" + debugSuffix

    /// For names that do not depend on the bundle id (the Keychain's, the temporary folder's): a Debug build on a Mac, which
    /// the unit tests run in too, must not share them with the installed app. Its bundle id ends the same way.
    #if DEBUG && os(macOS)
    static let debugSuffix = ".debug"
    #else
    static let debugSuffix = ""
    #endif
}
