import XCTest
@testable import Leash

/// What the bridge may ask of this Mac: the folders the user allowed, their worktrees, and nothing after a cancel.
final class MacWorkspaceHostTests: MacWorkspaceTestCase {
    private var executor: MacLocalWorkspaceExecutor!
    private var mcp: MacLocalMcpManager!

    override func setUpWithError() throws {
        try super.setUpWithError()
        executor = MacLocalWorkspaceExecutor(home: home, path: path)
        mcp = MacLocalMcpManager(path: path)
    }

    override func tearDownWithError() throws {
        executor?.stopAll()
        executor?.waitUntilIdle(5)
        try super.tearDownWithError()
    }

    private func ask(_ kind: WorkspaceRequestKind, root: String?, _ payload: [String: Any], id: String = "1", _ config: MacLocalWorkspaceConfig) async throws -> WorkspaceResponseFrame {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        return await executor.execute(req: WorkspaceRequestPush(id: id, kind: kind, root: root, payload: json, timeoutMs: 1000), config: config, mcp: mcp)
    }

    private func read(_ file: String, root: String?, _ config: MacLocalWorkspaceConfig) async throws -> WorkspaceResponseFrame {
        try await ask(call(.read, read: readArgs(file)), root: root, config)
    }

    private func ask(_ tool: WorkspaceToolPayload, root: String?, id: String = "1", _ config: MacLocalWorkspaceConfig) async throws -> WorkspaceResponseFrame {
        await executor.execute(req: WorkspaceRequestPush(id: id, kind: .workspaceTool, root: root, payload: try json(tool), timeoutMs: 1000), config: config, mcp: mcp)
    }

    private func bash(_ command: String, id: String, _ config: MacLocalWorkspaceConfig) async throws -> WorkspaceResponseFrame {
        try await ask(call(.bash, bash: bashArgs(command)), root: project, id: id, config)
    }

