import Foundation

/// The state of a repository, read without running anything the repository names. A clone brings no `.git` along, but a
/// folder that was copied or unpacked does, and an agent can write to it. The Windows app and `leash-bridge workspace` do
/// the same.
final class MacGitState {
    private static let maxStatusLines = 40
    private static let maxCommitLength = 200
    private static let maxFiles = 20
    private static let commandSeconds: TimeInterval = 4
    private static let maxOutput = 32 * 1024 * 1024
    /// For the folders of the working tree: how many, and how long.
    private static let maxFolders = 20_000
    private static let foldersSeconds: TimeInterval = 3
    /// Where git goes only when it is told to fetch or push.
    private static let addresses: Set<Substring> = ["remote", "branch", "url"]

    /// The folder that has the `.git`, canonical.
    private let top: String
    private let home: String
    /// The volumes these are on may be looked at.
    private let near: [String]
    private let program: String
    private let environment: [String: String]
    private let cancel: MacCancelToken
    private let until: TimeInterval
    private let foldersUntil: TimeInterval
    private let maxFolders: Int
    /// Git's own folders and configurations found harmless: the worktrees of a repository share them.
    private var checked: Set<String> = []

    /// The repository's files lead somewhere git must not be sent, or could not all be looked at.
    private struct Unsafe: Error {}

    /// `folders`: from the root up, canonical. Nil outside of a repository, and where even git's own files lead to another
    /// computer or volume.
    static func read(_ folders: [String], roots: MacWorkspaceRoots, path: MacToolPath, until: TimeInterval, cancel: MacCancelToken, maxFolders: Int = maxFolders) -> WorkspaceGitState? {
        guard let top = folders.first(where: { MacPath.hasEntry($0 + "/.git") }) else { return nil }
        return try? MacGitState(top: top, roots: roots, path: path, until: until, cancel: cancel, maxFolders: maxFolders).state()
    }

