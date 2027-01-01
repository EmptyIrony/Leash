import Foundation

/// What an agent sees of a project beside it, for a conversation that is opened on the bridge: the instruction files, the
/// repository, the system and the shell. The Windows app and `leash-bridge workspace` answer the same.
struct MacProjectContext {
    let roots: MacWorkspaceRoots
    let path: MacToolPath
    let shell: MacWorkspaceShell
    let cancel: MacCancelToken
    private let start = MacProcessRunner.now()

    init(roots: MacWorkspaceRoots, path: MacToolPath, shell: MacWorkspaceShell, cancel: MacCancelToken) {
        (self.roots, self.path, self.shell, self.cancel) = (roots, path, shell, cancel)
    }

    /// `root`: canonical.
    func gather(_ root: String, _ args: WorkspaceContextArgs) throws -> WorkspaceContext {
        let folders = Self.folders(root)
        let finder = MacInstructionFinder(home: roots.home, args: args)
        finder.find(folders)
        // the bridge gives up after 15 s; ending a git that hangs can take another 4
        let git = MacGitState.read(folders, roots: roots, path: path, until: start + 10, cancel: cancel)
        if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return WorkspaceContext(
            root: root, system: "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)", shell: .posix, shellProgram: shell.program,
            git: git, files: finder.files, omitted: finder.omitted
        )
    }

    /// From `root` up to the top of the disk. Without folders such as /Volumes and /net: each name in them is a place of its
    /// own, and only looking for one there may connect to it.
    static func folders(_ root: String) -> [String] {
        var all = [root]
        while let last = all.last, last != "/", !last.isEmpty { all.append((last as NSString).deletingLastPathComponent) }
        return all.filter { MacPathWalk.remotePlace($0 + "/x") == MacPathWalk.remotePlace($0) }
    }
}