    private func object(_ frame: WorkspaceResponseFrame) throws -> [String: Any] {
        XCTAssertNil(frame.error)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(frame.payload).utf8)) as? [String: Any])
    }

    private func worktree(_ op: String, root: String, _ args: [String], _ config: MacLocalWorkspaceConfig) async throws -> [String: Any] {
        try object(try await ask(.worktree, root: root, ["op": op, "args": args], config))
    }

    // MARK: roots

    func testOnlyAFolderTheUserPickedIsARoot() async throws {
        try write("key", to: home.path + "/.ssh/id")
        try write("hello", to: project + "/a.txt")
        for root in ["~/.ssh", "~", "/", home.path] {
            for config in [config(), config(picked: [project]), config(allowed: [project]), config(allowed: [project], picked: ["~"])] {
                let answer = try await read(root == "~/.ssh" ? "id" : ".ssh/id", root: root, config)
                XCTAssertFalse(answer.ok, "\(root) \(config.permittedRoots)")
                XCTAssertTrue(try XCTUnwrap(answer.error).contains("not a folder the user allowed"), answer.error ?? "")
            }
        }
        for kind in [WorkspaceRequestKind.browse, .readFile, .readFileChunk, .shell] {
            let answer = try await ask(kind, root: "~/.ssh", ["path": "id", "command": "true"], config(picked: [project]))
            XCTAssertFalse(answer.ok, "\(kind)")
        }
        let nothingYet = try await read("a.txt", root: project, config())
        XCTAssertFalse(nothingYet.ok)
        for config in [config(picked: [project]), config(allowed: ["~/project"]), config(allowed: ["~"])] {
            let answer = try await read("a.txt", root: "~/project", config)
            XCTAssertTrue(answer.ok, answer.error ?? "")
        }
        let missing = try await read("a.txt", root: nil, config(picked: [project]))
        XCTAssertEqual(missing.error, "workspace root is missing")
    }

    func testALinkCannotPassForAPickedFolder() async throws {
        try write("key", to: home.path + "/.ssh/id")
        try FileManager.default.createSymbolicLink(atPath: project + "/link", withDestinationPath: home.path + "/.ssh")
        let answer = try await read("id", root: project + "/link", config(picked: [project]))
        XCTAssertFalse(answer.ok)
    }

    func testPickedFoldersAreRemembered() throws {
        var config = MacLocalWorkspaceConfig()
        XCTAssertTrue(config.notePicked("~/project", home: home))
        XCTAssertFalse(config.notePicked(project + "/", home: home), "the same folder")
        XCTAssertFalse(config.notePicked("~/gone", home: home))
        XCTAssertEqual(config.pickedRoots, [project])
        XCTAssertEqual(config.permittedRoots, [project])
        config.allowedRoots = ["~/other"]
        XCTAssertEqual(config.permittedRoots, ["~/other"], "the list in Settings replaces them")
    }

    /// The answer to the question in the forms: without it the home folder and what is above it stay closed.
    func testTheWholeHomeNeedsAYes() throws {
        var config = MacLocalWorkspaceConfig()
        for broad in ["~", home.path + "/", (home.path as NSString).deletingLastPathComponent, "/"] {
            XCTAssertTrue(config.needsConsent(broad, home: home), broad)
            XCTAssertFalse(config.notePicked(broad, home: home), broad)
        }
        XCTAssertEqual(config.pickedRoots, [])
        XCTAssertTrue(MacLocalWorkspaceConfig.isBroad("/Volumes/Backup", home: home))
        XCTAssertFalse(MacLocalWorkspaceConfig.isBroad("/Volumes/Backup/code", home: home))
        XCTAssertFalse(config.needsConsent(project, home: home))
        XCTAssertEqual(config.proposal(["~", project], home: home), project)
        XCTAssertNil(config.proposal(["~"], home: home))

        XCTAssertTrue(config.notePicked(project, home: home))
        XCTAssertTrue(config.notePicked("~", agreed: true, home: home))
        XCTAssertEqual(config.pickedRoots, [home.path], "the project is in it")
        XCTAssertFalse(config.needsConsent("~", home: home), "asked once")
        XCTAssertFalse(config.notePicked(project, home: home))
        config.allowedRoots = [project]
        XCTAssertFalse(config.needsConsent("/", home: home), "the list in Settings decides")
    }

    func testSkillsOfAFolderThatIsNotAllowedStayHidden() async throws {
        try write("---\nname: own\n---\nmine", to: project + "/.claude/skills/own/SKILL.md")
        try write("---\nname: global\n---\nall", to: home.path + "/.claude/skills/global/SKILL.md")
        try write("key", to: home.path + "/key")
        let hidden = try await ask(.readSkill, root: project, ["name": "own"], config())
        XCTAssertFalse(hidden.ok)
        let shown = try await ask(.readSkill, root: project, ["name": "own"], config(picked: [project]))
        XCTAssertTrue(shown.ok, shown.error ?? "")
        let other = home.path + "/other"
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        let global = try await ask(.readSkill, root: project, ["name": "global"], config(picked: [other]))
        XCTAssertTrue(global.ok, global.error ?? "")
        let outside = try await ask(.readSkill, root: nil, ["name": "global", "file": "../../../key"], config(picked: [other]))
        XCTAssertFalse(outside.ok)
    }

    /// Also what needs no folder: MCP servers and the skills of the home folder.
    func testWithoutAFolderNothingIsOpen() async throws {
        try write("hello", to: project + "/a.txt")
        try write("---\nname: global\n---\nall", to: home.path + "/.claude/skills/global/SKILL.md")
        let servers = [try makeServer("notes")]
        _ = await mcp.reload(configs: servers)
        let payload: [String: Any] = ["name": "global", "serverId": "notes", "tool": "t", "path": "a.txt", "command": "true", "op": "status", "args": [String]()]
        let kinds: [WorkspaceRequestKind] = [.workspaceTool, .readSkill, .mcpListTools, .mcpCallTool, .browse, .readFile, .readFileChunk, .shell, .worktree, .projectContext]
        for kind in kinds {
            for root in [project, nil] {
                let answer = try await ask(kind, root: root, payload, config())
                XCTAssertFalse(answer.ok, "\(kind)")
                XCTAssertNil(answer.payload, "\(kind)")
            }
        }
        let called = try await ask(.mcpCallTool, root: project, payload, config(picked: [project]))
        XCTAssertTrue(called.ok, called.error ?? "")
    }

    /// As with a repository on another volume: its worktrees are in the home folder all the same.
    func testARepositoryOutsideOfTheHomeFolder() async throws {
        let raw = NSTemporaryDirectory() + "leash-elsewhere-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: raw, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: raw) }
        let repository = try XCTUnwrap(MacPath.canonical(raw))
        try write("a", to: repository + "/a.txt")
        try git("init", "-q", in: repository)
        try git("add", ".", in: repository)
        try git("commit", "-q", "-m", "one", in: repository)
        let config = config(picked: [repository])
        let made = try await worktree("create", root: repository, [repository, "p1", "t1", "leash/t1"], config)
        let tree = try XCTUnwrap(made["path"] as? String)
        XCTAssertTrue(MacPath.isInside(tree, home.path))
        let shown = try await read("a.txt", root: tree, config)
        XCTAssertTrue(shown.ok, shown.error ?? "")
        let args = WorkspaceContextArgs(instructions: .claude, maxFileChars: 100, maxChars: 1000)
        let asked = WorkspaceRequestPush(id: "1", kind: .projectContext, root: tree, payload: try json(args), timeoutMs: 15_000)
        let context: WorkspaceContext = try decoded(await executor.execute(req: asked, config: config, mcp: mcp).payload)
        XCTAssertEqual(context.git?.branch, "leash/t1")
        XCTAssertEqual(context.git?.status, [])
        let merged = try await worktree("merge", root: repository, [repository, tree, "leash/t1"], config)
        XCTAssertEqual(merged["removed"] as? Bool, true, "\(merged)")
    }

    func testTheProjectsContextIsToldOfAnAllowedFolderOnly() async throws {
        try write("our rules", to: project + "/CLAUDE.md")
        let args = WorkspaceContextArgs(instructions: .claude, maxFileChars: 100, maxChars: 1000)
        func ask(_ config: MacLocalWorkspaceConfig) async throws -> WorkspaceResponseFrame {
            await executor.execute(req: WorkspaceRequestPush(id: "1", kind: .projectContext, root: project, payload: try json(args), timeoutMs: 15_000), config: config, mcp: mcp)
        }
        let context: WorkspaceContext = try decoded(try await ask(config(picked: [project])).payload)
        XCTAssertEqual(context.root, project)
        XCTAssertEqual(context.files.map(\.text), ["our rules"])
        let refused = try await ask(config())
        XCTAssertTrue(refused.error?.contains("not a folder the user allowed") == true)
    }

    /// As the bridge asks for it: Read opens the output file of this conversation, and nothing beside it.
    func testTheOutputOfACommandIsReadThroughTheConfinedRead() async throws {
        let config = config(picked: [project])
        let started: WorkspaceCommandState = try decoded(try await ask(call(.bash, bash: bashArgs("echo built", background: true), conversation: "a"), root: project, config).payload)
        let look = call(.commandOutput, command: commandArgs(started.id, waitMs: 20_000), conversation: "a")
        let ended: WorkspaceCommandState = try decoded(try await ask(look, root: project, config).payload)
        XCTAssertEqual(ended.exitCode, 0)
        func read(_ path: String, _ conversation: String?) async throws -> WorkspaceResponseFrame {
            try await ask(call(.read, read: readArgs(path), conversation: conversation), root: project, config)
        }
        let shown: WorkspaceReadResult = try decoded(try await read(started.outputFile, "a").payload)
        XCTAssertEqual(shown.text, "built")
        let beside = home.commandsPath + "/other.txt"
        try write("x", to: beside)
        for (path, conversation) in [(started.outputFile, "b"), (started.outputFile, nil), (beside, "a"), (home.commandsPath + "/./\((started.outputFile as NSString).lastPathComponent)", "a")] {
            let refused = try await read(path, conversation)
            XCTAssertTrue(refused.error?.contains("escapes workspace root") == true, path)
        }
        let stopped: WorkspaceCommandState = try decoded(try await ask(call(.stopCommand, command: commandArgs(started.id), conversation: "a"), root: project, config).payload)
        XCTAssertFalse(stopped.stopped, "it had ended by itself")
    }

    // MARK: the bridge's own computer

    /// The word the bridge wrote is told, also before the user has chosen a folder, and nothing else is.
    func testOnlyAWordOfTheBridgeIsTold() async throws {
        let folder = home.path + "/private/" + MacSameComputer.folder
        let (id, word) = (String(repeating: "0a", count: 16), String(repeating: "f1", count: 32))
        try write(word, to: folder + "/" + id, mode: 0o600)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        executor = MacLocalWorkspaceExecutor(home: home, path: path, sameComputer: MacSameComputer(userFolder: home.path + "/private/"))
        func said(_ id: String) async throws -> WorkspaceResponseFrame { try await ask(.sameComputer, root: nil, ["id": id], config()) }
        let right: WorkspaceSameComputerResult = try decoded(try await said(id).payload)
        XCTAssertEqual(right.word, word)

        // what the bridge never asks for
        func put(_ name: String, _ text: String, mode: Int = 0o600) throws -> String {
            try write(text, to: folder + "/" + name, mode: mode)
            return name
        }
        func name(_ digit: String) -> String { String(repeating: digit, count: 32) }
        try write(word, to: home.path + "/private/word", mode: 0o600)
        try FileManager.default.createSymbolicLink(atPath: folder + "/" + name("1"), withDestinationPath: folder + "/" + id)
        try FileManager.default.createDirectory(atPath: folder + "/" + name("2"), withIntermediateDirectories: true)
        var wrong = ["", "../word", folder + "/" + id, name("3"), name("1"), name("2"), id.uppercased()]
        wrong.append(try put("word", word))
        wrong.append(try put(name("4"), word, mode: 0o644))
        wrong.append(try put(name("5"), word + "\n"))
        wrong.append(try put(name("6"), String(word.dropLast())))
        wrong.append(try put(name("7"), String(repeating: "secret: ", count: 8)))
        for id in wrong {
            let answer = try await said(id)
            XCTAssertNil(answer.payload, id)
            XCTAssertEqual(answer.error, MacSameComputer.refusal.message, "the same whatever is wrong: \(id)")
        }
        let strange = try await ask(.sameComputer, root: nil, ["path": "/etc/hosts"], config())
        XCTAssertFalse(strange.ok)

        // a folder others have a hand in, or a link to one
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        let open = try await said(id)
        XCTAssertFalse(open.ok)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        try FileManager.default.moveItem(atPath: folder, toPath: home.path + "/moved")
        try FileManager.default.createSymbolicLink(atPath: folder, withDestinationPath: home.path + "/moved")
        let linked = try await said(id)
        XCTAssertFalse(linked.ok)
    }

    @MainActor func testThisMacSaysWhereTheWordsAre() throws {
        let folder = try XCTUnwrap(MacSameComputer.user.userFolder)
        XCTAssertEqual(try mode(folder) & 0o777, 0o700, "nobody else gets in")
        XCTAssertTrue(MacLocalWorkspaceController.abilities.contains(.sameComputer))
    }

    // MARK: worktrees

    /// A repository in the project folder, with `app/` in it.
    private func makeRepository() throws {
        try write("one\n", to: project + "/app/a.txt")
        try git("init", "-q", in: project)
        try git("add", ".", in: project)
        try git("commit", "-qm", "first", in: project)
    }

    func testAWorktreeFromStartToMerge() async throws {
        try makeRepository()
        // the user may have picked the repository, a folder in it, or the folder it is in
        for (i, picked) in [project, project + "/app", home.path].enumerated() {
            let config = config(picked: [picked])
            let cwd = i == 1 ? project + "/app" : project
            let made = try await worktree("create", root: cwd, [cwd, "p1", "t\(i)", "leash/t\(i)"], config)
            XCTAssertEqual(made["supported"] as? Bool, true, "\(made)")
            let tree = home.path + "/.leash/worktrees/p1/t\(i)"
            XCTAssertEqual(made["path"] as? String, tree)
            XCTAssertEqual(made["root"] as? String, project)
            let work = try XCTUnwrap(made["cwd"] as? String)
            XCTAssertEqual(work, i == 1 ? tree + "/app" : tree)

            let wrote = try await ask(call(.write, write: WorkspaceWriteArgs(filePath: "new\(i).txt", content: "x")), root: work, config)
            XCTAssertTrue(wrote.ok, wrote.error ?? "")
            let base = try XCTUnwrap(made["baseHead"] as? String)
            var refused = try await worktree("remove", root: project, [project, tree, "leash/t\(i)", "main", base], config)
            XCTAssertEqual(refused["reason"] as? String, "unmerged", "not committed")
            try git("add", ".", in: tree)
            try git("commit", "-qm", "work \(i)", in: tree)
            refused = try await worktree("remove", root: project, [project, tree, "leash/t\(i)", "main", base], config)
            XCTAssertEqual(refused["ahead"] as? Int, 1)
            let status = try await worktree("status", root: project, [tree, "main", base], config)
            XCTAssertEqual(status["ahead"] as? Int, 1)
            XCTAssertEqual(status["dirty"] as? Bool, false)
            let merged = try await worktree("merge", root: project, [project, tree, "leash/t\(i)"], config)
            XCTAssertEqual(merged["merged"] as? Bool, true, "\(merged)")
            XCTAssertEqual(merged["removed"] as? Bool, true, "\(merged)")
            XCTAssertTrue(MacPath.hasEntry(project + (i == 1 ? "/app/new1.txt" : "/new\(i).txt")))
            let gone = try await worktree("status", root: project, [tree, "main", base], config)
            XCTAssertEqual(gone["exists"] as? Bool, false)
        }
    }

    func testAWorktreeOfAnotherRepositoryIsNoRoot() async throws {
        try makeRepository()
        let made = try await worktree("create", root: project, [project, "p1", "t1", "leash/t1"], config(picked: [project]))
        let tree = try XCTUnwrap(made["path"] as? String)
        try write("", to: home.path + "/elsewhere/x")
        for config in [config(), config(picked: [home.path + "/elsewhere"]), config(allowed: ["~/elsewhere"], picked: [project])] {
            let answer = try await read("app/a.txt", root: tree, config)
            XCTAssertFalse(answer.ok, "\(config.permittedRoots)")
            let merge = try await ask(.worktree, root: project, ["op": "merge", "args": [project, tree, "leash/t1"]], config)
            XCTAssertFalse(merge.ok)
        }
        // a folder in the right place that no repository knows
        try write("x", to: home.path + "/.leash/worktrees/p1/t2/a.txt")
        let fake = try await read("a.txt", root: "~/.leash/worktrees/p1/t2", config(picked: [project]))
        XCTAssertFalse(fake.ok)
        let foreign = try await ask(.worktree, root: project, ["op": "remove", "args": [project, project + "/app", "main"]], config(picked: [project]))
        XCTAssertFalse(foreign.ok, "only worktrees of tasks are removed")
    }

    func testGitThatHangsIsStoppedAndLeavesNothing() throws {
        try makeRepository()
        try write("#!/bin/sh\nsleep 60\n", to: project + "/.git/hooks/post-checkout", mode: 0o755)
        let roots = MacWorkspaceRoots(home: home, config: config(picked: [project]))
        let slow = MacLocalWorktree(roots: roots, path: path, commands: commands, cancel: MacCancelToken(), limit: 1.5)
        assertThrows("git did not finish") {
            try within(12) { try slow.execute(payload: ["op": "create", "args": [project, "p1", "t1", "leash/t1"]]) }
        }
        XCTAssertFalse(MacPath.hasEntry(home.path + "/.leash/worktrees/p1/t1"))
        XCTAssertEqual(try git("branch", "--list", "leash/*", in: project), "")
        XCTAssertEqual(try git("worktree", "list", "--porcelain", in: project).components(separatedBy: "worktree ").count, 2)
    }

    // MARK: cancel

    func testCancelStopsOneRequest() async throws {
        let config = config(picked: [project])
        executor.accept("a")
        async let answer = bash("sleep 30; echo never", id: "a", config)
        async let other = bash("sleep 1; echo fine", id: "b", config)
        try await Task.sleep(nanoseconds: 300_000_000)
        executor.cancel(id: "a")
        let (first, second) = try await (answer, other)
        XCTAssertFalse(first.ok)
        XCTAssertEqual(first.error, "cancelled")
        XCTAssertTrue(second.ok, second.error ?? "")
    }

    func testACancelRightBehindTheRequestCounts() async throws {
        executor.accept("a")
        executor.cancel(id: "a")
        let answer = try await bash("touch started", id: "a", config(picked: [project]))
        XCTAssertFalse(answer.ok)
        XCTAssertFalse(MacPath.hasEntry(project + "/started"))
        let again = try await bash("true", id: "a", config(picked: [project]))
        XCTAssertTrue(again.ok, "a cancel is for one request")
    }

    func testCancelAllStopsEverything() async throws {
        let config = config(picked: [project])
        async let shell = ask(.shell, root: project, ["command": "sleep 30"], id: "a", config)
        async let bash = bash("sleep 30", id: "b", config)
        try await Task.sleep(nanoseconds: 300_000_000)
        let start = MacProcessRunner.now()
        executor.cancelAll()
        let (first, second) = try await (shell, bash)
        XCTAssertLessThan(MacProcessRunner.now() - start, 4)
        XCTAssertNil(try object(first)["exitCode"], "ended by a signal")
        XCTAssertFalse(second.ok)
    }

    // MARK: the Inspector

    func testTheInspectorsFiles() async throws {
        let config = config(picked: [project])
        try write(String(repeating: "a", count: 3000), to: project + "/a.txt")
        try write("", to: project + "/sub/.hidden")
        let root = try object(try await ask(.browse, root: project, [:], config))
        XCTAssertEqual(root["dirs"] as? [String], ["sub"])
        XCTAssertEqual(root["files"] as? [String], ["a.txt"])
        XCTAssertNil(root["parent"])
        let sub = try object(try await ask(.browse, root: project, ["path": project + "/sub"], config))
        XCTAssertEqual(sub["parent"] as? String, project)
        let up = try await ask(.browse, root: project, ["path": home.path], config)
        XCTAssertFalse(up.ok)
        let text = try object(try await ask(.readFile, root: project, ["path": "a.txt", "maxBytes": 1000], config))
        XCTAssertEqual((text["text"] as? String)?.count, 1000)
        XCTAssertEqual(text["truncated"] as? Bool, true)
        XCTAssertEqual(text["size"] as? Int, 3000)
        let chunk = try object(try await ask(.readFileChunk, root: project, ["path": "a.txt", "offset": 2900, "length": 1000], config))
        XCTAssertEqual(chunk["bytes"] as? Int, 100)
        XCTAssertEqual(chunk["eof"] as? Bool, true)
        let shell = try object(try await ask(.shell, root: project, ["command": "pwd; exit 2"], config))
        XCTAssertEqual(shell["stdout"] as? String, project + "\n")
        XCTAssertEqual(shell["exitCode"] as? Int, 2)
    }
}
