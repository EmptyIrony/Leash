import Foundation

/// Brings along what the app kept while it was sandboxed. Until 2026 Leash for Mac ran in the App Sandbox, and its home was
/// `~/Library/Containers/<bundle id>/Data`; since then it lives in the user's own home folder, with its files in a folder
/// named after the bundle id (see `AppFolder`).
///
/// Runs before anything else reads a preference or a file, and until it is complete. It only copies: the container stays as it is, so the
/// old version still works. The Keychain needs nothing: both versions use the login keychain (see `Keychain`), which is
/// not in the container.
struct MacContainerMigration {
    /// What there is to bring along. The raw values are kept in the state.
    enum Part: String, CaseIterable {
        /// Nothing at all could be read: macOS can ask the user first, and a no lasts until the app quits.
        case everything
        case messages, tailscale, files, workspace, windows, preferences
    }

    struct Failure: Equatable {
        let part: Part
        let reason: String
    }

    enum Outcome: Equatable {
        case doneBefore
        /// This Mac never had the sandboxed version.
        case nothingToMove
        case moved
        /// Another copy, most likely the old one, would go on writing where nobody looks any more. Nothing was done.
        case otherCopyOpen
        /// What could not be copied. The next start tries that part again.
        case incomplete([Failure])
    }

    /// The old home: the container's `Data`.
    let container: String
    let home: MacLocalHome
    let otherCopyIsOpen: () -> Bool
    /// The app's own preferences, without the system-wide ones.
    let preferences: () -> [String: Any]
    let setPreference: (String, Any) -> Void

    static let stateKey = "containerMigration"

    private var state: [String: Any] { preferences()[Self.stateKey] as? [String: Any] ?? [:] }

    private func note(_ key: String, _ value: Any) {
        setPreference(Self.stateKey, state.merging([key: value]) { $1 })
    }

    func run() -> Outcome {
        guard state["finished"] == nil else { return .doneBefore }
        var info = stat()
        if lstat(container, &info) != 0, errno == ENOENT {
            finish()
            return .nothingToMove
        }
        guard !otherCopyIsOpen() else { return .otherCopyOpen }
        // says so when the container may not be read at all: a file in it would only seem to be missing
        do { _ = try FileManager.default.contentsOfDirectory(atPath: container + "/Library") } catch {
            return .incomplete([Failure(part: .everything, reason: error.localizedDescription)])
        }
        // before the first write: that makes this home's preferences the newer ones. A run that was cut off has decided already
        let keepsOwn = state["keepsOwn"] as? Bool ?? ownPreferencesCount()
        note("keepsOwn", keepsOwn)
        var failed: [Failure] = []
        // a part that came along is not copied again: by then its messages are sent, its drafts deleted
        var done = state["done"] as? [String] ?? []
        for part in Part.allCases where part != .everything && !done.contains(part.rawValue) {
            do {
                try copy(part, keepsOwn: keepsOwn)
                done.append(part.rawValue)
                note("done", done)
            } catch { failed.append(Failure(part: part, reason: error.localizedDescription)) }
        }
        guard failed.isEmpty else {
            // until the next start the user may set this app up
            setPreference(Self.stateKey, state.filter { $0.key != "keepsOwn" })
            return .incomplete(failed)
        }
        finish()
        return .moved
    }

    /// Also when the user does not want to be asked about the rest again.
    func finish() { note("finished", Date()) }

    /// A developer's build has the same preferences, but it is not the app the user set up: what it wrote does not count.
    func noteDevelopersBuild() {
        if state.isEmpty { note("developer", true) }
    }

    private func copy(_ part: Part, keepsOwn: Bool) throws {
        switch part {
        case .everything: break
        case .messages: try copyOutbox()
        case .tailscale: try copyTailscale()
        case .files: try fill(from: container + "/Library/Application Support/Leash", to: home.supportPath)
        case .workspace: try fill(from: container + "/.leash/desktop-workspace.json", to: home.configPath)
        case .windows:
            let state = "Library/Saved Application State/\(home.bundleId).savedState"
            try fill(from: "\(container)/\(state)", to: "\(home.path)/\(state)")
        case .preferences: try copyPreferences(keepsOwn: keepsOwn)
        }
    }

    // MARK: preferences

    private var preferencesFile: String { "Library/Preferences/\(home.bundleId).plist" }

    /// Where both homes have a value, the container's wins: that is the app the user has used until now, and an unsandboxed
    /// build before this one was a developer's. Unless this home's preferences are of an app that was set up (it has a
    /// bridge address) and are the newer ones.
    private func ownPreferencesCount() -> Bool {
        let inUse = !((preferences()["host"] as? String) ?? "").isEmpty && state["developer"] == nil
        return inUse && changed("\(home.path)/\(preferencesFile)") > changed("\(container)/\(preferencesFile)")
    }

    /// What is only in the container is taken in any case.
    private func copyPreferences(keepsOwn: Bool) throws {
        let file = preferencesFile
        guard MacPath.hasEntry("\(container)/\(file)") else { return }
        let old = try dictionary("\(container)/\(file)")
        let here = preferences()
        var taken: [String: Any] = [:]
        var replaced: [String: Any] = [:]
        for (key, value) in old where key != Self.stateKey {
            if let own = here[key] {
                if keepsOwn || NSDictionary(dictionary: [key: own]).isEqual(to: [key: value]) { continue }
                replaced[key] = own
            }
            taken[key] = value
        }
        if !replaced.isEmpty { try keep(replaced) }
        for (key, value) in taken { setPreference(key, value) }
    }

    /// Before they are replaced. What an earlier run kept is the original.
    private func keep(_ values: [String: Any]) throws {
        let folder = home.supportPath
        let file = folder + "/preferences-before-migration.plist"
        let kept = MacPath.hasEntry(file) ? try dictionary(file) : [:]
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let backup = try PropertyListSerialization.data(fromPropertyList: values.merging(kept) { $1 }, format: .xml, options: 0)
        try MacWorkspaceFolder.write(backup, to: file, mode: 0o600)
    }

    private func dictionary(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw MacWorkspaceError("\(path) is not a dictionary")
        }
        return values
    }

    private func changed(_ path: String) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
    }

    // MARK: files

    /// Copies what is not there yet. Nothing is written over, and no link is followed.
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

    /// The node's folder whole or not at all: files of two nodes together are none.
    private func copyTailscale() throws {
        let (from, to) = (container + "/Library/Application Support/Tailnet", home.supportPath + "/Tailnet")
        guard MacPath.isFolder(from) else { return }
        rmdir(to)   // only an empty one goes
        guard !MacPath.hasEntry(to) else { return }
        try copy(from, to)
    }

    /// The attachments first, then the index that names them. With messages waiting on both sides, both are kept.
    private func copyOutbox() throws {
        let (from, to) = (container + "/Library/Application Support/Outbox", home.supportPath + "/Outbox")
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
