import Foundation

/// Answers the bridge's requests on this Mac: the workspace tools, the Inspector's file operations, `!` shell commands,
/// Skills, git worktrees and MCP servers. Every request can be cancelled from the moment `accept` has seen it.
final class MacLocalWorkspaceExecutor: Sendable {
    private let home: MacLocalHome
    private let path: MacToolPath
    private let requests = MacRequestRegistry()
    private let locks = MacPathLocks()
    private let commands: MacBackgroundCommands
    private let sameComputer: MacSameComputer

    init(home: MacLocalHome = .user, path: MacToolPath = .user, sameComputer: MacSameComputer = .user) {
        self.home = home
        self.path = path
        self.sameComputer = sameComputer
        commands = MacBackgroundCommands(folder: home.commandsPath)
    }

    /// Call as the request arrives, before anything else can: a cancel right behind it then finds it.
    func accept(_ id: String) { requests.begin(id) }

    func cancel(id: String) { requests.cancel(id) }

    /// Nobody waits for the answers any more. Commands in the background go on.
    func cancelAll() { requests.cancelAll() }

    /// The requests and the commands in the background, with everything they started.
    func stopAll() {
        // first those that may be starting one
        requests.cancelAll()
        commands.stopAll()
    }

    /// Stops the commands in folders the user does not allow any more. Looks at the disk.
    func stopCommands(notAllowedBy config: MacLocalWorkspaceConfig) {
        let roots = MacWorkspaceRoots(home: home, config: config)
        commands.stop { (try? roots.validated($0)) != $0 }
    }

    /// Nothing that was started runs any more, or `seconds` have passed.
    func waitUntilIdle(_ seconds: TimeInterval) {
        let deadline = MacProcessRunner.now() + seconds
        while !(requests.isEmpty && commands.isIdle), MacProcessRunner.now() < deadline { usleep(20_000) }
    }

    func execute(req: WorkspaceRequestPush, config: MacLocalWorkspaceConfig, mcp: MacLocalMcpManager) async -> WorkspaceResponseFrame {
        let cancel = requests.begin(req.id)
        defer { requests.end(req.id) }
        do {
            // before the user has chosen a folder nothing is open, also not what works without one. The other kinds need a root,
            // but for the one that only says which computer this is
            if config.permittedRoots.isEmpty, [.mcpListTools, .mcpCallTool, .readSkill].contains(req.kind) { throw MacWorkspaceRoots.nothingAllowed }
            let payload: String
            switch req.kind {
            case .mcpListTools:
                payload = await mcp.listToolsJSON(allowedIds: Self.object(req.payload)["servers"] as? [String])
            case .mcpCallTool:
                let call = Self.object(req.payload)
                guard let serverId = call["serverId"] as? String, let tool = call["tool"] as? String else {
                    throw MacWorkspaceError("missing serverId or tool")
                }
                payload = try await mcp.callTool(serverId: serverId, tool: tool, arguments: (call["arguments"] as? [String: Any]) ?? [:], cancel: cancel)
            case .workspaceTool, .readSkill, .browse, .readFile, .readFileChunk, .shell, .worktree, .projectContext, .sameComputer:
                payload = try await MacWorkerThread.run { [self] in try answer(req, config: config, cancel: cancel) }
            }
            return WorkspaceResponseFrame(id: req.id, ok: true, payload: payload, error: nil)
        } catch {
            return WorkspaceResponseFrame(id: req.id, ok: false, payload: nil, error: error.localizedDescription)
        }
    }

    /// The answer's JSON. Blocks.
    private func answer(_ req: WorkspaceRequestPush, config: MacLocalWorkspaceConfig, cancel: MacCancelToken) throws -> String {
        if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
        let payload = Self.object(req.payload)
        let roots = MacWorkspaceRoots(home: home, config: config)
        let shell = MacWorkspaceShell(preference: config.shellPreference, path: path)
        switch req.kind {
        case .worktree:
            return try MacLocalWorktree(roots: roots, path: path, commands: commands, cancel: cancel).execute(payload: payload)
        case .readSkill:
            guard let name = payload["name"] as? String, !name.isEmpty else { throw MacWorkspaceError("missing skill name") }
            // the project's own skills only from a folder that is allowed; those in the home folder in any case
            return Self.toolResult(try MacLocalSkillScanner.readSkill(
                name: name, relativeFile: payload["file"] as? String, skillPaths: config.skillPaths,
                disabledSkills: Set(config.disabledSkills), projectRoot: try? roots.validated(req.root), home: home
            ))
        case .workspaceTool:
            let folder = MacWorkspaceFolder(root: try roots.validated(req.root))
            return try MacWorkspaceTools(folder: folder, locks: locks, shell: shell, commands: commands, cancel: cancel)
                .run(Self.decoded(req.payload, what: "workspace tool call"))
        case .shell:
            let root = try roots.validated(req.root)
            var command = shell.command((payload["command"] as? String) ?? "", in: root, timeout: 120)
            command.cap = 256 * 1024
            return try Self.shellResult(MacProcessRunner.run(command, cancel: cancel))
        case .browse:
            return try MacInspectorFiles(folder: MacWorkspaceFolder(root: try roots.validated(req.root))).browse(payload["path"] as? String)
        case .readFile:
            return try MacInspectorFiles(folder: MacWorkspaceFolder(root: try roots.validated(req.root))).readFile(payload)
        case .readFileChunk:
            return try MacInspectorFiles(folder: MacWorkspaceFolder(root: try roots.validated(req.root))).readChunk(payload)
        case .projectContext:
            let root = try roots.validated(req.root)
            let context = MacProjectContext(roots: roots, path: path, shell: shell, cancel: cancel)
            return String(decoding: try JSONEncoder().encode(context.gather(root, Self.decoded(req.payload, what: "project context request"))), as: UTF8.self)
        case .sameComputer:
            let asked: WorkspaceSameComputerArgs = try Self.decoded(req.payload, what: "same computer request")
            return String(decoding: try JSONEncoder().encode(WorkspaceSameComputerResult(word: sameComputer.word(asked.id))), as: UTF8.self)
        case .mcpListTools, .mcpCallTool:
            throw MacWorkspaceError("not a file request")
        }
    }

