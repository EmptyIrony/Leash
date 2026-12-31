import Foundation

/// Manages locally configured stdio and Streamable HTTP MCP servers on this Mac, caching their tool catalogs
/// and executing `tools/list` / `tools/call` on demand when bridge-hosted agents invoke them.
actor MacLocalMcpManager {
    private struct LiveServer: @unchecked Sendable {
        var config: MacLocalMcpServerConfig
        var info: WorkspaceMcpServerInfo
        /// Raw MCP tool JSON dictionaries returned by `tools/list`.
        var rawTools: [[String: Any]]
        var sessionId: String?
    }

    /// `npx` and `uvx` fetch a server before its first start.
    static let listTimeout: TimeInterval = 60
    static let callTimeout: TimeInterval = 115

    private let path: MacToolPath
    private var servers: [String: LiveServer] = [:]
    /// The reload that counts, and what stops its questions when a newer one takes over.
    private var generation = 0
    private var asking = MacCancelToken()

    init(path: MacToolPath = .user) { self.path = path }

    /// Asks every enabled server for its tools, all at the same time: one that does not answer holds up nobody, and
    /// `progress` gets the list so far with each answer. Servers that stay as they were go on working until theirs is
    /// there; the others stop at once.
    ///
    /// Nil when another reload began meanwhile: that one's answer counts.
    func reload(configs: [MacLocalMcpServerConfig], progress: @Sendable ([WorkspaceMcpServerInfo]) async -> Void = { _ in }) async -> [WorkspaceMcpServerInfo]? {
        generation += 1
        let mine = generation
        asking.cancel()
        let cancel = MacCancelToken()
        asking = cancel
        let wanted = configs.filter(\.enabled)
        servers = servers.filter { wanted.contains($0.value.config) }
        var known = wanted.map { servers[$0.id]?.info }
        await withTaskGroup(of: (Int, LiveServer).self) { group in
            for (i, config) in wanted.enumerated() {
                group.addTask { (i, await self.probe(config, cancel: cancel)) }
            }
            for await (i, server) in group where mine == generation {
                servers[server.config.id] = server
                known[i] = server.info
                await progress(known.compactMap { $0 })
            }
        }
        return mine == generation ? known.compactMap { $0 } : nil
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
    func callTool(serverId: String, tool: String, arguments: [String: Any], cancel: MacCancelToken) async throws -> String {
        guard let srv = servers[serverId] else {
            throw MacWorkspaceError("Local MCP server '\(serverId)' is not enabled or not loaded")
        }
        let params: [String: Any] = ["name": tool, "arguments": arguments]
        let (result, nextSession) = try await rpc(config: srv.config, sessionId: srv.sessionId, method: "tools/call", params: params, timeout: Self.callTimeout, cancel: cancel)
        if let nextSession, servers[serverId]?.config == srv.config { servers[serverId]?.sessionId = nextSession }
        guard let data = try? JSONSerialization.data(withJSONObject: result) else {
            return "{\"content\":[{\"type\":\"text\",\"text\":\"\"}]}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func probe(_ cfg: MacLocalMcpServerConfig, cancel: MacCancelToken) async -> LiveServer {
        do {
            let (result, sid) = try await rpc(config: cfg, sessionId: nil, method: "tools/list", params: [:], timeout: Self.listTimeout, cancel: cancel)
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
        timeout: TimeInterval,
        cancel: MacCancelToken
    ) async throws -> ([String: Any], String?) {
        guard config.transport.lowercased() == "http" else {
            let stdio = MacMcpStdio(config: config, path: path)
            let data = try JSONSerialization.data(withJSONObject: params)
            let answer = try await MacWorkerThread.run { try stdio.request(method, params: data, timeout: timeout, cancel: cancel) }
            return ((try JSONSerialization.jsonObject(with: answer) as? [String: Any]) ?? [:], nil)
        }
        // URLRequest's own limit starts again with every byte, so a stream that is kept open would never end
        let work = Task { try await httpRpc(config: config, sessionId: sessionId, method: method, params: params, timeoutSec: timeout) }
        cancel.onCancel { work.cancel() }
        let clock = Task {
            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            work.cancel()
        }
        defer { clock.cancel() }
        do { return try await work.value } catch {
            if cancel.isCancelled { throw MacWorkspaceError("cancelled") }
            if work.isCancelled { throw MacWorkspaceError("MCP server '\(config.name)' did not answer \(method) within \(Int(timeout)) s") }
            throw error
        }
    }

    private func httpRpc(
        config: MacLocalMcpServerConfig,
        sessionId: String?,
        method: String,
        params: [String: Any],
        timeoutSec: TimeInterval
    ) async throws -> ([String: Any], String?) {
        guard let url = URL(string: config.url), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw MacWorkspaceError("Invalid MCP URL: \(config.url)")
        }
        var activeSid = sessionId
        if activeSid == nil {
            let initReq: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": MacMcpStdio.initializeParams]
            let (_, sid) = try await postJson(url: url, headers: config.headers, sessionId: nil, body: initReq, timeoutSec: min(timeoutSec, 15))
            activeSid = sid
        }
        let reqBody: [String: Any] = ["jsonrpc": "2.0", "id": 2, "method": method, "params": params]
        let (json, sid) = try await postJson(url: url, headers: config.headers, sessionId: activeSid, body: reqBody, timeoutSec: timeoutSec)
        try MacMcpStdio.checkError(json)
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
        guard let http = resp as? HTTPURLResponse else { throw MacWorkspaceError("No HTTP response from \(url.absoluteString)") }
        guard (200..<300).contains(http.statusCode) else {
            throw MacWorkspaceError("HTTP \(http.statusCode) from \(url.absoluteString)")
        }
        let nextSid = http.value(forHTTPHeaderField: "Mcp-Session-Id")
        let text = String(decoding: data, as: UTF8.self)
        let payloadText = Self.extractSseOrJson(text)
        guard let parsed = try JSONSerialization.jsonObject(with: Data(payloadText.utf8)) as? [String: Any] else {
            throw MacWorkspaceError("Invalid JSON-RPC response from \(url.absoluteString)")
        }
        return (parsed, nextSid)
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
}
