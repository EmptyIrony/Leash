import Foundation

/// The home folder local workspaces use, and what Leash keeps in it. Passed around, so that a test works in a folder of
/// its own.
struct MacLocalHome: Hashable, Sendable {
    let path: String
    var bundleId = AppFolder.name

    /// The user's home. A unit test never gets the real one, also when it forgets to bring its own.
    static let user: MacLocalHome = {
        guard !inUnitTests else {
            return MacLocalHome(path: NSTemporaryDirectory() + "leash-test-home-\(UUID().uuidString)")
        }
        return MacLocalHome(path: FileManager.default.homeDirectoryForCurrentUser.path)
    }()

    static var inUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
    }

    /// This app's own folder: other copies of Leash have theirs, and the bridge has ~/.leash (see `AppFolder`).
    var supportPath: String { path + "/Library/Application Support/" + bundleId }
    var configPath: String { supportPath + "/desktop-workspace.json" }
    /// The output of commands that run in the background. No blank in it: an agent gives it to a shell as it is.
    var commandsPath: String { path + "/Library/Caches/" + bundleId + "/commands" }
    /// Where the worktrees of project tasks live, as on every computer: `<project>/<task>`.
    var worktreesPath: String { path + "/.leash/worktrees" }

    func expandTilde(_ raw: String) -> String {
        if raw == "~" { return path }
        return raw.hasPrefix("~/") ? path + raw.dropFirst() : raw
    }
}

/// An error whose text goes to the agent (or into Settings) as it is.
struct MacWorkspaceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Paths as the file system knows them, not as they are written: every link followed, "/private/tmp" for "/tmp".
enum MacPath {
    /// Nil when there is nothing at `path` (or a link in it leads nowhere).
    static func canonical(_ path: String) -> String? {
        guard !path.isEmpty, !path.contains("\0"), let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// `folder` itself or something in it. Both canonical.
    static func isInside(_ path: String, _ folder: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Without following a link at the end: also true for a link that leads nowhere.
    static func hasEntry(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }
}
