import Foundation

/// Manages locally configured stdio and Streamable HTTP MCP servers on this Mac, caching their tool catalogs
/// and executing `tools/list` / `tools/call` on demand when bridge-hosted agents invoke them.
actor MacLocalMcpManager {
    private struct LiveServer {
        var config: MacLocalMcpServerConfig
        var info: WorkspaceMcpServerInfo
        /// Raw MCP tool JSON dictionaries returned by `tools/list`.
        var rawTools: [[String: Any]]
        var sessionId: String?
    }

    private var servers: [String: LiveServer] = [:]

    func reload(configs: [MacLocalMcpServerConfig]) async -> [WorkspaceMcpServerInfo] {
        servers.removeAll()
        var results: [WorkspaceMcpServerInfo] = []
        for cfg in configs where cfg.enabled {
            let live = await probe(cfg)
            servers[cfg.id] = live
            results.append(live.info)
        }
        return results
    }

    func summaries() -> [WorkspaceMcpServerInfo] {
        servers.values.map(\.info).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Returns `{ "tools": [ { "serverId", "serverName", "tool": { ... } } ] }` for bridge `LocalMcpExtension`.
    func listToolsJSON(allowedIds: [String]?) -> String {
        let filterSet = allowedIds.map(Set.init)
        var entries: [[String: Any]] = []
        for (id, srv) in servers.sorted(by: { $0.key < $1.key }) {
            if let f = filterSet, !f.contains(id) { continue }
            for tool in srv.rawTools {
                entries.append([
                    "serverId": srv.config.id,
                    "serverName": srv.config.name,
                    "tool": tool,
                ])
            }
        }
        let body: [String: Any] = ["tools": entries]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return "{\"tools\":[]}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Executes `tools/call` on the named local MCP server and returns the raw MCP result JSON string.
    func callTool(serverId: String, tool: String, arguments: [String: Any]) async throws -> String {
        guard var srv = servers[serverId] else {
            throw mcpError("Local MCP server '\(serverId)' is not enabled or not loaded")
        }
        let params: [String: Any] = ["name": tool, "arguments": arguments]
        let (result, nextSession) = try await rpc(config: srv.config, sessionId: srv.sessionId, method: "tools/call", params: params, timeoutSec: 115)
        if let nextSession { srv.sessionId = nextSession; servers[serverId] = srv }
        guard let data = try? JSONSerialization.data(withJSONObject: result) else {
            return "{\"content\":[{\"type\":\"text\",\"text\":\"\"}]}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func probe(_ cfg: MacLocalMcpServerConfig) async -> LiveServer {
        do {
            let (result, sid) = try await rpc(config: cfg, sessionId: nil, method: "tools/list", params: [:], timeoutSec: 15)
            let rawTools = (result["tools"] as? [[String: Any]]) ?? []
            let summaries: [WorkspaceMcpToolSummary] = rawTools.compactMap { t in
                guard let name = t["name"] as? String, !name.isEmpty else { return nil }
                let desc = t["description"] as? String
                let ro = (t["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool
                return WorkspaceMcpToolSummary(name: name, description: desc, readOnly: ro)
            }
            let info = WorkspaceMcpServerInfo(
                id: cfg.id, name: cfg.name, transport: cfg.transport,
                toolCount: summaries.count, tools: summaries, error: nil
            )
            return LiveServer(config: cfg, info: info, rawTools: rawTools, sessionId: sid)
        } catch {
            let info = WorkspaceMcpServerInfo(
                id: cfg.id, name: cfg.name, transport: cfg.transport,
                toolCount: 0, tools: nil, error: error.localizedDescription
            )
            return LiveServer(config: cfg, info: info, rawTools: [], sessionId: nil)
        }
    }

    private func rpc(
        config: MacLocalMcpServerConfig,
        sessionId: String?,
        method: String,
        params: [String: Any],
        timeoutSec: TimeInterval
    ) async throws -> ([String: Any], String?) {
        if config.transport.lowercased() == "http" {
            return try await httpRpc(config: config, sessionId: sessionId, method: method, params: params, timeoutSec: timeoutSec)
        }
        let res = try await stdioRpc(config: config, method: method, params: params, timeoutSec: timeoutSec)
        return (res, nil)
    }

    private func httpRpc(
        config: MacLocalMcpServerConfig,
        sessionId: String?,
        method: String,
        params: [String: Any],
        timeoutSec: TimeInterval
    ) async throws -> ([String: Any], String?) {
        guard let url = URL(string: config.url), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw mcpError("Invalid MCP URL: \(config.url)")
        }
        var activeSid = sessionId
        if activeSid == nil {
            let initReq: [String: Any] = [
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": [
                    "protocolVersion": "2025-06-18",
                    "capabilities": [:],
                    "clientInfo": ["name": "leash-mac", "version": "1.0"],
                ],
            ]
            let (_, sid) = try await postJson(url: url, headers: config.headers, sessionId: nil, body: initReq, timeoutSec: min(timeoutSec, 15))
            activeSid = sid
        }
        let reqBody: [String: Any] = ["jsonrpc": "2.0", "id": 2, "method": method, "params": params]
        let (json, sid) = try await postJson(url: url, headers: config.headers, sessionId: activeSid, body: reqBody, timeoutSec: timeoutSec)
        if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
            throw mcpError(msg)
        }
        return ((json["result"] as? [String: Any]) ?? [:], sid ?? activeSid)
    }

    private func postJson(
        url: URL,
        headers: [String: String],
        sessionId: String?,
        body: [String: Any],
        timeoutSec: TimeInterval
    ) async throws -> ([String: Any], String?) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeoutSec
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let sid = sessionId { req.setValue(sid, forHTTPHeaderField: "Mcp-Session-Id") }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw mcpError("No HTTP response from \(url.absoluteString)") }
        guard (200..<300).contains(http.statusCode) else {
            throw mcpError("HTTP \(http.statusCode) from \(url.absoluteString)")
        }
        let nextSid = http.value(forHTTPHeaderField: "Mcp-Session-Id")
        let text = String(decoding: data, as: UTF8.self)
        let payloadText = Self.extractSseOrJson(text)
        guard let parsed = try JSONSerialization.jsonObject(with: Data(payloadText.utf8)) as? [String: Any] else {
            throw mcpError("Invalid JSON-RPC response from \(url.absoluteString)")
        }
        return (parsed, nextSid)
    }

    /// Runs a clean one-shot stdio JSON-RPC session (`initialize` + `notifications/initialized` + `method`) with a hard timeout.
    private func stdioRpc(
        config: MacLocalMcpServerConfig,
        method: String,
        params: [String: Any],
        timeoutSec: TimeInterval
    ) async throws -> [String: Any] {
        let cmd = config.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { throw mcpError("MCP server '\(config.name)' has no command") }
        let paramsData = try JSONSerialization.data(withJSONObject: params)
        let resultData: Data = try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try Self.runStdioSync(config: config, method: method, paramsData: paramsData, timeoutSec: timeoutSec)
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        return (try? JSONSerialization.jsonObject(with: resultData) as? [String: Any]) ?? [:]
    }

    private static func runStdioSync(
        config: MacLocalMcpServerConfig,
        method: String,
        paramsData: Data,
        timeoutSec: TimeInterval
    ) throws -> Data {
        let params = (try? JSONSerialization.jsonObject(with: paramsData) as? [String: Any]) ?? [:]
        let proc = Process()
        let (executable, prefixArgs) = resolveCommand(config.command)
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = prefixArgs + config.args
        var env = ProcessInfo.processInfo.environment
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin"
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":" + extraPath
        for (k, v) in config.env { env[k] = v }
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        try proc.run()
        defer {
            if proc.isRunning { proc.terminate() }
        }

        let initMsg: [String: Any] = [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": [
                "protocolVersion": "2025-06-18",
                "capabilities": [:],
                "clientInfo": ["name": "leash-mac", "version": "1.0"],
            ],
        ]
        let notifMsg: [String: Any] = ["jsonrpc": "2.0", "method": "notifications/initialized", "params": [:]]
        let callMsg: [String: Any] = ["jsonrpc": "2.0", "id": 2, "method": method, "params": params]

        let writeJsonLine: ([String: Any]) throws -> Void = { obj in
            var data = try JSONSerialization.data(withJSONObject: obj)
            data.append(0x0A)
            stdinPipe.fileHandleForWriting.write(data)
        }
        try writeJsonLine(initMsg)
        try writeJsonLine(notifMsg)
        try writeJsonLine(callMsg)
        try? stdinPipe.fileHandleForWriting.close()

        let deadline = Date().addingTimeInterval(timeoutSec)
        var buffer = Data()
        let outHandle = stdoutPipe.fileHandleForReading
        while Date() < deadline {
            let chunk = outHandle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            if let found = findResponse(id: 2, in: buffer) {
                if let err = found["error"] as? [String: Any], let msg = err["message"] as? String {
                    throw NSError(domain: "LeashMcp", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
                }
                let res = (found["result"] as? [String: Any]) ?? [:]
                return (try? JSONSerialization.data(withJSONObject: res)) ?? Data("{}".utf8)
            }
        }
        if let found = findResponse(id: 2, in: buffer) {
            if let err = found["error"] as? [String: Any], let msg = err["message"] as? String {
                throw NSError(domain: "LeashMcp", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            let res = (found["result"] as? [String: Any]) ?? [:]
            return (try? JSONSerialization.data(withJSONObject: res)) ?? Data("{}".utf8)
        }
        let errOut = String(decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw NSError(domain: "LeashMcp", code: 2, userInfo: [
            NSLocalizedDescriptionKey: errOut.isEmpty ? "MCP server '\(config.name)' did not answer \(method)" : String(errOut.prefix(300)),
        ])
    }

    private static func findResponse(id: Int, in data: Data) -> [String: Any]? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("{"),
                  let obj = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any]
            else { continue }
            if let num = obj["id"] as? Int, num == id { return obj }
        }
        return nil
    }

    private static func resolveCommand(_ command: String) -> (executable: String, prefixArgs: [String]) {
        if command.contains("/") { return (MacLocalWorkspaceConfig.expandTilde(command), []) }
        let search = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin"]
        for dir in search {
            let candidate = "\(dir)/\(command)"
            if FileManager.default.isExecutableFile(atPath: candidate) { return (candidate, []) }
        }
        return ("/usr/bin/env", [command])
    }

    private static func extractSseOrJson(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{") { return trimmed }
        for line in trimmed.components(separatedBy: .newlines).reversed() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("data:") {
                let body = t.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if body.hasPrefix("{") { return body }
            }
        }
        return trimmed
    }

    private func mcpError(_ message: String) -> Error {
        NSError(domain: "LeashMcp", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
