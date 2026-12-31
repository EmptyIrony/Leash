import Foundation

/// Runs Leash's project task git worktree operations (`create`, `status`, `merge`, `remove`) locally on this Mac,
/// matching the exact JSON contract and safety invariants of `bridge/remote/helper.mjs`. Blocks.
struct MacLocalWorktree {
    let roots: MacWorkspaceRoots
    let path: MacToolPath
    let commands: MacBackgroundCommands
    let cancel: MacCancelToken
    /// The bridge waits 120 s for the whole operation, and holds up the git work of every project meanwhile.
    var limit: TimeInterval = 110
    private let start = MacProcessRunner.now()

    init(roots: MacWorkspaceRoots, path: MacToolPath, commands: MacBackgroundCommands, cancel: MacCancelToken, limit: TimeInterval = 110) {
        self.roots = roots
        self.path = path
        self.commands = commands
        self.cancel = cancel
        self.limit = limit
    }

    func execute(payload: [String: Any]) throws -> String {
        let op = ((payload["op"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let args = (payload["args"] as? [String]) ?? []
        func arg(_ i: Int) -> String { i < args.count ? args[i] : "" }
        let obj: [String: Any]
        switch op {
        case "create":
            guard args.count >= 4 else { throw MacWorkspaceError("missing worktree create arguments") }
            obj = try create(cwd: try roots.validated(args[0]), project: args[1], task: args[2], branch: args[3])
        case "status":
            guard !args.isEmpty else { throw MacWorkspaceError("missing worktree status path") }
            // one that is gone is an answer, not an error
            if MacPathWalk.canonical(roots.home.expandTilde(args[0]), near: [roots.home.path]) == nil {
                obj = ["exists": false]
            } else {
                obj = try status(dir: try roots.validated(args[0]), base: arg(1), baseHead: arg(2))
            }
        case "merge":
            guard args.count >= 3 else { throw MacWorkspaceError("missing worktree merge arguments") }
            let root = try roots.validatedRepository(args[0])
            let dir = try verifyOwnWorktree(root: root, tree: args[1])
            obj = try commands.whileNothingRuns(in: dir) { try merge(root: root, dir: dir, branch: args[2]) } busy: { Self.busy("merged", $0) }
        case "remove":
            guard args.count >= 2 else { throw MacWorkspaceError("missing worktree remove arguments") }
            let root = try roots.validatedRepository(args[0])
            let dir = try verifyOwnWorktree(root: root, tree: args[1])
            obj = try commands.whileNothingRuns(in: dir) {
                try remove(root: root, dir: dir, branch: arg(2), base: arg(3), baseHead: arg(4), force: arg(5) == "force")
            } busy: { Self.busy("removed", $0) }
        default:
            throw MacWorkspaceError("unknown worktree op: \(op)")
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    /// The refusal while a command in the background still works in the worktree, whether or not work may be lost.
    private static func busy(_ what: String, _ command: String) -> [String: Any] {
        [what: false, "reason": "busy", "message": String(command.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(200))]
    }

    private func create(cwd: String, project: String, task: String, branch: String) throws -> [String: Any] {
        guard MacWorkspaceRoots.isValidId(project), MacWorkspaceRoots.isValidId(task) else { throw MacWorkspaceError("bad id") }
        guard isValidBranch(branch) else { throw MacWorkspaceError("bad branch") }
        guard let shown = try gitOut(cwd: cwd, args: ["rev-parse", "--show-toplevel"]), let root = MacPath.canonical(shown) else {
            return ["supported": false, "reason": "not_git"]
        }
        guard let baseHead = try gitOut(cwd: root, args: ["rev-parse", "--verify", "HEAD"]) else {
            return ["supported": false, "reason": "no_commits"]
        }
        let base = try gitOut(cwd: root, args: ["symbolic-ref", "--short", "-q", "HEAD"]).flatMap { $0.isEmpty ? nil : $0 } ?? baseHead
        let parent = "\(roots.home.worktreesPath)/\(project)"
        let dest = "\(parent)/\(task)"
        if MacPath.hasEntry(dest) {
            return ["supported": false, "reason": "failed", "message": "\(dest) exists already"]
        }
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        var name = branch
        var suffix = 2
        while try gitOk(cwd: root, args: ["show-ref", "--verify", "--quiet", "refs/heads/\(name)"]) {
            name = "\(branch)-\(suffix)"
            suffix += 1
        }
        let addRes: GitResult
        do { addRes = try runGit(cwd: root, args: ["worktree", "add", "-b", name, dest, baseHead]) } catch {
            // half made, and nothing in it is anybody's work
            _ = try? runGit(cwd: root, args: ["worktree", "remove", "--force", "--force", dest], cleanup: true)
            // no `worktree prune`: it also drops worktrees of another computer that shares this repository
            _ = try? runGit(cwd: root, args: ["branch", "-D", "--", name], cleanup: true)
            throw error
        }
        if addRes.exitCode != 0 {
            return ["supported": false, "reason": "failed", "message": String(addRes.combined.prefix(400))]
        }
        let realDest = MacPath.canonical(dest) ?? dest
        // the same folder in the worktree; the worktree itself when git does not have that folder
        let same = cwd == root ? realDest : "\(realDest)/\(MacWorkspaceFolder.relative(cwd, to: root))"
        return [
            "supported": true,
            "root": root,
            "path": realDest,
            "cwd": MacPath.isFolder(same) ? same : realDest,
            "branch": name,
            "base": base,
            "baseHead": baseHead,
            "dirty": try isDirty(cwd: root),
        ]
    }

    private func status(dir: String, base: String, baseHead: String) throws -> [String: Any] {
        guard let head = try gitOut(cwd: dir, args: ["rev-parse", "--verify", "HEAD"]), !head.isEmpty else { return ["exists": false] }
        let bases = [base, baseHead].filter { !$0.isEmpty }
        let n = try aheadCount(cwd: dir, tip: "HEAD", bases: bases) ?? 0
        var commits: [[String: Any]] = []
        if n > 0, !bases.isEmpty {
            let against = try gitOk(cwd: dir, args: ["rev-parse", "--verify", "--quiet", "\(bases[0])^{commit}"]) ? bases[0] : bases.last!
            let logText = try gitOut(cwd: dir, args: ["log", "-50", "--format=%H %s", "HEAD", "--not", against, "--"]) ?? ""
            for line in logText.components(separatedBy: .newlines) where !line.isEmpty {
                if let sp = line.firstIndex(of: " ") {
                    commits.append([
                        "hash": String(line[..<sp]),
                        "subject": String(line[line.index(after: sp)...].prefix(200)),
                    ])
                }
            }
        }
        let subject = String((try gitOut(cwd: dir, args: ["log", "-1", "--format=%s"]) ?? "").prefix(200))
        let branch = try gitOut(cwd: dir, args: ["symbolic-ref", "--short", "-q", "HEAD"]) ?? ""
        return [
            "exists": true,
            "head": head,
            "subject": subject,
            "branch": branch,
            "ahead": n,
            "dirty": try isDirty(cwd: dir),
            "commits": commits,
        ]
    }

    private func merge(root: String, dir: String, branch: String) throws -> [String: Any] {
        guard let head = try gitOut(cwd: dir, args: ["rev-parse", "--verify", "HEAD"]) else {
            return ["merged": false, "reason": "failed", "message": "the worktree has no commit"]
        }
        if try isDirty(cwd: dir) { return ["merged": false, "reason": "dirty"] }
        let into = try gitOut(cwd: root, args: ["symbolic-ref", "--short", "-q", "HEAD"]) ?? ""
        if try !gitOk(cwd: root, args: ["merge-base", "--is-ancestor", head, "HEAD"]) {
            if let busy = try gitOpUnderWay(root: root) {
                return ["merged": false, "reason": "conflict", "message": "the folder is in the middle of something else (\(busy))"]
            }
            let check = try runGit(cwd: root, args: ["merge-tree", "--write-tree", "HEAD", head])
            if check.exitCode == 1 {
                return ["merged": false, "reason": "conflict", "message": "the branches conflict"]
            }
            let res: GitResult
            do {
                res = try runGit(cwd: root, args: ["-c", "merge.autostash=false", "merge", "--no-ff", "--no-edit", "-m", "Merge branch '\(branch)'", head])
            } catch {
                _ = try? runGit(cwd: root, args: ["merge", "--abort"], cleanup: true)
                throw error
            }
            if res.exitCode != 0 {
                if (try? gitOpUnderWay(root: root)) != nil { _ = try? runGit(cwd: root, args: ["merge", "--abort"], cleanup: true) }
                let msg = String(res.combined.prefix(400))
                let reason = (msg.localizedCaseInsensitiveContains("conflict") || msg.localizedCaseInsensitiveContains("overwritten")) ? "conflict" : "failed"
                return ["merged": false, "reason": reason, "message": msg]
            }
        }
        let (removed, msg) = dropWorktree(root: root, dir: dir, branch: branch, force: false)
        var out: [String: Any] = [
            "merged": true,
            "into": into,
            "head": (try? gitOut(cwd: root, args: ["rev-parse", "--verify", "HEAD"])) ?? "",
            "removed": removed,
        ]
        if let msg { out["message"] = msg }
        return out
    }

    private func remove(root: String, dir: String, branch: String, base: String, baseHead: String, force: Bool) throws -> [String: Any] {
        let exists = MacPath.isFolder(dir)
        let dirty = try exists && isDirty(cwd: dir)
        let ref = "refs/heads/\(branch)"
        let hasBranch = try !branch.isEmpty && gitOk(cwd: root, args: ["show-ref", "--verify", "--quiet", ref])
        var tips: [String] = []
        if hasBranch { tips.append(ref) }
        if exists, let head = try gitOut(cwd: dir, args: ["rev-parse", "--verify", "HEAD"]) { tips.append(head) }
        let bases = [base, baseHead].filter { !$0.isEmpty }
        var ahead = 0
        for tip in tips {
            let n = try aheadCount(cwd: root, tip: tip, bases: bases) ?? 1
            if n > ahead { ahead = n }
        }
        if (dirty || ahead > 0) && !force {
            return ["removed": false, "reason": "unmerged", "ahead": ahead, "dirty": dirty]
        }
        let (removed, msg) = dropWorktree(root: root, dir: dir, branch: "", force: dirty || force)
        let branchGone = removed && hasBranch && ((try? gitOk(cwd: root, args: ["branch", "-D", "--", branch])) ?? false)
        var out: [String: Any] = ["removed": removed, "branchGone": branchGone]
        if let msg { out["message"] = msg }
        return out
    }

    /// The canonical path of a worktree of this repository that Leash made. Its folder may be gone already.
    private func verifyOwnWorktree(root: String, tree: String) throws -> String {
        let asked = roots.home.expandTilde(tree)
        let name = (asked as NSString).lastPathComponent
        let parent = MacPathWalk.canonical((asked as NSString).deletingLastPathComponent, near: [root, roots.home.path])
        let dir = MacPathWalk.canonical(asked, near: [root, roots.home.path]) ?? parent.map { "\($0)/\(name)" } ?? asked
        guard MacWorkspaceRoots.managedWorktree(dir, home: roots.home) == dir else {
            throw MacWorkspaceError("not a worktree of a project: \(dir)")
        }
        let list = try gitOut(cwd: root, args: ["worktree", "list", "--porcelain"]) ?? ""
        let found = list.split(whereSeparator: \.isNewline).contains { line in
            guard line.hasPrefix("worktree ") else { return false }
            let listed = String(line.dropFirst("worktree ".count))
            return listed == dir || MacPathWalk.canonical(listed, near: [root]) == dir
        }
        guard found else { throw MacWorkspaceError("this repository has no worktree \(dir)") }
        return dir
    }

    private func dropWorktree(root: String, dir: String, branch: String, force: Bool) -> (Bool, String?) {
        var args = ["worktree", "remove"]
        if force { args.append("--force") }
        args.append(dir)
        let res: GitResult
        do { res = try runGit(cwd: root, args: args) } catch { return (false, error.localizedDescription) }
        if res.exitCode != 0 { return (false, String(res.combined.prefix(400))) }
        if !branch.isEmpty { _ = try? gitOk(cwd: root, args: ["branch", force ? "-D" : "-d", "--", branch]) }
        // goes only when it is empty
        rmdir((dir as NSString).deletingLastPathComponent)
        return (true, nil)
    }

    private func gitOpUnderWay(root: String) throws -> String? {
        for marker in ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply"] {
            guard let p = try gitOut(cwd: root, args: ["rev-parse", "--git-path", marker]) else { continue }
            let full = p.hasPrefix("/") ? p : "\(root)/\(p)"
            if MacPath.hasEntry(full) { return marker }
        }
        return nil
    }

    private func aheadCount(cwd: String, tip: String, bases: [String]) throws -> Int? {
        for b in bases {
            if let s = try gitOut(cwd: cwd, args: ["rev-list", "--count", tip, "--not", b, "--"]), let n = Int(s) {
                return n
            }
        }
        return nil
    }

    /// Also true when git cannot tell: then nothing may be thrown away.
    private func isDirty(cwd: String) throws -> Bool {
        try gitOut(cwd: cwd, args: ["status", "--porcelain"]) != ""
    }

    private func gitOk(cwd: String, args: [String]) throws -> Bool { try runGit(cwd: cwd, args: args).exitCode == 0 }

    private func gitOut(cwd: String, args: [String]) throws -> String? {
        let r = try runGit(cwd: cwd, args: args)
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

    /// Throws when it was stopped. `cleanup`: puts right what a stopped command left, so it runs when the time is up too.
    private func runGit(cwd: String, args: [String], cleanup: Bool = false) throws -> GitResult {
        let left = limit - (MacProcessRunner.now() - start)
        guard cleanup || (left > 0 && !cancel.isCancelled) else { throw stopped }
        let environment = path.environment(["LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0", "GIT_EDITOR": "true"])
        let run = try MacProcessRunner.run(
            .init(executable: "/usr/bin/git", arguments: args, directory: cwd, environment: environment,
                  timeout: cleanup ? 10 : left, cap: 1024 * 1024),
            cancel: cleanup ? MacCancelToken() : cancel
        )
        if !cleanup, run.timedOut || run.cancelled { throw stopped }
        return GitResult(exitCode: run.exitCode ?? -1, stdout: run.stdout.text, stderr: run.stderr.text)
    }

    private var stopped: MacWorkspaceError {
        MacWorkspaceError(cancel.isCancelled ? "cancelled" : "git did not finish within \(Int(limit)) s")
    }

    private func isValidBranch(_ s: String) -> Bool {
        guard let first = s.first, first.isASCII && (first.isLetter || first.isNumber || first == "_") else { return false }
        return s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "/" || $0 == "-") }
    }
}
