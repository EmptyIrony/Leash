import Foundation

/// One request to an MCP server that speaks JSON-RPC over stdin and stdout. Starts the server for it: `initialize`, its
/// answer, `notifications/initialized`, then the request.
struct MacMcpStdio {
    let config: MacLocalMcpServerConfig
    let path: MacToolPath

    /// Longest line taken from a server, and longest answer.
    private static let maxLineBytes = 32 * 1024 * 1024

    static let initializeParams: [String: Any] = [
        "protocolVersion": "2025-06-18",
        "capabilities": [String: Any](),
        "clientInfo": ["name": "leash-mac", "version": "1.0"],
    ]

    /// The JSON of `result`. Blocks, never longer than `timeout` and the few seconds it takes to stop a process.
    func request(_ method: String, params: Data, timeout: TimeInterval, cancel: MacCancelToken) throws -> Data {
        let name = config.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw MacWorkspaceError("MCP server '\(config.name)' has no command") }
        let environment = path.environment(config.env)
        guard let executable = path.find(name) else { throw MacWorkspaceError("MCP server '\(config.name)': \(name) was not found in the PATH") }

        let opening = try Self.line(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": Self.initializeParams])
        let rest = try Self.line(["jsonrpc": "2.0", "method": "notifications/initialized", "params": [String: Any]()])
            + Self.line(["jsonrpc": "2.0", "id": 2, "method": method, "params": try JSONSerialization.jsonObject(with: params)])

        var lines = LineBuffer()
        var initialized = false
        var answer: [String: Any]?
        let talk = MacProcessRunner.Talk(opening: opening) { chunk in
            var reply = MacProcessRunner.Talk.Reply()
            for line in try lines.append(chunk, limit: Self.maxLineBytes) {
                guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      message["method"] == nil, let id = message["id"] as? Int else { continue }
                if id == 1, !initialized {
                    try Self.checkError(message)
                    initialized = true
                    reply.send = rest
                } else if id == 2 {
                    answer = message
                    reply.done = true
                    break
                }
            }
            return reply
        }
        let run = try MacProcessRunner.run(
            .init(executable: executable, arguments: config.args, directory: MacPath.isFolder(path.homePath) ? path.homePath : "/",
                  environment: environment, timeout: timeout, cap: 16 * 1024),
            cancel: cancel, talk: talk
        )
        if let answer {
            try Self.checkError(answer)
            return try JSONSerialization.data(withJSONObject: (answer["result"] as? [String: Any]) ?? [:])
        }
        if run.cancelled { throw MacWorkspaceError("cancelled") }
        let said = run.stderr.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var what = "MCP server '\(config.name)' "
        what += run.timedOut ? "did not answer \(initialized ? method : "initialize") within \(Int(timeout)) s" : "quit before it answered"
        if !said.isEmpty { what += ": " + said.suffix(300) }
        throw MacWorkspaceError(what)
    }

    private static func line(_ message: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: message) + [10]
    }

    static func checkError(_ message: [String: Any]) throws {
        guard let error = message["error"] as? [String: Any] else { return }
        throw MacWorkspaceError((error["message"] as? String) ?? "the MCP server answered with an error")
    }

    /// Cuts a stream into lines, looking at every byte once.
    private struct LineBuffer {
        private var open = Data()

        mutating func append(_ chunk: Data, limit: Int) throws -> [Data] {
            var pieces = chunk.split(separator: 10, omittingEmptySubsequences: false)
            guard let last = pieces.popLast() else { return [] }
            var lines: [Data] = []
            for piece in pieces {
                lines.append(open + piece)
                open = Data()
            }
            open.append(last)
            guard open.count <= limit else { throw MacWorkspaceError("the MCP server's answer is too large") }
            return lines
        }
    }
}
