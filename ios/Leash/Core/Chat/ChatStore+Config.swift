import Foundation

// What a conversation can be set to: model, thinking level, mode, and the agent's slash commands.
extension ChatStore {
    /// Optimistically reflect a choice before the agent confirms it.
    func setLocalConfigValue(_ id: String, _ value: JSON) {
        configOptions = configOptions.map { o in o.id == id ? o.with(current: value) : o }
    }

    func setConfigOptions(_ j: JSON?) {
        guard let arr = j?.array else { return }
        let parsed = arr.compactMap(ConfigOption.init)
        guard !parsed.isEmpty else { return }
        configOptions = parsed
        if let m = modeOption?.current.string, !m.isEmpty { currentMode = m }
        #if os(macOS)
        MacModelCatalog.shared.learn(from: self)
        #endif
    }

    /// available_commands_update's list (also in bridge/attach's result, which outlives the event log's trim).
    func setCommands(_ j: JSON?) {
        guard let arr = j?.array else { return }
        var seen = Set<String>()   // a name listed twice (project and user command) keeps its first
        commands = arr.compactMap { c in
            guard let raw = c["name"]?.string else { return nil }
            let n = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
            guard !n.isEmpty, seen.insert(n).inserted else { return nil }
            return AgentCommand(name: n, description: c["description"]?.string ?? "", hint: c["input"]?["hint"]?.string)
        }
    }

    func setModes(_ j: JSON?) {
        guard let j, !j.isNull else { return }
        let parsed = (j["availableModes"]?.array ?? []).compactMap { m -> SessionMode? in
            guard let id = m["id"]?.string else { return nil }
            return SessionMode(id: id, name: m["name"]?.string ?? id)
        }
        if !parsed.isEmpty { modes = parsed }
        if let id = j["currentModeId"]?.string, !id.isEmpty { currentMode = id }
        #if os(macOS)
        MacModelCatalog.shared.learn(from: self)
        #endif
    }

    /// Parses ACP `prompt_suggestions_update`'s `suggestions` array (also returned by `bridge/attach`).
    func setPromptSuggestions(_ j: JSON?) {
        guard let j, !j.isNull else { promptSuggestions = []; return }
        guard let arr = j.array else { return }
        var seen = Set<String>()
        promptSuggestions = arr.compactMap { item in
            guard let blocks = item["prompt"]?.array else { return nil }
            let parts: [String] = blocks.compactMap { b in
                switch b["type"]?.string {
                case "text": return b["text"]?.string
                case "resource_link": return b["name"]?.string ?? b["uri"]?.string
                default: return nil
                }
            }
            let text = parts.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert(text).inserted else { return nil }
            return text
        }
    }
}
