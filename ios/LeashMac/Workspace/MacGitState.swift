import Foundation

/// The state of a repository, read without running anything the repository names. A clone brings no `.git` along, but a
/// folder that was copied or unpacked does, and an agent can write to it. The Windows app and `leash-bridge workspace` do
/// the same.
struct MacGitState {
    private static let maxStatusLines = 40
    private static let maxCommitLength = 200
    private static let maxFiles = 20
    private static let commandSeconds: TimeInterval = 4

    /// The folder that has the `.git`, canonical.
    private let top: String
    private let home: String
    /// The volumes these are on may be looked at.
    private let near: [String]
    private let program: String
    private let environment: [String: String]
    private let cancel: MacCancelToken
    private let until: TimeInterval

    /// The repository's files lead somewhere git must not be sent, or could not all be looked at.
    private struct Unsafe: Error {}

    /// `folders`: from the root up, canonical. Nil outside of a repository, and where even git's own files lead to another
    /// computer or volume.
    static func read(_ folders: [String], roots: MacWorkspaceRoots, path: MacToolPath, until: TimeInterval, cancel: MacCancelToken) -> WorkspaceGitState? {
        guard let top = folders.first(where: { MacPath.hasEntry($0 + "/.git") }) else { return nil }
        return try? MacGitState(top: top, roots: roots, path: path, until: until, cancel: cancel).state()
    }

    private init(top: String, roots: MacWorkspaceRoots, path: MacToolPath, until: TimeInterval, cancel: MacCancelToken) {
        self.top = top
        self.until = until
        home = roots.home.path
        near = roots.chosen + [top]
        self.cancel = cancel
        program = path.find("git") ?? "/usr/bin/git"
        // nothing is fetched: not for a partial clone either
        var environment = path.environment(["GIT_TERMINAL_PROMPT": "0", "GIT_ALLOW_PROTOCOL": "none", "GIT_NO_LAZY_FETCH": "1", "LC_ALL": "C"])
        for name in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY"] { environment[name] = nil }
        self.environment = environment
    }

    private func state() throws -> WorkspaceGitState {
        let status = try runsPrograms() ? nil : look(["status", "--short", "--untracked-files=normal", "--ignore-submodules=dirty"]).map(Self.lines)
        let log = look(["log", "-5", "--format=%h %s", "--no-patch", "--no-ext-diff", "--no-textconv", "--no-show-signature", "--no-mailmap", "--no-notes", "--no-decorate"])
        let branch = look(["symbolic-ref", "--short", "-q", "HEAD"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        return WorkspaceGitState(
            branch: branch?.isEmpty == false ? branch : nil,
            status: status.map { Array($0.prefix(Self.maxStatusLines)) },
            moreStatus: max(0, (status?.count ?? 0) - Self.maxStatusLines),
            commits: Self.lines(log ?? "").map { String($0.prefix(Self.maxCommitLength)) }
        )
    }

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.allSatisfy(\.isWhitespace) }
    }

    // MARK: what the repository names

    /// Whether the repository's own configuration names a program that `git status` would run.
    private func runsPrograms() throws -> Bool {
        guard let entry = try go(".git", in: top) else { throw Unsafe() }
        var own = entry
        if !MacPath.isFolder(entry) {
            // a worktree or submodule: a file that says where to look
            guard let line = Self.lines(try small(entry)).first, line.hasPrefix("gitdir:"),
                  let folder = try go(line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces), in: top) else { throw Unsafe() }
            own = folder
        }
        var shared = own
        if let pointer = try go("commondir", in: own) {
            guard let folder = try go(try small(pointer).trimmingCharacters(in: .whitespacesAndNewlines), in: own) else { throw Unsafe() }
            shared = folder
        }
        for folder in Set([own, shared]) {
            for (name, depth) in [("", 1), ("info", 1), ("objects", 2), ("refs", 8), ("reftable", 1)] { try checkLinks(name.isEmpty ? folder : folder + "/" + name, depth) }
        }
        try checkAlternates(shared)

