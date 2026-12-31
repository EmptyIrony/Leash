import XCTest
@testable import Leash

/// MCP servers on this Mac, and the settings of the local workspace on disk.
final class MacWorkspaceSettingsTests: MacWorkspaceTestCase {
    private func list(_ server: MacLocalMcpServerConfig, timeout: TimeInterval = 5, cancel: MacCancelToken = MacCancelToken()) throws -> [String: Any] {
        let data = try MacMcpStdio(config: server, path: path).request("tools/list", params: Data("{}".utf8), timeout: timeout, cancel: cancel)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: stdio

    func testARequestAfterAProperHandshake() throws {
        let tools = try within(3) { try list(try makeServer("good")) }
        XCTAssertEqual((tools["tools"] as? [[String: Any]])?.first?["name"] as? String, "t")
    }

    func testAServerThatNeverAnswers() throws {
        let marker = "sleep 64.\(UInt16.random(in: 1000...9999))"
        let server = try makeServer("silent", before: "\(marker)")
        assertThrows("did not answer initialize within") { try within(5) { try list(server, timeout: 0.5) } }
        XCTAssertFalse(try isRunning(marker), "nothing of it is left")
    }

    func testAServerThatLogsMuchFirst() throws {
        let server = try makeServer("loud", before: "head -c 400000 /dev/zero | tr '\\0' e >&2")
        XCTAssertNotNil(try within(5) { try list(server) }["tools"])
    }

    func testAServerThatQuitsSaysWhy() throws {
        let server = try makeServer("broken", before: "echo 'module not found' >&2; exit 1")
        assertThrows("quit before it answered: module not found") { try within(3) { try list(server) } }
        var missing = server
        missing.command = "no-such-server"
        assertThrows("no-such-server was not found") { try list(missing) }
    }

    func testCancelStopsAServer() throws {
        let cancel = MacCancelToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { cancel.cancel() }
        assertThrows("cancelled") { try within(4) { try list(try makeServer("hung", before: "sleep 60"), timeout: 30, cancel: cancel) } }
    }

    // MARK: the manager

    func testOneBadServerDoesNotHoldUpTheOthers() async throws {
        let mcp = MacLocalMcpManager(path: path)
        var off = try makeServer("off")
        off.enabled = false
        let broken = try makeServer("broken", before: "exit 1")
        let good = try (0..<4).map { try makeServer("good\($0)", before: "sleep 1") }
        let start = MacProcessRunner.now()
        let found = await mcp.reload(configs: [broken, off] + good)
        XCTAssertLessThan(MacProcessRunner.now() - start, 3, "asked at the same time")
        XCTAssertEqual(found?.map(\.id), ["broken"] + good.map(\.id))
        XCTAssertNotNil(found?.first?.error)
        XCTAssertEqual(found?.last?.tools?.first?.readOnly, true)
        let json = await mcp.listToolsJSON(allowedIds: ["good1"])
        XCTAssertTrue(json.contains("good1") && !json.contains("good2"))
    }

    func testTheNewestReloadWins() async throws {
        let mcp = MacLocalMcpManager(path: path)
        let (keep, drop) = (try makeServer("keep"), try makeServer("drop"))
        _ = await mcp.reload(configs: [keep, drop])
        let hung = try makeServer("hung", before: "sleep 60")
        async let older = mcp.reload(configs: [keep, drop, hung])
        try await Task.sleep(nanoseconds: 300_000_000)
        // while the older one is still asking: what stays is there, what was switched off is not
        async let newer = mcp.reload(configs: [keep, try makeServer("late", before: "sleep 1")])
        try await Task.sleep(nanoseconds: 300_000_000)
        let kept = try await mcp.callTool(serverId: "keep", tool: "t", arguments: [:], cancel: MacCancelToken())
        XCTAssertTrue(kept.contains("text"))
        do {
            _ = try await mcp.callTool(serverId: "drop", tool: "t", arguments: [:], cancel: MacCancelToken())
            XCTFail("it was switched off")
        } catch { XCTAssertTrue(error.localizedDescription.contains("not enabled")) }
        let (first, second) = try await (older, newer)
        XCTAssertNil(first)
        XCTAssertEqual(second?.map(\.id), ["keep", "late"])
    }

    func testCallsPassArgumentsAndErrors() async throws {
        let mcp = MacLocalMcpManager(path: path)
        var server = try makeServer("good")
        server.args = ["/My Files"]
        server.env = ["FLAVOUR": "sweet"]
        _ = await mcp.reload(configs: [server])
        let answer = try await mcp.callTool(serverId: "good", tool: "t", arguments: ["a": 1], cancel: MacCancelToken())
        XCTAssertTrue(answer.contains("My Files sweet"), answer)
        do {
            _ = try await mcp.callTool(serverId: "good", tool: "boom", arguments: [:], cancel: MacCancelToken())
            XCTFail("an error of the server is an error")
        } catch { XCTAssertEqual(error.localizedDescription, "no such tool") }
        let cancel = MacCancelToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancel.cancel() }
        let start = MacProcessRunner.now()
        do {
            _ = try await mcp.callTool(serverId: "good", tool: "slow", arguments: [:], cancel: cancel)
            XCTFail("cancelled")
        } catch { XCTAssertEqual(error.localizedDescription, "cancelled") }
        XCTAssertLessThan(MacProcessRunner.now() - start, 4)
    }

