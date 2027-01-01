import Foundation

/// Keeps a Debug build, which is also what the unit tests run in, away from the data of the installed app. The build has a
/// bundle id of its own (target LeashMac, configuration Debug): macOS keeps preferences, caches, saved windows and
/// permissions by it, and Leash its files (`AppFolder`). What does not go by the bundle id has `AppFolder.debugSuffix`.
enum MacDebugData {
    /// In the preferences while they are those of a test run, also when it was cut off.
    static let testsKey = "writtenByTests"

    #if DEBUG
    private static let isDebug = true
    #else
    private static let isDebug = false
    #endif

    /// For the very first line of the app: nothing may have been read or written before. Ends the process when it would use
    /// the installed app's data; a test run fails with that. Every test run starts with empty preferences, and so does the
    /// first start by hand after one.
    static func startUp() {
        let inUnitTests = MacLocalHome.inUnitTests
        if let reason = refusal(bundleId: Bundle.main.bundleIdentifier, isDebug: isDebug, inUnitTests: inUnitTests) {
            FileHandle.standardError.write(Data("Leash does not start: \(reason)\n".utf8))
            exit(EXIT_FAILURE)
        }
        #if DEBUG
        let defaults = UserDefaults.standard
        if inUnitTests || defaults.bool(forKey: testsKey) { defaults.removePersistentDomain(forName: AppFolder.name) }
        if inUnitTests { defaults.set(true, forKey: testsKey) }
        #endif
    }

    /// Why a build must not run; nil when it may.
    static func refusal(bundleId: String?, isDebug: Bool, inUnitTests: Bool) -> String? {
        if isDebug, bundleId?.hasSuffix(".debug") != true {
            return "the bundle id of a Debug build has to end in .debug, or it would use the installed app's data. It is \(bundleId ?? "missing")."
        }
        if !isDebug, inUnitTests { return "unit tests need a Debug build. This one uses the installed app's data." }
        return nil
    }
}
