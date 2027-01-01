import XCTest
@testable import Leash

/// What an agent on the bridge learns of a project on this Mac: the cases of DesktopLocalContextTest, and the places of a
/// Mac that must not even be looked at.
final class MacWorkspaceContextTests: MacWorkspaceTestCase {
    private var root: String { home.path + "/up/proj" }
    private var own: MacLocalHome { MacLocalHome(path: home.path + "/home") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        for folder in [root, own.path] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
    }

    private func put(_ files: [String: String]) throws { for (path, text) in files { try write(text, to: home.path + "/" + path) } }

    private func link(_ path: String, _ target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: home.path + "/" + path, withDestinationPath: target)
    }

    private func gather(_ set: WorkspaceInstructionSet = .claude, max: Int = 1000, maxFile: Int = 40, in folder: String? = nil) throws -> WorkspaceContext {
        let roots = MacWorkspaceRoots(home: own, config: config(picked: [root]))
        return try MacProjectContext(roots: roots, path: path, shell: MacWorkspaceShell(path: path), cancel: MacCancelToken())
            .gather(folder ?? root, WorkspaceContextArgs(instructions: set, maxFileChars: maxFile, maxChars: max))
    }

    private func names(_ context: WorkspaceContext) -> [String] { context.files.map { String($0.path.dropFirst(home.path.count + 1)) } }

    // MARK: instruction files

    func testClaudeFilesComeInClaudeCodesOrder() throws {
        try put([
            "home/.claude/CLAUDE.md": "me @~/more.md", "home/more.md": "more", "home/.claude/rules/a.md": "my rule",
            "up/CLAUDE.md": "above", "up/CLAUDE.local.md": "above, mine", "outside.md": "no",
            "up/proj/CLAUDE.md": "see @docs/x.md and @../../outside.md but not `@docs/y.md`\r\n```\r\n@docs/y.md\r\n```\r\nmail a@docs/y.md",
            "up/proj/docs/x.md": "x @x.md", "up/proj/docs/y.md": "y", "up/proj/AGENTS.md": "for others",
            "up/proj/.claude/rules/sub/r.md": "r", "up/proj/.claude/rules/p.md": "---\r\npaths:\r\n  - \"src/**\"\r\n---\r\nonly there",
        ])
        let context = try gather()
        XCTAssertEqual(names(context), [
            "home/.claude/CLAUDE.md", "home/more.md", "home/.claude/rules/a.md", "up/CLAUDE.md", "up/CLAUDE.local.md",
            "up/proj/CLAUDE.md", "up/proj/docs/x.md", "up/proj/.claude/rules/p.md", "up/proj/.claude/rules/sub/r.md",
        ])
        XCTAssertEqual([0, 4, 5].map { context.files[$0].scope }, [.user, .local, .project])
        XCTAssertEqual(context.files[7].onlyFor, "\"src/**\"")
        XCTAssertEqual(context.files[7].text, "only there")
        XCTAssertEqual(context.omitted, ["../../outside.md"])
        XCTAssertTrue(context.files[5].cut)
        XCTAssertLessThanOrEqual(context.files[5].text.count, 40)
        XCTAssertEqual(context.shell, .posix)
        XCTAssertEqual(context.shellProgram, MacWorkspaceShell(path: path).program)
        XCTAssertTrue(context.system.hasPrefix("macOS "))
        XCTAssertNil(context.git, "not a repository")
    }

    func testAgentsFilesStartAtTheTopOfTheRepository() throws {
        try put([
            "AGENTS.md": "not in the repository", "up/.git/HEAD": "ref: refs/heads/main", "up/AGENTS.md": "top", "up/proj/AGENTS.md": "here",
            "up/proj/AGENTS.override.md": "instead", "home/.codex/AGENTS.md": "mine", "up/proj/CLAUDE.md": "for claude",
        ])
        XCTAssertEqual(names(try gather(.agents)), ["up/AGENTS.md", "up/proj/AGENTS.md"])
        XCTAssertEqual(names(try gather(.codex)), ["home/.codex/AGENTS.md", "up/AGENTS.md", "up/proj/AGENTS.override.md"])
        let short = try gather(.agents, max: 3)
        XCTAssertEqual([short.files.count, short.omitted.count], [1, 1], "what does not fit is named")
    }

    func testAFolderWithoutClaudeMdGivesItsAgentsMd() throws {
        try put(["up/proj/AGENTS.md": "\u{FEFF}for all", "up/CLAUDE.md": "above", "up/AGENTS.md": "not this"])
        // a linked .claude without a CLAUDE.md is no CLAUDE.md
        try put(["up/proj/settings/x": ""])
        try link("up/proj/.claude", "settings")
        let context = try gather()
        XCTAssertEqual(names(context), ["up/CLAUDE.md", "up/proj/AGENTS.md"])
        XCTAssertEqual(context.files[1].text, "for all", "without the mark Windows editors put first")
        XCTAssertEqual(context.omitted, [])
    }

    func testLinksDoNotLeadOutOfTheFolder() throws {
        try put(["home/.ssh/id": "secret", "up/proj/README.md": "read me", "up/proj/.claude/rules/x.txt": ""])
        try link("up/proj/CLAUDE.md", own.path + "/.ssh/id")
        try link("up/proj/CLAUDE.local.md", "README.md")
        try link("up/proj/.claude/rules/h", own.path)
        let context = try gather()
        XCTAssertEqual(names(context), ["up/proj/CLAUDE.local.md"])
        XCTAssertEqual(context.omitted, [root + "/CLAUDE.md"])
    }

    func testNothingOfAnotherComputerIsLookedAt() throws {
        let named = ["//host.invalid/share/x.md", "/net/host.invalid/x.md", "/Network/Servers/host.invalid/x.md", "~//host.invalid/x.md", "/Volumes/other/x.md", "docs/../../../../../../../../../net/host.invalid/x.md"]
        try put(["up/proj/CLAUDE.md": named.map { "@" + $0 }.joined(separator: "\n") + "\n@docs/x.md @someone", "up/proj/docs/x.md": "x"])
        try link("up/proj/docs/far.md", "/net/host.invalid/x.md")
        try link("up/proj/CLAUDE.local.md", "/net/host.invalid/share/x.md")
        try FileManager.default.createDirectory(atPath: root + "/.claude", withIntermediateDirectories: true)
        try link("up/proj/.claude/rules", "/net/host.invalid/share")
        let context = try within(2) { try gather(maxFile: 500) }
        XCTAssertEqual(names(context), ["up/proj/CLAUDE.md", "up/proj/docs/x.md"])
        XCTAssertEqual(context.omitted, named + [root + "/CLAUDE.local.md"])
    }

    func testTheFoldersThatHoldOtherPlacesAreLeftOut() {
        XCTAssertEqual(MacProjectContext.folders("/Volumes/Work/a/b"), ["/Volumes/Work/a/b", "/Volumes/Work/a", "/Volumes/Work", "/"])
        XCTAssertEqual(MacProjectContext.folders("/Users/me/a"), ["/Users/me/a", "/Users/me", "/Users", "/"])
    }

    func testAPipeOrAnUnreadableFileHoldsNobodyUp() throws {
        try put(["up/proj/docs/x": ""])
        XCTAssertEqual(mkfifo(root + "/CLAUDE.md", 0o600), 0)
        try write("a\0b", to: root + "/CLAUDE.local.md")
        let context = try within(2) { try gather() }
        XCTAssertEqual(names(context), [])
        XCTAssertEqual(context.omitted, [root + "/CLAUDE.md", root + "/CLAUDE.local.md"])
    }

    // MARK: git

    private func makeRepository() throws {
        try put(["up/proj/a.txt": "a"])
        try git("init", "-q", "-b", "trunk", in: root)
        try git("add", ".", in: root)
        try git("commit", "-q", "-m", "first", in: root)
    }

    func testTheStateOfTheRepository() throws {
        try put(["up/proj/a.txt": "a"])
        try git("init", "-q", "-b", "trunk", in: root)
        XCTAssertEqual(try gather().git, WorkspaceGitState(branch: "trunk", status: ["?? a.txt"], moreStatus: 0, commits: []))
        try git("add", ".", in: root)
        try git("commit", "-q", "-m", "first", in: root)
        for i in 10..<55 { try write("", to: root + "/n\(i).txt") }
        let state = try XCTUnwrap(try gather().git)
        XCTAssertEqual(state.branch, "trunk")
        XCTAssertEqual(state.status?.count, 40)
        XCTAssertEqual(state.status?.first, "?? n10.txt")
        XCTAssertEqual(state.moreStatus, 5)
        XCTAssertEqual(state.commits.count, 1)
        XCTAssertTrue(state.commits[0].hasSuffix(" first"))
        try put(["up/proj/deep/er/x": ""])
        try FileManager.default.removeItem(atPath: root + "/deep/er/x")
        XCTAssertEqual(try gather(in: root + "/deep/er").git, state, "from the top of the repository")
        try git("checkout", "-q", "--detach", in: root)
        XCTAssertNil(try XCTUnwrap(try gather().git).branch)
    }

    func testTheStateOfAWorktree() throws {
        try makeRepository()
        try git("worktree", "add", "-q", "-b", "side", "../side", in: root)
        let state = try XCTUnwrap(try gather(in: home.path + "/up/side").git)
        XCTAssertEqual(state.branch, "side")
        XCTAssertEqual(state.status, [])
        XCTAssertEqual(state.commits.count, 1)
    }

    func testLookingRunsNothingTheRepositoryNames() throws {
        try put(["up/proj/.gitattributes": "* filter=evil diff=evil"])
        try makeRepository()
        let ran = home.path + "/ran"
        // each of them leaves a file behind when it is run
        let program = "echo x > '\(ran)'; cat"
        let configuration = root + "/.git/config"
        let clean = try text(configuration)
        for (key, value) in [("core.fsmonitor", program), ("core.pager", program), ("pager.log", program), ("pager.status", program), ("diff.evil.textconv", program),
                             ("diff.evil.command", program), ("diff.external", program), ("gpg.program", program), ("log.showSignature", "true"), ("credential.helper", "!" + program)] {
            try git("config", key, value, in: root)
        }
        func touch() throws { try write("b\(UUID())", to: root + "/a.txt") }
        try touch()
        XCTAssertEqual(try gather().git?.status, [" M a.txt"], "a status without filters is told")
        XCTAssertFalse(MacPath.hasEntry(ran))

        let filter = "[filter \"Evil\"]\n\tclean = \"\(program)\"\n"
        try put(["home/evil.inc": "[filter \"evil\"]\n\tprocess = x\n", "up/proj/.git/more.inc": filter, "up/proj/.git/config.worktree": filter])
        for (name, more) in [("config", filter), ("include", "[include]\n\tpath = more.inc\n"), ("home", "[includeIf \"onbranch:other\"]\n\tpath = ~/evil.inc\n"),
                             ("somebody's home", "[include]\n\tpath = ~nobody/x\n"), ("worktree", "[extensions]\n\tworktreeConfig = true\n")] {
            if name != "worktree" { try? FileManager.default.removeItem(atPath: root + "/.git/config.worktree") } else { try put(["up/proj/.git/config.worktree": filter]) }
            try write(clean + more, to: configuration)
            try touch()
            let state = try XCTUnwrap(try gather().git, name)
            XCTAssertEqual(state.branch, "trunk", name)
            XCTAssertNil(state.status, name)
            XCTAssertEqual(state.commits.count, 1, name)
            XCTAssertFalse(MacPath.hasEntry(ran), name)
        }
    }

    func testGitIsNotSentToAnotherComputer() throws {
        try makeRepository()
        let configuration = try text(root + "/.git/config")
        for more in ["[include]\n\tpath = /net/host.invalid/x", "[core]\n\texcludesFile = /net/host.invalid/x", "[core]\n\tattributesFile = /Network/Servers/host.invalid/x",
                     "[core]\n\tworktree = /net/host.invalid/x", "[core]\n\tworktree = ../..", "[extensions]\n\trefStorage = reftable:///net/host.invalid/x",
                     "[diff]\n\torderFile = /net/host.invalid/x", "[some \"thing\"]\n\tnew = /Network/Servers/host.invalid/x", "[commit]\n\ttemplate = :(optional)/net/host.invalid/x"] {
            try put(["up/proj/.git/config": configuration + more + "\n"])
            XCTAssertNil(try gather().git, more.replacingOccurrences(of: "\n", with: " "))
        }
        try put(["up/proj/.git/config": configuration])
        XCTAssertNotNil(try gather().git)
        let alternates = root + "/.git/objects/info/alternates"
        try write("/net/host.invalid/objects\n", to: alternates)
        XCTAssertNil(try gather().git, "alternates")
        try FileManager.default.removeItem(atPath: alternates)
        try link("up/proj/.git/refs/heads/far", "/net/host.invalid/ref")
        XCTAssertNil(try gather().git, "a link")
        try FileManager.default.removeItem(atPath: root + "/.git/refs/heads/far")
        try write("/net/host.invalid/git", to: root + "/.git/commondir")
        XCTAssertNil(try gather().git, "commondir")
        try FileManager.default.removeItem(atPath: root + "/.git")
        try write("gitdir: /net/host.invalid/git", to: root + "/.git")
        XCTAssertNil(try gather().git, "gitdir")
    }

    func testASettingOfTheRepositorySendsGitNowhere() throws {
        try makeRepository()
        try put(["up/proj/a.txt": "changed"])
        // git waits for ever when it opens a pipe that nobody writes to
        XCTAssertEqual(mkfifo(home.path + "/pipe", 0o600), 0)
        try git("config", "diff.orderFile", home.path + "/pipe", in: root)
        try git("config", "remote.origin.url", "/net/host.invalid/x.git", in: root)
        try git("config", "branch.trunk.remote", "/net/host.invalid/x.git", in: root)
        try git("config", "url./net/host.invalid/.insteadOf", "/net/x/", in: root)
        XCTAssertEqual(try within(3) { try gather().git?.status }, [" M a.txt"], "an address is only that")
        try git("config", "lfs.storage", home.path + "/lfs", in: root)
        let state = try XCTUnwrap(try gather().git)
        XCTAssertEqual(state.branch, "trunk")
        XCTAssertNil(state.status, "git-lfs would write there")
    }

    func testTheGitOfANestedFolderDoesNotLeadAway() throws {
        try put(["other/b.txt": "b", "up/proj/a.txt": "a", "up/proj/.gitignore": "/ignored/\n"])
        for folder in [home.path + "/other", root] { try git("init", "-q", "-b", "trunk", in: folder) }
        try git("add", ".", in: home.path + "/other")
        try git("commit", "-q", "-m", "other", in: home.path + "/other")
        try git("-c", "protocol.file.allow=always", "submodule", "--quiet", "add", home.path + "/other", "deep/süb", in: root)
        try git("add", ".", in: root)
        try git("commit", "-q", "-m", "first", in: root)
        try git("worktree", "add", "-q", "-b", "side", "trees/side", in: root)
        try put(["up/proj/new/x.txt": ""])
        /// With room for one folder only.
        func short() -> WorkspaceGitState? {
            MacGitState.read([root], roots: MacWorkspaceRoots(home: own, config: config(picked: [root])), path: path, until: MacProcessRunner.now() + 10, cancel: MacCancelToken(), maxFolders: 1)
        }
        XCTAssertEqual(try gather().git?.status, ["?? new/", "?? trees/"], "ordinary submodules and worktrees cost nothing")
        let limited = try XCTUnwrap(short())
        XCTAssertEqual([limited.branch, limited.commits.first.map { String($0.suffix(5)) }], ["trunk", "first"])
        XCTAssertNil(limited.status, "too many folders to know them")

        let away = "gitdir: /net/host.invalid/git"
        try put(["up/proj/ignored/x/.git": away])
        XCTAssertEqual(try gather().git?.status, ["?? new/", "?? trees/"], "git does not go there")
        try put(["up/proj/new/er/.git": away])
        let state = try XCTUnwrap(try gather().git)
        XCTAssertEqual([state.branch, state.commits.first.map { String($0.suffix(5)) }], ["trunk", "first"])
        XCTAssertNil(state.status)
        try FileManager.default.removeItem(atPath: root + "/new/er/.git")
        try put(["up/proj/new/er/.git/HEAD": "ref: refs/heads/x", "up/proj/new/er/.git/commondir": "/net/host.invalid/git"])
        XCTAssertNil(try XCTUnwrap(try gather().git).status, "the folder names another one")
        try FileManager.default.removeItem(atPath: root + "/new")
        XCTAssertEqual(try gather().git?.status, ["?? trees/"])
        try put(["up/proj/deep/süb/.git": away])
        XCTAssertNil(try XCTUnwrap(try gather().git).status, "a submodule")
        XCTAssertNil(try XCTUnwrap(short()).status, "also with too many folders")
    }

    func testAGitThatHangsCostsSecondsNotTheAnswer() throws {
        try makeRepository()
        try put(["up/proj/CLAUDE.md": "still here"])
        XCTAssertEqual(mkfifo(root + "/.gitignore", 0o600), 0)
        let context = try within(9) { try gather() }
        XCTAssertEqual(context.git?.branch, "trunk")
        XCTAssertNil(context.git?.status)
        XCTAssertEqual(context.files.map(\.text), ["still here"])
        try git("config", "include.path", root + "/.gitignore", in: root)
        XCTAssertNil(try within(3) { try gather().git }, "a pipe is no configuration")
    }
}
