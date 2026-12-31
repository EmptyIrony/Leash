import Foundation
import OSLog

extension MacContainerMigration {
    /// For the very first line of the app: nothing may have read a preference before.
    static func runAtLaunch() {
        let process = ProcessInfo.processInfo
        // a test must not touch the user's data; nor does a copy that is itself in a sandbox have anything to do here
        guard !MacLocalHome.inUnitTests, !process.arguments.contains("-leash-test-host"),
              process.environment["APP_SANDBOX_CONTAINER_ID"] == nil, let bundleId = Bundle.main.bundleIdentifier else { return }
        let home = MacLocalHome.user.path
        let defaults = UserDefaults.standard
        let outcome = MacContainerMigration(
            container: "\(home)/Library/Containers/\(bundleId)/Data", home: home, bundleId: bundleId,
            preferences: { defaults.persistentDomain(forName: bundleId) ?? [:] },
            setPreference: { defaults.set($1, forKey: $0) }
        ).run()
        let log = Logger(subsystem: "Leash", category: "Migration")
        switch outcome {
        case .doneBefore: break
        case .nothingToMove: log.info("no sandbox container to bring along")
        case .moved: log.notice("brought the settings along from the sandbox container")
        case .incomplete(let failed): log.error("the sandbox container could not be brought along: \(failed.joined(separator: "; "), privacy: .public)")
        }
    }
}
