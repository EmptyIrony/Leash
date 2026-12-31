import Foundation

/// Runs Leash's project task git worktree operations (`create`, `status`, `merge`, `remove`) locally on this Mac,
/// matching the exact JSON contract and safety invariants of `bridge/remote/helper.mjs`.
enum MacLocalWorktree {
    static var worktreesBaseURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".leash", isDirectory: true)
            .appendingPathComponent("worktrees", isDirectory: true)
    }

    /// True when `url` is inside a Leash-managed worktree (`~/.leash/worktrees/<project>/<task>`).
    static func isManagedWorktreeDir(_ url: URL) -> Bool {
        let base = worktreesBaseURL.standardizedFileURL.resolvingSymlinksInPath().path
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard resolved.hasPrefix(prefix) else { return false }
        let rel = String(resolved.dropFirst(prefix.count))
        let parts = rel.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return false }
        return isValidId(parts[0]) && isValidId(parts[1])
    }

    static func execute(
        payload: [String: Any],
        allowedRoots: [String],
        validateRoot: (String?, [String]) throws -> URL
    ) throws -> String {
        let op = ((payload["op"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let args = (payload["args"] as? [String]) ?? []
        let obj: [String: Any]
        switch op {
        case "create":
            guard args.count >= 4 else { throw wtError("missing worktree create arguments") }
            let validCwd = try validateRoot(args[0], allowedRoots)
            obj = try create(cwd: validCwd, project: args[1], task: args[2], branch: args[3])
        case "status":
            guard !args.isEmpty else { throw wtError("missing worktree status path") }
            let dir = URL(fileURLWithPath: MacLocalWorkspaceConfig.expandTilde(args[0]))
            obj = status(dir: dir, base: args.count > 1 ? args[1] : nil, baseHead: args.count > 2 ? args[2] : nil)
        case "merge":
            guard args.count >= 3 else { throw wtError("missing worktree merge arguments") }
            let validRoot = try validateRoot(args[0], allowedRoots)
            let wt = URL(fileURLWithPath: MacLocalWorkspaceConfig.expandTilde(args[1]))
            obj = try merge(root: validRoot, wtDir: wt, branch: args[2])
        case "remove":
            guard args.count >= 2 else { throw wtError("missing worktree remove arguments") }
            let validRoot = try validateRoot(args[0], allowedRoots)
            let wt = URL(fileURLWithPath: MacLocalWorkspaceConfig.expandTilde(args[1]))
            let branch = args.count > 2 ? args[2] : ""
            let base = args.count > 3 ? args[3] : ""
            let baseHead = args.count > 4 ? args[4] : ""
            let force = args.count > 5 && args[5] == "force"
            obj = try remove(root: validRoot, wtDir: wt, branch: branch, base: base, baseHead: baseHead, force: force)
        default:
            throw wtError("unknown worktree op: \(op)")
        }
        let data = try JSONSerialization.data(withJSONObject: obj)
        return String(decoding: data, as: UTF8.self)
    }

    private static func create(cwd: URL, project: String, task: String, branch: String) throws -> [String: Any] {
        guard isValidId(project), isValidId(task) else { throw wtError("bad id") }
        guard isValidBranch(branch) else { throw wtError("bad branch") }
        guard let rootPath = gitOut(cwd: cwd, args: ["rev-parse", "--show-toplevel"]) else {
            return ["supported": false, "reason": "not_git"]
        }
        let root = URL(fileURLWithPath: rootPath)
        guard let baseHead = gitOut(cwd: root, args: ["rev-parse", "--verify", "HEAD"]) else {
            return ["supported": false, "reason": "no_commits"]
        }
        let base = gitOut(cwd: root, args: ["symbolic-ref", "--short", "-q", "HEAD"]).flatMap { $0.isEmpty ? nil : $0 } ?? baseHead
        let dest = worktreesBaseURL.appendingPathComponent(project, isDirectory: true).appendingPathComponent(task, isDirectory: true)
        if FileManager.default.fileExists(atPath: dest.path) {
            return ["supported": false, "reason": "failed", "message": "\(dest.path) exists already"]
        }
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        var name = branch
        var suffix = 2
        while gitOk(cwd: root, args: ["show-ref", "--verify", "--quiet", "refs/heads/\(name)"]) {
            name = "\(branch)-\(suffix)"
            suffix += 1
        }
        let addRes = runGit(cwd: root, args: ["worktree", "add", "-b", name, dest.path, baseHead])
        if addRes.exitCode != 0 {
            return ["supported": false, "reason": "failed", "message": String(addRes.combined.prefix(400))]
        }
        let realRoot = root.standardizedFileURL.resolvingSymlinksInPath().path
        let realCwd = cwd.standardizedFileURL.resolvingSymlinksInPath().path
        let realDest = dest.standardizedFileURL.resolvingSymlinksInPath().path
        let rootPrefix = realRoot.hasSuffix("/") ? realRoot : realRoot + "/"
        var sub = realDest
        if realCwd.hasPrefix(rootPrefix) {
            let rel = String(realCwd.dropFirst(rootPrefix.count))
            let candidate = (realDest as NSString).appendingPathComponent(rel)
            if FileManager.default.fileExists(atPath: candidate) { sub = candidate }
        }
        return [
            "supported": true,
            "root": realRoot,
            "path": realDest,
            "cwd": sub,
            "branch": name,
            "base": base,
            "baseHead": baseHead,
            "dirty": isDirty(cwd: root),
        ]
    }

    private static func status(dir: URL, base: String?, baseHead: String?) -> [String: Any] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue,
              let head = gitOut(cwd: dir, args: ["rev-parse", "--verify", "HEAD"]), !head.isEmpty
        else {
            return ["exists": false]
        }
        let bases = [base, baseHead].compactMap { $0 }.filter { !$0.isEmpty }
        let n = aheadCount(cwd: dir, tip: "HEAD", bases: bases) ?? 0
        var commits: [[String: Any]] = []
        if n > 0, !bases.isEmpty {
            let against = gitOk(cwd: dir, args: ["rev-parse", "--verify", "--quiet", "\(bases[0])^{commit}"]) ? bases[0] : bases.last!
            let logText = gitOut(cwd: dir, args: ["log", "-50", "--format=%H %s", "HEAD", "--not", against, "--"]) ?? ""
            for line in logText.components(separatedBy: .newlines) where !line.isEmpty {
                if let sp = line.firstIndex(of: " ") {
                    commits.append([
                        "hash": String(line[..<sp]),
                        "subject": String(line[line.index(after: sp)...].prefix(200)),
                    ])
                }
            }
        }
        let subject = String((gitOut(cwd: dir, args: ["log", "-1", "--format=%s"]) ?? "").prefix(200))
        let branch = gitOut(cwd: dir, args: ["symbolic-ref", "--short", "-q", "HEAD"]) ?? ""
        return [
            "exists": true,
            "head": head,
            "subject": subject,
            "branch": branch,
            "ahead": n,
            "dirty": isDirty(cwd: dir),
            "commits": commits,
        ]
    }

    private static func merge(root: URL, wtDir: URL, branch: String) throws -> [String: Any] {
        let dir = try verifyOwnWorktree(root: root, wtDir: wtDir)
        guard let head = gitOut(cwd: dir, args: ["rev-parse", "--verify", "HEAD"]) else {
            return ["merged": false, "reason": "failed", "message": "the worktree has no commit"]
        }
        if isDirty(cwd: dir) { return ["merged": false, "reason": "dirty"] }
        let into = gitOut(cwd: root, args: ["symbolic-ref", "--short", "-q", "HEAD"]) ?? ""
        if !gitOk(cwd: root, args: ["merge-base", "--is-ancestor", head, "HEAD"]) {
            if let busy = gitOpUnderWay(root: root) {
                return ["merged": false, "reason": "conflict", "message": "the folder is in the middle of something else (\(busy))"]
            }
            let check = runGit(cwd: root, args: ["merge-tree", "--write-tree", "HEAD", head])
            if check.exitCode == 1 {
                return ["merged": false, "reason": "conflict", "message": "the branches conflict"]
            }
            let res = runGit(cwd: root, args: ["-c", "merge.autostash=false", "merge", "--no-ff", "--no-edit", "-m", "Merge branch '\(branch)'", head])
            if res.exitCode != 0 {
                if gitOpUnderWay(root: root) != nil { _ = runGit(cwd: root, args: ["merge", "--abort"]) }
                let msg = String(res.combined.prefix(400))
                let reason = (msg.localizedCaseInsensitiveContains("conflict") || msg.localizedCaseInsensitiveContains("overwritten")) ? "conflict" : "failed"
                return ["merged": false, "reason": reason, "message": msg]
            }
        }
        let (removed, msg) = dropWorktree(root: root, dir: dir, branch: branch, force: false)
        var out: [String: Any] = [
            "merged": true,
            "into": into,
            "head": gitOut(cwd: root, args: ["rev-parse", "--verify", "HEAD"]) ?? "",
            "removed": removed,
        ]
        if let msg { out["message"] = msg }
        return out
    }

    private static func remove(root: URL, wtDir: URL, branch: String, base: String, baseHead: String, force: Bool) throws -> [String: Any] {
        let dir = try verifyOwnWorktree(root: root, wtDir: wtDir)
        let exists = FileManager.default.fileExists(atPath: dir.path)
        let dirty = exists && isDirty(cwd: dir)
        let ref = "refs/heads/\(branch)"
        let hasBranch = !branch.isEmpty && gitOk(cwd: root, args: ["show-ref", "--verify", "--quiet", ref])
        var tips: [String] = []
        if hasBranch { tips.append(ref) }
        if exists, let head = gitOut(cwd: dir, args: ["rev-parse", "--verify", "HEAD"]) { tips.append(head) }
        let bases = [base, baseHead].filter { !$0.isEmpty }
        var ahead = 0
        for tip in tips {
            let n = aheadCount(cwd: root, tip: tip, bases: bases) ?? 1
            if n > ahead { ahead = n }
        }
        if (dirty || ahead > 0) && !force {
            return ["removed": false, "reason": "unmerged", "ahead": ahead, "dirty": dirty]
        }
        let (removed, msg) = dropWorktree(root: root, dir: dir, branch: "", force: dirty || force)
        let branchGone = removed && hasBranch && gitOk(cwd: root, args: ["branch", "-D", "--", branch])
        var out: [String: Any] = ["removed": removed, "branchGone": branchGone]
        if let msg { out["message"] = msg }
        return out
    }

    private static func verifyOwnWorktree(root: URL, wtDir: URL) throws -> URL {
        let base = worktreesBaseURL.standardizedFileURL.resolvingSymlinksInPath().path
        let dir = wtDir.standardizedFileURL.resolvingSymlinksInPath()
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard dir.path.hasPrefix(prefix) else { throw wtError("not a worktree of a project: \(dir.path)") }
        let parts = String(dir.path.dropFirst(prefix.count)).split(separator: "/").map(String.init)
        guard parts.count == 2, isValidId(parts[0]), isValidId(parts[1]) else {
            throw wtError("not a worktree of a project: \(dir.path)")
        }
        let list = gitOut(cwd: root, args: ["worktree", "list", "--porcelain"]) ?? ""
        let found = list.components(separatedBy: .newlines).contains { line in
            guard line.hasPrefix("worktree ") else { return false }
            let p = String(line.dropFirst("worktree ".count)).trimmingCharacters(in: .whitespaces)
            return URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path == dir.path
        }
        guard found else { throw wtError("this repository has no worktree \(dir.path)") }
        return dir
    }

    private static func dropWorktree(root: URL, dir: URL, branch: String, force: Bool) -> (Bool, String?) {
        var args = ["worktree", "remove"]
        if force { args.append("--force") }
        args.append(dir.path)
        let res = runGit(cwd: root, args: args)
        if res.exitCode != 0 { return (false, String(res.combined.prefix(400))) }
        if !branch.isEmpty { _ = gitOk(cwd: root, args: ["branch", force ? "-D" : "-d", "--", branch]) }
        let parent = dir.deletingLastPathComponent()
        if let items = try? FileManager.default.contentsOfDirectory(atPath: parent.path), items.isEmpty {
            try? FileManager.default.removeItem(at: parent)
        }
        return (true, nil)
    }

    private static func gitOpUnderWay(root: URL) -> String? {
        for marker in ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply"] {
            guard let p = gitOut(cwd: root, args: ["rev-parse", "--git-path", marker]) else { continue }
            let full = p.hasPrefix("/") ? p : root.appendingPathComponent(p).path
            if FileManager.default.fileExists(atPath: full) { return marker }
        }
        return nil
    }

    private static func aheadCount(cwd: URL, tip: String, bases: [String]) -> Int? {
        for b in bases {
            if let s = gitOut(cwd: cwd, args: ["rev-list", "--count", tip, "--not", b, "--"]), let n = Int(s) {
                return n
            }
        }
        return nil
    }

    private static func isDirty(cwd: URL) -> Bool {
        !(gitOut(cwd: cwd, args: ["status", "--porcelain"]) ?? "").isEmpty
    }

    private static func gitOk(cwd: URL, args: [String]) -> Bool { runGit(cwd: cwd, args: args).exitCode == 0 }

    private static func gitOut(cwd: URL, args: [String]) -> String? {
        let r = runGit(cwd: cwd, args: args)
        return r.exitCode == 0 ? r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    private struct GitResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        var combined: String {
            [stdout.trimmingCharacters(in: .whitespacesAndNewlines), stderr.trimmingCharacters(in: .whitespacesAndNewlines)]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
    }

    private static func runGit(cwd: URL, args: [String]) -> GitResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_EDITOR"] = "true"
        proc.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return GitResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return GitResult(
            exitCode: proc.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }

    private static func isValidId(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    private static func isValidBranch(_ s: String) -> Bool {
        guard let first = s.first, first.isASCII && (first.isLetter || first.isNumber || first == "_") else { return false }
        return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "/" || $0 == "-") }
    }

    private static func wtError(_ message: String) -> Error {
        NSError(domain: "LeashWorktree", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