    func testAQuickServerIsThereBeforeASlowOne() async throws {
        let mcp = MacLocalMcpManager(path: path)
        let seen = Seen()
        let found = await mcp.reload(configs: [try makeServer("slow", before: "sleep 1.5"), try makeServer("quick")]) { sofar in
            var usable = true
            do { _ = try await mcp.callTool(serverId: "quick", tool: "t", arguments: [:], cancel: MacCancelToken()) } catch { usable = false }
            await seen.add(sofar.map(\.id), usable)
        }
        XCTAssertEqual(found?.map(\.id), ["slow", "quick"], "in the order of the settings")
        let (lists, usable) = await (seen.lists, seen.usable)
        XCTAssertEqual(lists, [["quick"], ["slow", "quick"]])
        XCTAssertEqual(usable, [true, true])
    }

    private actor Seen {
        var lists: [[String]] = []
        var usable: [Bool] = []
        func add(_ list: [String], _ works: Bool) { lists.append(list); usable.append(works) }
    }

    // MARK: ids and the editor

    func testServerIdsAreFreeAndSplittable() {
        func id(_ name: String, _ taken: [String] = []) -> String { MacLocalWorkspaceConfig.freeServerId(for: name, taken: taken) }
        XCTAssertEqual(id("Postgres 15"), "Postgres_15")
        XCTAssertEqual(id("a__b"), "a_b")
        XCTAssertEqual(id("_a/ (b)_"), "a_b")
        XCTAssertEqual(id("数据库"), "mcp")
        XCTAssertEqual(id("浏览器", ["mcp"]), "mcp-2")
        XCTAssertEqual(id("DB", ["db", "db-2"]), "DB-3")

        var config = MacLocalWorkspaceConfig()
        let added = config.add([.init(id: "", name: "数据库"), .init(id: "", name: "浏览器"), .init(id: "", name: "数据库")])
        XCTAssertEqual(added, 2)
        XCTAssertEqual(config.mcpServers.map(\.id), ["mcp", "mcp-2"])
    }

