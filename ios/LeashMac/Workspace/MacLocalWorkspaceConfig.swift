import Foundation

/// One local MCP server configured on this Mac to be proxied to bridge-hosted agents.
struct MacLocalMcpServerConfig: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    /// `"stdio"` or `"http"`.
    var transport: String = "stdio"
    var command: String = ""
    var args: [String] = []
    var env: [String: String] = [:]
    var url: String = ""
    var headers: [String: String] = [:]
    var enabled: Bool = true
}

/// Persistent settings for hosting this Mac as a local workspace peer over the bridge WebSocket.
struct MacLocalWorkspaceConfig: Codable, Equatable, Sendable {
    var enabled: Bool = false
    var peerId: String = "mac-\(UUID().uuidString.prefix(8).lowercased())"
    var name: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    /// Optional root allowlist; empty allows any folder picked by the user.
    var allowedRoots: [String] = []
    /// `"auto"`, `"zsh"`, or `"bash"`.
    var shellPreference: String = "auto"
    var mcpServers: [MacLocalMcpServerConfig] = []
    var skillPaths: [String] = [
        "~/.claude/skills",
        "~/.agents/skills",
        "~/.codex/skills",
    ]
    var disabledSkills: [String] = []

    static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".leash", isDirectory: true)
            .appendingPathComponent("desktop-workspace.json")
    }

    static func load() -> MacLocalWorkspaceConfig {
        guard let data = try? Data(contentsOf: configURL),
              let decoded = try? JSONDecoder().decode(MacLocalWorkspaceConfig.self, from: data)
        else { return MacLocalWorkspaceConfig() }
        return decoded
    }

    func save() {
        let dir = Self.configURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) {
            try? data.write(to: Self.configURL, options: .atomic)
        }
    }

    /// Reads MCP server definitions from `~/.claude.json` and `~/.claude/settings.json` (plus optional project `.mcp.json`).
    static func discoverClaudeMcpServers(projectRoot: String? = nil) -> [MacLocalMcpServerConfig] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String] = [
            "\(home)/.claude.json",
            "\(home)/.claude/settings.json",
        ]
        if let root = projectRoot, !root.isEmpty {
            candidates.append((root as NSString).appendingPathComponent(".mcp.json"))
        }
        var byId: [String: MacLocalMcpServerConfig] = [:]
        for path in candidates {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let servers = raw["mcpServers"] as? [String: Any]
            else { continue }
            for (key, value) in servers {
                guard let obj = value as? [String: Any] else { continue }
                let id = sanitizeServerId(key)
                if let url = obj["url"] as? String, !url.trimmingCharacters(in: .whitespaces).isEmpty {
                    let headers = (obj["headers"] as? [String: String]) ?? [:]
                    byId[id] = MacLocalMcpServerConfig(
                        id: id, name: key, transport: "http", url: url.trimmingCharacters(in: .whitespaces),
                        headers: headers, enabled: true
                    )
                } else if let command = obj["command"] as? String, !command.trimmingCharacters(in: .whitespaces).isEmpty {
                    let args = (obj["args"] as? [String]) ?? []
                    let env = (obj["env"] as? [String: String]) ?? [:]
                    byId[id] = MacLocalMcpServerConfig(
                        id: id, name: key, transport: "stdio", command: command.trimmingCharacters(in: .whitespaces),
                        args: args, env: env, enabled: true
                    )
                }
            }
        }
        return byId.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func sanitizeServerId(_ raw: String) -> String {
        let filtered = raw.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "_" }
        let s = String(filtered).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return s.isEmpty ? "mcp" : s
    }

    static func expandTilde(_ path: String) -> String {
        if path == "~" { return FileManager.default.homeDirectoryForCurrentUser.path }
        if path.hasPrefix("~/") {
            return FileManager.default.homeDirectoryForCurrentUser.path + String(path.dropFirst())
        }
        return path
    }
}
