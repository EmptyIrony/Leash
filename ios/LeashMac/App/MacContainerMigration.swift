import Foundation

/// Brings along what the app kept while it was sandboxed. Until 2026 Leash for Mac ran in the App Sandbox, and its home was
/// `~/Library/Containers/<bundle id>/Data`; since then it lives in the user's own home folder.
///
/// Runs before anything else reads a preference or a file, and once. It only copies: the container stays as it is, so the
/// old version still works. The Keychain needs nothing: both versions use the login keychain (see `Keychain`), which is
/// not in the container.
struct MacContainerMigration {
    enum Outcome: Equatable {
        case doneBefore
        /// This Mac never had the sandboxed version.
        case nothingToMove
        case moved
        /// What could not be copied. That part is tried again at the next start.
        case incomplete([String])
    }

    /// The old home: the container's `Data`.
    let container: String
    let home: String
    let bundleId: String
    /// The app's own preferences, without the system-wide ones.
    let preferences: () -> [String: Any]
    let setPreference: (String, Any) -> Void

    static let stateKey = "containerMigration"
    /// macOS can ask the user before it lets the app read the container, and a no lasts until the app quits: not for ever.
    static let maxAttempts = 3

    func run() -> Outcome {
        let state = preferences()[Self.stateKey] as? [String: Any]
        let attempts = state?["attempts"] as? Int ?? 0
        guard state?["finished"] == nil, attempts < Self.maxAttempts else { return .doneBefore }
        var info = stat()
        if lstat(container, &info) != 0, errno == ENOENT {
            finish(attempts)
            return .nothingToMove
        }
        var failed: [String] = []
        // a part that came along is not copied again: by then its messages are sent, its drafts deleted
        var done = state?["done"] as? [String] ?? []
        func step(_ name: String, _ body: () throws -> Void) {
            guard !done.contains(name) else { return }
            do {
                try body()
                done.append(name)
            } catch { failed.append("\(name): \(error.localizedDescription)") }
        }
        // says so when the container may not be read at all: a file in it would only seem to be missing
        do { _ = try FileManager.default.contentsOfDirectory(atPath: container + "/Library") } catch {
            failed.append("container: \(error.localizedDescription)")
        }
        if failed.isEmpty {
            step("outbox") { try copyOutbox() }
            step("application support") {
                try fill("Library/Application Support/Leash")
                try fill("Library/Application Support/Tailnet")
            }
            step("local workspace") { try fill(".leash/desktop-workspace.json") }
            step("windows") { try fill("Library/Saved Application State/\(bundleId).savedState") }
            step("preferences") { try copyPreferences() }
        }
        guard failed.isEmpty else {
            setPreference(Self.stateKey, ["attempts": attempts + 1, "done": done] as [String: Any])
            return .incomplete(failed)
        }
        finish(attempts + 1)
        return .moved
    }

    private func finish(_ attempts: Int) { setPreference(Self.stateKey, ["attempts": attempts, "finished": Date()] as [String: Any]) }

    // MARK: preferences

    /// What is only in the container is taken. Where both have a value, the container's wins: that is the app the user has
    /// used until now, and an unsandboxed build before this one was a developer's. Unless this home's preferences are of an
    /// app that was set up (it has a bridge address) and are the newer ones.
    private func copyPreferences() throws {
        let file = "Library/Preferences/\(bundleId).plist"
        guard MacPath.hasEntry("\(container)/\(file)") else { return }
        let data = try Data(contentsOf: URL(fileURLWithPath: "\(container)/\(file)"))
        guard let old = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw MacWorkspaceError("\(file) is not a dictionary")
        }
        let here = preferences()
        let inUse = !((here["host"] as? String) ?? "").isEmpty
        let keepsOwn = inUse && changed("\(home)/\(file)") > changed("\(container)/\(file)")
        var replaced: [String: Any] = [:]
        for (key, value) in old where key != Self.stateKey {
            if let own = here[key] {
                if keepsOwn || NSDictionary(dictionary: [key: own]).isEqual(to: [key: value]) { continue }
                replaced[key] = own
            }
            setPreference(key, value)
        }
        guard !replaced.isEmpty else { return }
        let folder = home + "/Library/Application Support/Leash"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let backup = try PropertyListSerialization.data(fromPropertyList: replaced, format: .xml, options: 0)
        try MacWorkspaceFolder.write(backup, to: folder + "/preferences-before-migration.plist", mode: 0o600)
    }

    private func changed(_ path: String) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
    }

    // MARK: files

    /// Copies what is not there yet, at the same place in the new home. Nothing is written over, and no link is followed.
    private func fill(_ path: String) throws { try fill(from: "\(container)/\(path)", to: "\(home)/\(path)") }

    private func fill(from: String, to: String) throws {
        var info = stat()
        guard lstat(from, &info) == 0 else { return }
        let type = info.st_mode & S_IFMT
        guard type == S_IFDIR || type == S_IFREG else { return }
        guard MacPath.hasEntry(to) else { return try copy(from, to) }
        guard type == S_IFDIR, MacPath.isFolder(to) else { return }
        for name in try FileManager.default.contentsOfDirectory(atPath: from) { try fill(from: "\(from)/\(name)", to: "\(to)/\(name)") }
    }

    /// In one step, so that a start that is cut off leaves nothing half copied. On APFS this takes no space.
    private func copy(_ from: String, _ to: String) throws {
        let folder = (to as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let temporary = "\(folder)/.leash-migration-\(UUID().uuidString)"
        do {
            try FileManager.default.copyItem(atPath: from, toPath: temporary)
            guard rename(temporary, to) == 0 else { throw MacWorkspaceError(String(cString: strerror(errno))) }
        } catch {
            try? FileManager.default.removeItem(atPath: temporary)
            throw error
        }
    }

    /// The attachments first, then the index that names them. With messages waiting on both sides, both are kept.
    private func copyOutbox() throws {
        let folder = "Library/Application Support/Outbox"
        let (from, to) = ("\(container)/\(folder)", "\(home)/\(folder)")
        guard MacPath.isFolder(from) else { return }
        for name in try FileManager.default.contentsOfDirectory(atPath: from) where name != "outbox.json" {
            try fill(from: "\(from)/\(name)", to: "\(to)/\(name)")
        }
        let index = to + "/outbox.json"
        guard MacPath.hasEntry(from + "/outbox.json") else { return }
        guard MacPath.hasEntry(index) else { return try copy(from + "/outbox.json", index) }
        func rows(_ path: String) throws -> [[String: Any]] {
            guard let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [[String: Any]] else {
                throw MacWorkspaceError("\(path) is not a list")
            }
            return rows
        }
        let (old, new) = (try rows(from + "/outbox.json"), try rows(index))
        let known = Set(new.compactMap { $0["id"] as? String })
        let missing = old.filter { row in (row["id"] as? String).map { !known.contains($0) } ?? false }
        guard !missing.isEmpty else { return }
        try MacWorkspaceFolder.write(try JSONSerialization.data(withJSONObject: missing + new), to: index)
    }
}