        var files = [shared + "/config", own + "/config.worktree", shared + "/config.worktree"]
        var found = false
        var at = 0
        while at < files.count {
            guard at < Self.maxFiles else { throw Unsafe() }
            let next = files[at]
            at += 1
            guard let file = try go(next, in: top) else { continue }
            let folder = (file as NSString).deletingLastPathComponent
            for (key, value) in try entries(file) {
                if key.hasPrefix("filter."), key.hasSuffix(".clean") || key.hasSuffix(".process") { found = true }
                if key.hasPrefix("lfs.extension.") { found = true }
                if key.hasPrefix("core.") || key.hasPrefix("extensions."), value.contains("://") { throw Unsafe() }
                if key == "core.worktree" {
                    // a submodule names its own folder here; any other one is not the repository's to show
                    guard try go(value, in: own) == top else { throw Unsafe() }
                } else if key.hasPrefix("core."), value.contains("/") {
                    guard !Self.onlyGitKnows(value) else { throw Unsafe() }
                    _ = try go(value, in: top)
                }
                guard key == "include.path" || (key.hasPrefix("includeif.") && key.hasSuffix(".path")) else { continue }
                if Self.onlyGitKnows(value) { found = true } else if let more = try go(value, in: folder), !files.contains(more) { files.append(more) }
            }
        }
        return found
    }

    /// `~name/` is another user's home folder, `%(prefix)` where git is installed.
    private static func onlyGitKnows(_ value: String) -> Bool { value.hasPrefix("%") || (value.hasPrefix("~") && !value.hasPrefix("~/")) }

    /// Where `name`, written in a file of `folder`, really is; nil when there is nothing.
    private func go(_ name: String, in folder: String) throws -> String? {
        guard !name.isEmpty, !name.contains("\0"), !cancel.isCancelled, MacProcessRunner.now() < until else { throw Unsafe() }
        let spelled = name.hasPrefix("~/") ? home + name.dropFirst() : name.hasPrefix("/") ? name : folder + "/" + name
        switch MacPathWalk.follow(spelled, near: near) {
        case .found(let real): return real
        case .missing, .deadLink: return nil
        case .elsewhere: throw Unsafe()
        }
    }

    private func small(_ file: String) throws -> String {
        guard let info = MacWorkspaceFolder.info(file), info.kind == .file, !info.isNotHere, let bytes = MacWorkspaceFolder.head(file, 64 * 1024) else { throw Unsafe() }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Follows every link in `folder`, for git will.
    private func checkLinks(_ folder: String, _ depth: Int) throws {
        guard let real = try go(folder, in: top), let names = try? FileManager.default.contentsOfDirectory(atPath: real) else { return }
        for name in names {
            switch MacWorkspaceFolder.info(real + "/" + name, link: true)?.kind {
            case .link: _ = try go(name, in: real)
            case .folder where depth > 1: try checkLinks(real + "/" + name, depth - 1)
            default: break
            }
        }
    }

    /// Other folders that git takes objects from.
    private func checkAlternates(_ shared: String) throws {
        var folders = [shared + "/objects"]
        var at = 0
        while at < folders.count {
            guard at < Self.maxFiles else { throw Unsafe() }
            let folder = folders[at]
            at += 1
            guard let list = try go("info/alternates", in: folder) else { continue }
            for line in Self.lines(try small(list)) where !line.hasPrefix("#") {
                if let more = try go(line, in: folder), !folders.contains(more) { folders.append(more) }
            }
        }
    }

    // MARK: git

    /// One configuration file as git reads it, without following its includes. Keys in lower case.
    private func entries(_ file: String) throws -> [(key: String, value: String)] {
        // in no repository: else git would first read the one it is about
        let folder = (file as NSString).deletingLastPathComponent
        guard let info = MacWorkspaceFolder.info(file), info.kind == .file, !info.isNotHere, let text = git(["config", "--file", file, "--no-includes", "-z", "--list"], in: folder, ["GIT_DIR": folder + "/no-repository"]) else { throw Unsafe() }
        return text.split(separator: "\0").map { entry in
            let parts = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            return (parts[0].lowercased(), parts.count > 1 ? String(parts[1]) : "")
        }
    }

    /// git that only looks. It starts at the folder that has the `.git` and does not take another one for a repository: that
    /// is the one whose configuration was read.
    private func look(_ arguments: [String]) -> String? {
        git(arguments, in: top, ["GIT_CEILING_DIRECTORIES": (top as NSString).deletingLastPathComponent])
    }

    /// Nil when it fails, says too much or takes too long.
    private func git(_ arguments: [String], in folder: String, _ more: [String: String]) -> String? {
        let left = min(Self.commandSeconds, until - MacProcessRunner.now())
        guard left > 0 else { return nil }
        let quiet = ["core.fsmonitor=false", "core.hooksPath=/dev/null", "credential.helper=", "safe.bareRepository=explicit", "core.quotepath=off", "color.ui=false"]
        let command = MacProcessRunner.Command(
            executable: program, arguments: ["--no-optional-locks", "--no-pager"] + quiet.flatMap { ["-c", $0] } + arguments, directory: folder,
            environment: environment.merging(more) { $1 }, timeout: left, cap: 2 * 1024 * 1024
        )
        guard let run = try? MacProcessRunner.run(command, cancel: cancel), run.exitCode == 0, !run.stdout.truncated else { return nil }
        return run.stdout.text
    }
}