    private static func shellResult(_ run: MacProcessRunner.Output) throws -> String {
        var result: [String: Any] = [
            "stdout": run.stdout.text,
            "stderr": run.stderr.text,
            "timedOut": run.timedOut,
            "truncated": run.stdout.truncated || run.stderr.truncated,
        ]
        if let code = run.exitCode { result["exitCode"] = Int(code) }
        return String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
    }

    /// A payload with a type of its own. Strict, as everything the bridge sends.
    private static func decoded<T: Decodable>(_ json: String, what: String) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: Data(json.utf8)) } catch { throw ProtocolError(what: what, underlying: error) }
    }

    private static func object(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
    }

    private static func toolResult(_ text: String) -> String {
        let result: [String: Any] = ["content": [["type": "text", "text": text]]]
        guard let data = try? JSONSerialization.data(withJSONObject: result) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// What the Inspector shows of a workspace: folders, and files whole or in pieces.
struct MacInspectorFiles {
    let folder: MacWorkspaceFolder

    func browse(_ path: String?) throws -> String {
        let input = path.flatMap { $0.isEmpty ? nil : $0 } ?? folder.root
        let shown = try folder.resolve(input)
        var dirs: [String] = []
        var files: [String] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: shown) where !name.hasPrefix(".") {
            // what a link leads to is looked at only when it is in this workspace
            guard let info = MacWorkspaceFolder.info(shown + "/" + name, link: true) else { continue }
            let isFolder = info.kind == .folder || (info.kind == .link && (try? folder.existing(shown + "/" + name)).map(MacPath.isFolder) == true)
            if isFolder { dirs.append(name) } else { files.append(name) }
        }
        dirs.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        files.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        let parent = shown == folder.root ? nil : (shown as NSString).deletingLastPathComponent
        return try encode(BrowseResult(path: shown, parent: parent, isGit: MacPath.hasEntry(shown + "/.git"), dirs: dirs, files: Array(files.prefix(500))))
    }

    func readFile(_ payload: [String: Any]) throws -> String {
        let (path, size) = try file(payload)
        if payload["mode"] as? String == "base64" {
            let most = 32 * 1024 * 1024
            guard size <= min(most, (payload["maxBytes"] as? Int) ?? most) else { throw MacWorkspaceError("file exceeds size limit") }
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return try encode(FileData(path: path, size: data.count, mimeType: Self.mimeType(for: path), binary: Self.isBinary(data), data: data.base64EncodedString()))
        }
        let cap = min(4 * 1024 * 1024, max(1, (payload["maxBytes"] as? Int) ?? (512 * 1024)))
        let data = try read(path, at: 0, count: cap)
        let binary = Self.isBinary(data)
        return try encode(FileText(path: path, size: size, truncated: size > cap, binary: binary, text: binary ? nil : String(decoding: data, as: UTF8.self)))
    }

    func readChunk(_ payload: [String: Any]) throws -> String {
        let (path, size) = try file(payload)
        let offset = max(0, (payload["offset"] as? Int) ?? 0)
        let length = min(4 * 1024 * 1024, max(1, (payload["length"] as? Int) ?? (1024 * 1024)))
        let data = try read(path, at: min(offset, size), count: length)
        return try encode(FileChunk(
            path: path, size: size, offset: offset, bytes: data.count,
            eof: offset + data.count >= size || data.isEmpty,
            mimeType: Self.mimeType(for: path), binary: offset == 0 && Self.isBinary(data), data: data.base64EncodedString()
        ))
    }

    private func file(_ payload: [String: Any]) throws -> (path: String, size: Int) {
        guard let input = payload["path"] as? String, !input.isEmpty else { throw MacWorkspaceError("path required") }
        let path = try folder.resolve(input)
        guard let info = MacWorkspaceFolder.info(path) else { throw MacWorkspaceError("file not found: \(input)") }
        guard info.kind == .file else { throw MacWorkspaceError("not a regular file: \(input)") }
        try MacWorkspaceFolder.checkIsHere(info, input)
        return (path, info.size)
    }

    private func read(_ path: String, at offset: Int, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }

    private func encode<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    private static func isBinary(_ data: Data) -> Bool { data.prefix(8000).contains(0) }

    private static func mimeType(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "pdf": return "application/pdf"
        case "json": return "application/json"
        case "md": return "text/markdown"
        default: return "application/octet-stream"
        }
    }
}
