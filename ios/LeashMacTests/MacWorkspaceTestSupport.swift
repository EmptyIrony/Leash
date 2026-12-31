import XCTest
@testable import Leash

/// A home folder of its own for each test of the local workspace: nothing of the user's is read or written, also not by the
/// shells and git the tests start.
class MacWorkspaceTestCase: XCTestCase {
    private(set) var home: MacLocalHome!
    private(set) var path: MacToolPath!
    /// An empty folder in that home, canonical.
    private(set) var project = ""
    private(set) var commands: MacBackgroundCommands!

    override func setUpWithError() throws {
        let raw = NSTemporaryDirectory() + "leash-workspace-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: raw + "/project", withIntermediateDirectories: true)
        home = MacLocalHome(path: try XCTUnwrap(MacPath.canonical(raw)))
        project = home.path + "/project"
        path = MacToolPath(home: home, base: environment, shell: nil)
        commands = MacBackgroundCommands(folder: home.commandsPath)
        try write("[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n", to: home.path + "/.gitconfig")
    }

    override func tearDownWithError() throws {
        commands.stopAll()
        for _ in 0..<500 where !commands.isIdle { usleep(10_000) }
        try FileManager.default.removeItem(atPath: home.path)
    }

    var environment: [String: String] {
        ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "GIT_CONFIG_NOSYSTEM": "1", "TMPDIR": home.path]
    }

    // MARK: files

    func write(_ text: String, to path: String, mode: Int? = nil) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        if let mode { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path) }
    }

    func text(_ path: String) throws -> String { String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self) }

    func mode(_ path: String) throws -> Int { Int(try XCTUnwrap(MacWorkspaceFolder.info(path)).mode) }

    // MARK: commands

    func command(_ script: String, timeout: TimeInterval = 10, cap: Int = 128 * 1024) -> MacProcessRunner.Command {
        .init(executable: "/bin/sh", arguments: ["-c", script], directory: project, environment: environment, timeout: timeout, cap: cap)
    }

    @discardableResult
    func git(_ arguments: String..., in folder: String) throws -> String {
        let run = try MacProcessRunner.run(.init(executable: "/usr/bin/git", arguments: arguments, directory: folder, environment: environment, timeout: 30), cancel: MacCancelToken())
        XCTAssertEqual(run.exitCode, 0, "git \(arguments): \(run.stderr.text)")
        return run.stdout.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether a process with this text in its command line runs.
    func isRunning(_ marker: String) throws -> Bool {
        try MacProcessRunner.run(command("ps -A -o args | grep -v grep | grep -q '\(marker)'"), cancel: MacCancelToken()).exitCode == 0
    }

    // MARK: tool calls, with the bridge's defaults

    var search: MacSearchTools { MacSearchTools(folder: MacWorkspaceFolder(root: project), cancel: MacCancelToken()) }

    func call(_ tool: WorkspaceToolKind, read: WorkspaceReadArgs? = nil, write: WorkspaceWriteArgs? = nil, edit: WorkspaceEditArgs? = nil, bash: WorkspaceBashArgs? = nil,
              command: WorkspaceCommandArgs? = nil, conversation: String? = nil) -> WorkspaceToolPayload {
        WorkspaceToolPayload(tool: tool, read: read, write: write, edit: edit, glob: nil, grep: nil, bash: bash, command: command, conversation: conversation)
    }

    func readArgs(_ path: String, offset: Int = 1, limit: Int = 2000, maxBytes: Int = 100_000) -> WorkspaceReadArgs {
        WorkspaceReadArgs(filePath: path, offset: offset, limit: limit, maxBytes: maxBytes)
    }

    func globArgs(_ pattern: String, path: String? = nil, limit: Int = 100) -> WorkspaceGlobArgs { WorkspaceGlobArgs(pattern: pattern, path: path, limit: limit) }

    func grepArgs(_ pattern: String, path: String? = nil, globs: [String] = [], mode: WorkspaceGrepMode = .content, ignoreCase: Bool = false, multiline: Bool = false,
                  onlyMatching: Bool = false, before: Int = 0, after: Int = 0, skip: Int = 0, limit: Int = 250, maxBytes: Int = 100_000) -> WorkspaceGrepArgs {
        WorkspaceGrepArgs(pattern: pattern, path: path, globs: globs, mode: mode, ignoreCase: ignoreCase, multiline: multiline, onlyMatching: onlyMatching,
                          before: before, after: after, skip: skip, limit: limit, maxBytes: maxBytes)
    }

    func bashArgs(_ command: String, timeoutMs: Double = 60_000, maxBytes: Int = 30_000, background: Bool = false) -> WorkspaceBashArgs {
        WorkspaceBashArgs(command: command, timeoutMs: timeoutMs, maxBytes: maxBytes, background: background)
    }

    func commandArgs(_ id: String, waitMs: Double = 0, maxBytes: Int = 8000) -> WorkspaceCommandArgs { WorkspaceCommandArgs(id: id, waitMs: waitMs, maxBytes: maxBytes) }

    func json<T: Encodable>(_ value: T) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }

    func decoded<T: Decodable>(_ json: String?) throws -> T { try JSONDecoder().decode(T.self, from: Data(try XCTUnwrap(json).utf8)) }

    func tools(cancel: MacCancelToken = MacCancelToken()) -> MacWorkspaceTools {
        MacWorkspaceTools(folder: MacWorkspaceFolder(root: project), locks: MacPathLocks(), shell: MacWorkspaceShell(path: path), commands: commands, cancel: cancel)
    }

    func config(allowed: [String] = [], picked: [String] = []) -> MacLocalWorkspaceConfig {
        var config = MacLocalWorkspaceConfig()
        config.enabled = true
        config.allowedRoots = allowed
        config.pickedRoots = picked
        return config
    }

    // MARK: MCP

    /// A server in shell: answers `initialize`, and a request only once `notifications/initialized` has come.
    func makeServer(_ name: String, before: String = "", tool: String = "t") throws -> MacLocalMcpServerConfig {
        let script = home.path + "/" + name
        try write("""
        #!/bin/sh
        \(before)
        ready=no
        while IFS= read -r line; do
          case "$line" in
            *'"initialize"'*) echo 'a log line'; echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18"}}';;
            *notifications*initialized*) ready=yes;;
            *tools*list*) [ $ready = yes ] && echo '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"\(tool)","annotations":{"readOnlyHint":true}}]}}';;
            *'"boom"'*) echo '{"jsonrpc":"2.0","id":2,"error":{"code":1,"message":"no such tool"}}';;
            *'"slow"'*) sleep 60;;
            *tools*call*) echo '{"jsonrpc":"2.0","id":2,"result":{"content":[{"type":"text","text":"'"$1 $FLAVOUR"'"}]}}';;
          esac
        done

        """, to: script, mode: 0o755)
        return MacLocalMcpServerConfig(id: name, name: name, command: script)
    }

    // MARK: checks

    /// Fails when `body` takes longer: the hangs these tests are about.
    func within<T>(_ seconds: TimeInterval, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> T) rethrows -> T {
        let start = MacProcessRunner.now()
        defer { XCTAssertLessThan(MacProcessRunner.now() - start, seconds, "took too long", file: file, line: line) }
        return try body()
    }

    /// Runs `body` after `seconds` on a thread of its own: AppKit's threaded `NSAnimation` from earlier UI tests can fill
    /// libdispatch's 64-thread global pool when the screen is asleep, starving `DispatchQueue.global().asyncAfter`.
    func after(_ seconds: TimeInterval, _ body: @escaping @Sendable () -> Void) {
        let thread = Thread { Thread.sleep(forTimeInterval: seconds); body() }
        thread.start()
    }

    func assertThrows<T>(_ part: String, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> T) {
        XCTAssertThrowsError(try body(), file: file, line: line) {
            XCTAssertTrue($0.localizedDescription.contains(part), "\($0.localizedDescription) does not say \(part)", file: file, line: line)
        }
    }
}