    private init(top: String, roots: MacWorkspaceRoots, path: MacToolPath, until: TimeInterval, cancel: MacCancelToken, maxFolders: Int) {
        self.top = top
        self.until = until
        foldersUntil = min(until, MacProcessRunner.now() + Self.foldersSeconds)
        self.maxFolders = maxFolders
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
        guard let runsPrograms = try runsPrograms(top) else { throw Unsafe() }
        let status = runsPrograms ? nil : status().map(Self.lines)
        let log = text(look(["log", "-5", "--format=%h %s", "--no-patch", "--no-ext-diff", "--no-textconv", "--no-show-signature", "--no-mailmap", "--no-notes", "--no-decorate"]))
        let branch = text(look(["symbolic-ref", "--short", "-q", "HEAD"]))?.trimmingCharacters(in: .whitespacesAndNewlines)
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

    // MARK: status

    /// `git status` also reads the `.git` of a submodule, and that of a folder it comes to in search of new files. Nil when one
    /// of them leads away. Where there are too many folders to know, new files are left out.
    private func status() -> String? {
        // this one goes by the index alone
        guard let index = look(["ls-files", "-s", "-z"]) else { return nil }
        var submodules: Set<String> = []
        for entry in Self.parts(index) where entry.starts(with: "160000 ".utf8) {
            if let tab = entry.firstIndex(of: 9) { submodules.insert(String(decoding: entry[(tab + 1)...], as: UTF8.self)) }
        }
        do {
            for name in submodules {
                guard hasTime else { return nil }
                try checkNested(name)
            }
            let newFiles = try knowsFolders(besides: submodules) ? "normal" : "no"
            return text(look(["status", "--short", "--untracked-files=\(newFiles)", "--ignore-submodules=dirty"]))
        } catch {
            return nil
        }
    }

    private var hasTime: Bool { !cancel.isCancelled && MacProcessRunner.now() < foldersUntil }

    /// Looks for a `.git` in every folder that is not ignored. False when there are too many.
    private func knowsFolders(besides submodules: Set<String>) throws -> Bool {
        var level = [""]
        var seen = 0
        while !level.isEmpty {
            var next: [String] = []
            for folder in level {
                guard hasTime, let names = Self.folders(in: folder.isEmpty ? top : top + "/" + folder) else { return false }
                next += names.filter { $0.lowercased() != ".git" }.map { folder.isEmpty ? $0 : folder + "/" + $0 }.filter { !submodules.contains($0) }
                if seen + next.count > maxFolders { return false }
            }
            seen += next.count
            if !next.isEmpty {
                // nil when none is
                let ignored = look(["check-ignore", "-z", "--stdin"], input: Data(next.map { $0 + "\0" }.joined().utf8), until: foldersUntil) ?? Data()
                let names = Set(Self.parts(ignored).map { String(decoding: $0, as: UTF8.self) })
                next.removeAll(where: names.contains)
            }
            for folder in next {
                guard hasTime else { return false }
                if MacPath.hasEntry("\(top)/\(folder)/.git") { try checkNested(folder) }
            }
            level = next
        }
        return true
    }

    /// Whether git runs a program there does not matter: `status` does not look for changes in it.
    private func checkNested(_ name: String) throws {
        if let folder = try go(name, in: top) { _ = try runsPrograms(folder) }
    }

    /// The names of the folders in `folder`, without links to some. Nil when it cannot be read, but git might.
    private static func folders(in folder: String) -> [String]? {
        guard let list = opendir(folder) else { return [EACCES, EPERM, ENOENT, ENOTDIR].contains(errno) ? [] : nil }
        defer { closedir(list) }
        var names: [String] = []
        while let entry = readdir(list) {
            // not by way of `pointee.d_name`: that copies more than the entry has
            let name = String(cString: (UnsafeRawPointer(entry) + MemoryLayout<dirent>.offset(of: \.d_name)!).assumingMemoryBound(to: CChar.self))
            var isFolder = Int(entry.pointee.d_type) == Int(DT_DIR)
            // some file systems do not say
            if Int(entry.pointee.d_type) == Int(DT_UNKNOWN) { isFolder = MacWorkspaceFolder.info(folder + "/" + name, link: true)?.kind == .folder }
            if isFolder, name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    // MARK: what the repository names

    /// Whether the configuration of the repository in `folder` (canonical) names a program that `git status` would run. Nil
    /// when its `.git` leads to nothing.
    private func runsPrograms(_ folder: String) throws -> Bool? {
        guard let entry = try go(".git", in: folder) else { return nil }
        var own = entry
        if !MacPath.isFolder(entry) {
            // a worktree or submodule: a file that says where to look
            guard let line = Self.lines(try small(entry)).first, line.hasPrefix("gitdir:"),
                  let target = try go(line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces), in: folder) else { return nil }
            own = target
        }
        var shared = own
        if let pointer = try go("commondir", in: own) {
            guard let target = try go(try small(pointer).trimmingCharacters(in: .whitespacesAndNewlines), in: own) else { return nil }
            shared = target
        }
        for part in [own, shared] where checked.insert(part).inserted {
            for (name, depth) in [("", 1), ("info", 1), ("objects", 2), ("refs", 8), ("reftable", 1)] { try checkLinks(name.isEmpty ? part : part + "/" + name, depth) }
        }
        try checkAlternates(shared)

        var files = [shared + "/config", own + "/config.worktree", shared + "/config.worktree"].filter { checked.insert($0).inserted }
        var found = false
        var at = 0
        while at < files.count {
            guard at < Self.maxFiles else { throw Unsafe() }
            let next = files[at]
            at += 1
            guard let file = try go(next, in: folder) else { continue }
            for (key, value) in try entries(file) {
                if key.hasPrefix("filter."), key.hasSuffix(".clean") || key.hasSuffix(".process") { found = true }
                // git-lfs writes to that folder when it looks at a changed file
                if key.hasPrefix("lfs.extension.") || key == "lfs.storage" { found = true }
                if key.hasPrefix("core.") || key.hasPrefix("extensions."), value.contains("://") { throw Unsafe() }
                if key == "core.worktree" {
                    // a submodule names its own folder here; any other one is not the repository's to show
                    guard try go(value, in: own) == folder else { throw Unsafe() }
                } else if key == "include.path" || (key.hasPrefix("includeif.") && key.hasSuffix(".path")) {
                    if Self.onlyGitKnows(value) { found = true } else if let more = try go(value, in: (file as NSString).deletingLastPathComponent), !files.contains(more) { files.append(more) }
                } else if value.contains("/"), !Self.addresses.contains(key.prefix { $0 != "." }) {
                    // whatever it is for: a path that leads away may be one git opens
                    if !Self.onlyGitKnows(value) { _ = try go(value, in: folder) } else if key.hasPrefix("core.") { throw Unsafe() }
                }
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

    /// One configuration file as git reads it, without following its includes. Keys in lower case, values without the mark that
    /// a path may be missing.
    private func entries(_ file: String) throws -> [(key: String, value: String)] {
        // in no repository: else git would first read the one it is about
        let folder = (file as NSString).deletingLastPathComponent
        guard let info = MacWorkspaceFolder.info(file), info.kind == .file, !info.isNotHere, let list = git(["config", "--file", file, "--no-includes", "-z", "--list"], in: folder, ["GIT_DIR": folder + "/no-repository"]) else { throw Unsafe() }
        return Self.parts(list).map { entry in
            let parts = String(decoding: entry, as: UTF8.self).split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let value = parts.count > 1 ? String(parts[1]) : ""
            let optional = ":(optional)"
            return (parts[0].lowercased(), value.hasPrefix(optional) ? String(value.dropFirst(optional.count)) : value)
        }
    }

    /// git that only looks. It starts at the folder that has the `.git` and does not take another one for a repository: that
    /// is the one whose configuration was read.
    private func look(_ arguments: [String], input: Data? = nil, until: TimeInterval? = nil) -> Data? {
        git(arguments, in: top, ["GIT_CEILING_DIRECTORIES": (top as NSString).deletingLastPathComponent], input: input, until: until)
    }

    private func text(_ output: Data?) -> String? { output.map { String(decoding: $0, as: UTF8.self) } }

    /// What `-z` parts with a zero byte.
    private static func parts(_ output: Data) -> [Data] { output.split(separator: 0) }

    /// Nil when it fails, says too much or takes too long.
    private func git(_ arguments: [String], in folder: String, _ more: [String: String], input: Data? = nil, until: TimeInterval? = nil) -> Data? {
        let left = min(Self.commandSeconds, (until ?? self.until) - MacProcessRunner.now())
        guard left > 0 else { return nil }
        let quiet = ["core.fsmonitor=false", "core.hooksPath=/dev/null", "diff.orderFile=/dev/null", "credential.helper=", "safe.bareRepository=explicit", "core.quotepath=off", "color.ui=false"]
        let command = MacProcessRunner.Command(
            executable: program, arguments: ["--no-optional-locks", "--no-pager"] + quiet.flatMap { ["-c", $0] } + arguments, directory: folder,
            environment: environment.merging(more) { $1 }, timeout: left, input: input, cap: Self.maxOutput
        )
        guard let run = try? MacProcessRunner.run(command, cancel: cancel), run.exitCode == 0, !run.stdout.truncated else { return nil }
        return run.stdout.data
    }
}
