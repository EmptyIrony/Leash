import Foundation

/// Which folders of this Mac a request may name as its root: those in the list in Settings, or, while that list is empty,
/// those the user picked on this Mac. The bridge's word alone opens nothing.
struct MacWorkspaceRoots: Sendable {
    let home: MacLocalHome
    /// As they are written in the settings, with the home folder filled in.
    let chosen: [String]

    init(home: MacLocalHome, config: MacLocalWorkspaceConfig) {
        self.home = home
        chosen = config.permittedRoots.map(home.expandTilde)
    }

    /// Canonical paths of the folders that exist. One on another volume counts only for a folder on that volume: a share
    /// that does not answer must not hold up the work on this Mac's own disk.
    private func permitted(near folder: String) -> [String] {
        let place = MacPathWalk.remotePlace(folder)
        return chosen.compactMap { root in
            guard let other = MacPathWalk.remotePlace(root) else { return MacPath.canonical(root) }
            return other == place ? MacPath.canonical(root) : nil
        }
    }

    /// The canonical path of the folder a request works in.
    func validated(_ raw: String?) throws -> String {
        let folder = try existing(raw)
        guard isPermitted(folder) || belongsToPermitted(worktree: folder) else { throw Self.refusal(folder) }
        return folder
    }

    /// The same for git on a task's worktree, which names the whole repository, also when the user picked a folder in it.
    func validatedRepository(_ raw: String?) throws -> String {
        let folder = try existing(raw)
        guard isPermitted(folder) || sharesRepository(folder) else { throw Self.refusal(folder) }
        return folder
    }

    private func existing(_ raw: String?) throws -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            throw MacWorkspaceError("workspace root is missing")
        }
        let path = home.expandTilde(raw)
        guard path.hasPrefix("/"), !path.contains("\0") else { throw MacWorkspaceError("workspace root does not exist: \(raw)") }
        switch MacPathWalk.follow(path, near: chosen + [home.path]) {
        case .found(let folder) where MacPath.isFolder(folder): return folder
        case .elsewhere: throw Self.refusal(raw)
        default: throw MacWorkspaceError("workspace root does not exist: \(raw)")
        }
    }

    static let nothingAllowed = MacWorkspaceError("the user has not allowed any folder on this Mac yet: they can start a conversation in one on the Mac, or add one to Allowed Folders in Leash's settings there")

    private static func refusal(_ folder: String) -> MacWorkspaceError {
        MacWorkspaceError("\(folder) is not a folder the user allowed on this Mac: they can start a conversation in it on the Mac, or add it to Allowed Folders in Leash's settings there")
    }

    private func isPermitted(_ folder: String) -> Bool { permitted(near: folder).contains { MacPath.isInside(folder, $0) } }

    // MARK: worktrees

    /// The worktree `~/.leash/worktrees/<project>/<task>` a path is in, if any.
    static func managedWorktree(_ folder: String, home: MacLocalHome) -> String? {
        guard let base = MacPath.canonical(home.worktreesPath), folder != base, MacPath.isInside(folder, base) else { return nil }
        let parts = folder.dropFirst(base.count + 1).split(separator: "/").map(String.init)
        guard parts.count >= 2, isValidId(parts[0]), isValidId(parts[1]) else { return nil }
        return "\(base)/\(parts[0])/\(parts[1])"
    }

    static func isValidId(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 || $0 == 45 }
    }

    /// A task's worktree is as good as the repository it was made from.
    private func belongsToPermitted(worktree folder: String) -> Bool {
        guard let tree = Self.managedWorktree(folder, home: home), let git = Self.gitFolder(of: tree, near: chosen) else { return false }
        return isPermitted(git) || permitted(near: git).contains { Self.gitFolder(around: $0) == git }
    }

    private func sharesRepository(_ folder: String) -> Bool {
        guard let git = Self.gitFolder(of: folder) else { return false }
        return permitted(near: git).contains { Self.gitFolder(around: $0) == git }
    }

    /// The git folder all worktrees of a repository share, read from `.git` in `folder` itself. `near`: see `MacPathWalk`;
    /// a worktree in the home folder can be of a repository on another volume.
    static func gitFolder(of folder: String, near: [String] = []) -> String? {
        let near = near + [folder]
        guard let entry = MacPathWalk.canonical(folder + "/.git", near: near) else { return nil }
        if MacPath.isFolder(entry) { return entry }
        // a worktree or submodule: a file that says where to look
        guard let line = firstLine(entry), line.hasPrefix("gitdir:") else { return nil }
        let target = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        guard let own = MacPathWalk.canonical(target.hasPrefix("/") ? target : folder + "/" + target, near: near) else { return nil }
        guard let common = firstLine(own + "/commondir") else { return own }
        return MacPathWalk.canonical(common.hasPrefix("/") ? common : own + "/" + common, near: near)
    }

    static func gitFolder(around folder: String) -> String? {
        var at = folder
        while true {
            if let git = gitFolder(of: at) { return git }
            guard at != "/", !at.isEmpty else { return nil }
            at = (at as NSString).deletingLastPathComponent
        }
    }

    private static func firstLine(_ path: String) -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
