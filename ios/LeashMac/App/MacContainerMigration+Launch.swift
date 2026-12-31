import AppKit
import OSLog

extension MacContainerMigration {
    /// What came of it at this start; nil when it had no business here.
    private(set) static var atLaunch: Outcome?

    /// For the very first line of the app: nothing may have read a preference before.
    static func runAtLaunch() {
        let process = ProcessInfo.processInfo
        // a test must not touch the user's data; nor does a copy that is itself in a sandbox have anything to do here
        guard !MacLocalHome.inUnitTests, !process.arguments.contains("-leash-test-host"),
              process.environment["APP_SANDBOX_CONTAINER_ID"] == nil, let migration = own else { return }
        #if DEBUG
        // while the installed app is still used, a copy made now would be old by the time that app is replaced
        migration.noteDevelopersBuild()
        #else
        let outcome = migration.run()
        atLaunch = outcome
        let log = Logger(subsystem: "Leash", category: "Migration")
        switch outcome {
        case .doneBefore: break
        case .nothingToMove: log.info("no sandbox container to bring along")
        case .moved: log.notice("brought the settings along from the sandbox container")
        case .otherCopyOpen: log.notice("another copy is open: the sandbox container was left for later")
        case .incomplete(let failed):
            let list = failed.map { "\($0.part.rawValue): \($0.reason)" }.joined(separator: "; ")
            log.error("the sandbox container could not be brought along: \(list, privacy: .public)")
        }
        #endif
    }

    /// This app's.
    static var own: MacContainerMigration? {
        guard let bundleId = Bundle.main.bundleIdentifier else { return nil }
        let home = MacLocalHome(path: MacLocalHome.user.path, bundleId: bundleId)
        let defaults = UserDefaults.standard
        return MacContainerMigration(
            container: "\(home.path)/Library/Containers/\(bundleId)/Data", home: home,
            otherCopyIsOpen: {
                NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).contains { $0.processIdentifier != getpid() && !$0.isTerminated }
            },
            preferences: { defaults.persistentDomain(forName: bundleId) ?? [:] },
            setPreference: { defaults.set($1, forKey: $0) }
        )
    }
}