    func testServersFromClaude() throws {
        try write(#"{"mcpServers":{"a b":{"command":"npx","args":["--root","/My Files"],"env":{"K":"v"}},"a/b":{"url":"http://x/mcp","headers":{"Authorization":"t"}},"bad":{}}}"#, to: home.path + "/.claude.json")
        let found = MacLocalWorkspaceConfig.discoverClaudeMcpServers(home: home)
        XCTAssertEqual(Set(found.map(\.name)), ["a b", "a/b"])
        XCTAssertEqual(Set(found.map(\.id)), ["a_b", "a_b-2"])
        XCTAssertEqual(found.first { $0.name == "a b" }?.args, ["--root", "/My Files"])
        XCTAssertEqual(found.first { $0.name == "a/b" }?.transport, "http")
    }

    func testTheEditorKeepsWhatWasNotTouched() {
        let odd = ["--root", "/My Files", " led by a space", "", "two\nlines"]
        XCTAssertEqual(MacMcpServerForm.args(MacMcpServerForm.text(args: odd), was: odd), odd)
        XCTAssertEqual(MacMcpServerForm.args("--root\n/My Files\n\n", was: []), ["--root", "/My Files"])
        let env = ["CERT": "line one\nline=two", "A": "b"]
        XCTAssertEqual(MacMcpServerForm.env(MacMcpServerForm.text(env: env), was: env), env)
        XCTAssertEqual(MacMcpServerForm.env("A=b=c\nnonsense\n D = e ", was: env), ["A": "b=c", "D": "e"])
        XCTAssertEqual(MacMcpServerForm.headers("Authorization: Bearer a:b", was: [:]), ["Authorization": "Bearer a:b"])
    }

    // MARK: on disk

    func testTheFeatureStartsOff() {
        guard case .fine(let config) = MacLocalWorkspaceConfig.load(home: home) else { return XCTFail("nothing there is not damage") }
        XCTAssertFalse(config.enabled)
        XCTAssertEqual(config.permittedRoots, [])
        XCTAssertFalse(MacPath.hasEntry(home.configPath), "looking writes nothing")
    }

    func testSettingsAreForTheUserAlone() throws {
        try write("{}", to: home.configPath, mode: 0o644)
        var config = config(picked: [project])
        config.mcpServers = [MacLocalMcpServerConfig(id: "a", name: "a", env: ["TOKEN": "secret"])]
        try config.save(home: home)
        XCTAssertEqual(try mode(home.configPath), 0o600)
        XCTAssertEqual(MacLocalWorkspaceConfig.load(home: home), .fine(config))
    }

    func testAFileOfAnEarlierVersionStillReads() throws {
        try write(#"{"enabled":true,"peerId":"mac-1","mcpServers":[{"id":"mcp","name":"数","transport":"stdio","command":"a","args":[],"env":{},"url":"","headers":{},"enabled":true},{"id":"mcp","name":"据","transport":"stdio","command":"b","args":[],"env":{},"url":"","headers":{},"enabled":true},{"id":"x__y","name":"x__y","transport":"stdio","command":"c","args":[],"env":{},"url":"","headers":{},"enabled":true}]}"#, to: home.configPath)
        guard case .fine(let config) = MacLocalWorkspaceConfig.load(home: home) else { return XCTFail("it is not damaged") }
        XCTAssertTrue(config.enabled)
        XCTAssertEqual(config.peerId, "mac-1")
        XCTAssertEqual(config.pickedRoots, [])
        XCTAssertEqual(config.mcpServers.map(\.id), ["mcp", "mcp-2", "x_y"])
    }

    func testADamagedFileIsKept() throws {
        for damaged in ["{\"enabled\": tru", "", "[]", #"{"enabled":"yes"}"#] {
            try write(damaged, to: home.configPath, mode: 0o644)
            guard case .damaged(let aside?) = MacLocalWorkspaceConfig.load(home: home) else { return XCTFail("\(damaged) passed for good") }
            XCTAssertEqual(try text(aside), damaged)
            XCTAssertEqual(try mode(aside), 0o600)
            XCTAssertFalse(MacPath.hasEntry(home.configPath))
            try FileManager.default.removeItem(atPath: aside)
        }
    }

    func testAFileInTheMiddleOfAWriteIsReadAgain() throws {
        let (home, good) = (home!, #"{"enabled":true,"peerId":"mac-1"}"#)
        try write(String(good.prefix(9)), to: home.configPath)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { try? Data(good.utf8).write(to: URL(fileURLWithPath: home.configPath)) }
        guard case .fine(let config) = MacLocalWorkspaceConfig.load(home: home) else { return XCTFail("it is not damaged") }
        XCTAssertEqual(config.peerId, "mac-1")
    }

    func testAFileThatDoesNotOpenStaysWhereItIs() throws {
        // a folder, because root can open every file
        try FileManager.default.createDirectory(atPath: home.configPath, withIntermediateDirectories: true)
        XCTAssertEqual(MacLocalWorkspaceConfig.load(home: home), .damaged(aside: nil))
        XCTAssertTrue(MacPath.hasEntry(home.configPath))
    }
}
