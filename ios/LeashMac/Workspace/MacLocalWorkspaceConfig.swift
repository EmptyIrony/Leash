import Foundation

/// One local MCP server configured on this Mac to be proxied to bridge-hosted agents.
struct MacLocalMcpServerConfig: Codable, Identifiable, Hashable, Sendable {
    /// Part of the names of its tools (`<id>__<tool>`): see `MacLocalWorkspaceConfig.freeServerId`.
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
    /// The list in Settings. While it is empty, `pickedRoots` counts.
    var allowedRoots: [String] = []
    /// Folders the user chose for a conversation or project in a form on this Mac.
    var pickedRoots: [String] = []
    /// `"auto"`, `"zsh"`, or `"bash"`.
    var shellPreference: String = "auto"
    var mcpServers: [MacLocalMcpServerConfig] = []
    var skillPaths: [String] = [
        "~/.claude/skills",
        "~/.agents/skills",
        "~/.codex/skills",
    ]
    var disabledSkills: [String] = []

    /// The folders agents may work in.
    var permittedRoots: [String] { allowedRoots.isEmpty ? pickedRoots : allowedRoots }

    init() {}

    /// A key that is not there keeps its default; one of the wrong kind makes the whole file count as damaged.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        peerId = try c.decodeIfPresent(String.self, forKey: .peerId) ?? peerId
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? name
        allowedRoots = try c.decodeIfPresent([String].self, forKey: .allowedRoots) ?? allowedRoots
        pickedRoots = try c.decodeIfPresent([String].self, forKey: .pickedRoots) ?? pickedRoots
        shellPreference = try c.decodeIfPresent(String.self, forKey: .shellPreference) ?? shellPreference
        mcpServers = try c.decodeIfPresent([MacLocalMcpServerConfig].self, forKey: .mcpServers) ?? mcpServers
        skillPaths = try c.decodeIfPresent([String].self, forKey: .skillPaths) ?? skillPaths
        disabledSkills = try c.decodeIfPresent([String].self, forKey: .disabledSkills) ?? disabledSkills
    }

    // MARK: on disk

    enum Loaded: Equatable {
        case fine(MacLocalWorkspaceConfig)
        /// It could not be read. `aside`: where it is now; nil when it is still there, and must not be written over.
        case damaged(aside: String?)
    }

    static func load(home: MacLocalHome) -> Loaded {
        let path = home.configPath
        var opened = false
        // twice: another program can be at work on the file
        for pause: useconds_t in [0, 150_000] {
            usleep(pause)
            guard MacPath.hasEntry(path) else { return .fine(MacLocalWorkspaceConfig()) }
            let data = FileManager.default.contents(atPath: path)
            opened = data != nil
            if let data, var config = try? JSONDecoder().decode(MacLocalWorkspaceConfig.self, from: data) {
                config.repairServerIds()
                return .fine(config)
            }
        }
        // nobody knows what is in a file that does not open
        guard opened else { return .damaged(aside: nil) }
        let stamp = Int(Date().timeIntervalSince1970)
        let aside = path.replacingOccurrences(of: ".json", with: "-damaged-\(stamp).json")
        guard !MacPath.hasEntry(aside), rename(path, aside) == 0 else { return .damaged(aside: nil) }
        // the keys and tokens of MCP servers can be in it
        chmod(aside, 0o600)
        return .damaged(aside: aside)
    }

    /// Readable by the user alone: it can hold the keys and tokens of MCP servers.
    func save(home: MacLocalHome) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        let folder = (home.configPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try MacWorkspaceFolder.write(data, to: home.configPath, mode: 0o600)
    }

    // MARK: folders

    /// Remembers a folder the user picked. False when it is known, or not there, or when it is the home folder or a whole
    /// volume and the user has not `agreed` to that.
    mutating func notePicked(_ raw: String, agreed: Bool = false, home: MacLocalHome) -> Bool {
        guard let folder = Self.folder(raw, home: home), !Self.covers(pickedRoots, folder, home: home),
              agreed || !Self.isBroad(folder, home: home) else { return false }
        pickedRoots.removeAll { root in MacPath.canonical(home.expandTilde(root)).map { MacPath.isInside($0, folder) } ?? false }
        pickedRoots.append(folder)
        return true
    }

    /// Whether picking `raw` would open the home folder or a whole volume, and the user has not agreed to that yet.
    func needsConsent(_ raw: String, home: MacLocalHome) -> Bool { allowedRoots.isEmpty && opensTooMuch(raw, home: home) }

    /// The first of `folders` a form may fill in by itself.
    func proposal(_ folders: [String], home: MacLocalHome) -> String? { folders.first { !opensTooMuch($0, home: home) } }

    private func opensTooMuch(_ raw: String, home: MacLocalHome) -> Bool {
        guard let folder = Self.folder(raw, home: home) else { return false }
        return Self.isBroad(folder, home: home) && !Self.covers(permittedRoots, folder, home: home)
    }

    /// The home folder, one above it, or a whole volume. `folder` is canonical.
    static func isBroad(_ folder: String, home: MacLocalHome) -> Bool {
        MacPath.isInside(MacPath.canonical(home.path) ?? home.path, folder) || folder == "/Volumes"
            || (folder as NSString).deletingLastPathComponent == "/Volumes"
    }

    private static func folder(_ raw: String, home: MacLocalHome) -> String? {
        MacPath.canonical(home.expandTilde(raw.trimmingCharacters(in: .whitespacesAndNewlines))).flatMap { MacPath.isFolder($0) ? $0 : nil }
    }

    private static func covers(_ roots: [String], _ folder: String, home: MacLocalHome) -> Bool {
        roots.contains { root in MacPath.canonical(home.expandTilde(root)).map { MacPath.isInside(folder, $0) } ?? false }
    }

    static func expandTilde(_ path: String) -> String { MacLocalHome.user.expandTilde(path) }

    // MARK: MCP servers

    /// An id for a new server: letters, digits, "-" and single "_" from its name, and not one of `taken`. The bridge
    /// splits `<id>__<tool>` at the first "__".
    static func freeServerId(for name: String, taken: some Sequence<String>) -> String {
        var id = ""
        for c in name {
            let keep = c.isASCII && (c.isLetter || c.isNumber || c == "-")
            if keep { id.append(c) } else if id.last != "_" { id.append("_") }
        }
        id = id.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        if id.isEmpty { id = "mcp" }
        let used = Set(taken.map { $0.lowercased() })
        guard used.contains(id.lowercased()) else { return id }
        return (2...).lazy.map { "\(id)-\($0)" }.first { !used.contains($0.lowercased()) } ?? id
    }

    /// Ids that an earlier version gave twice or with "__" in them.
    private mutating func repairServerIds() {
        var taken: [String] = []
        for i in mcpServers.indices {
            let id = mcpServers[i].id
            let good = !id.isEmpty && Self.freeServerId(for: id, taken: taken) == id
            if !good { mcpServers[i].id = Self.freeServerId(for: id.isEmpty ? mcpServers[i].name : id, taken: taken + mcpServers[(i + 1)...].map(\.id)) }
            taken.append(mcpServers[i].id)
        }
    }

    /// Adds the servers whose names are not there yet, and says how many.
    mutating func add(_ servers: [MacLocalMcpServerConfig]) -> Int {
        var added = 0
        for var server in servers where !mcpServers.contains(where: { $0.name == server.name }) {
            server.id = Self.freeServerId(for: server.name, taken: mcpServers.map(\.id))
            mcpServers.append(server)
            added += 1
        }
        return added
    }

    /// Reads MCP server definitions from `~/.claude.json` and `~/.claude/settings.json`. Their ids are free among themselves.
    static func discoverClaudeMcpServers(home: MacLocalHome) -> [MacLocalMcpServerConfig] {
        var byName: [String: MacLocalMcpServerConfig] = [:]
        for path in [home.path + "/.claude.json", home.path + "/.claude/settings.json"] {
            guard let data = FileManager.default.contents(atPath: path),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let servers = raw["mcpServers"] as? [String: Any]
            else { continue }
            for (name, value) in servers {
                guard let obj = value as? [String: Any] else { continue }
                if let url = (obj["url"] as? String)?.trimmingCharacters(in: .whitespaces), !url.isEmpty {
                    byName[name] = MacLocalMcpServerConfig(id: "", name: name, transport: "http", url: url,
                                                           headers: (obj["headers"] as? [String: String]) ?? [:])
                } else if let command = (obj["command"] as? String)?.trimmingCharacters(in: .whitespaces), !command.isEmpty {
                    byName[name] = MacLocalMcpServerConfig(id: "", name: name, command: command, args: (obj["args"] as? [String]) ?? [],
                                                           env: (obj["env"] as? [String: String]) ?? [:])
                }
            }
        }
        var found = MacLocalWorkspaceConfig()
        _ = found.add(byName.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        return found.mcpServers
    }
}
