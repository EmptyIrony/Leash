import Foundation
import Observation
import SwiftUI

// MARK: - Aggregated 3-Agent Model Catalog & Last-Used Default

/// Persistent catalog of models, efforts, and permission modes aggregated across all connected agents
/// (`agy`, `claude`, `codex`), plus memory of the exact model/workspace last used when creating a conversation.
@Observable
@MainActor
final class MacModelCatalog {
    static let shared = MacModelCatalog()

    struct CachedChoice: Codable, Hashable, Identifiable {
        var id: String { value }
        let value: String
        let name: String
        let description: String?
        let group: String?

        init(value: String, name: String, description: String? = nil, group: String? = nil) {
            self.value = value
            self.name = name
            self.description = description
            self.group = group
        }

        init(_ c: ConfigChoice) {
            self.value = c.value
            self.name = c.name
            self.description = c.description
            self.group = c.group
        }
    }

    struct AgentConfigCache: Codable, Equatable {
        var modelConfigId: String = "model"
        var models: [CachedChoice] = []
        var defaultModel: String?
        var effortConfigId: String = "thought_level"
        var efforts: [CachedChoice] = []
        var defaultEffort: String?
        var modeConfigId: String?
        var modes: [CachedChoice] = []
        var defaultMode: String?
    }

    /// Remembered selection from the last conversation created & sent from Home.
    struct LaunchSelection: Codable, Equatable {
        var agentId: String
        var modelValue: String
        var modelName: String
        var effortValue: String?
        var modeValue: String?
        var canonicalWorkspace: String?
    }

    private static let cacheKey = "macAggregatedModelCatalog.v1"
    private static let lastSelectionKey = "macLastHomeLaunchSelection.v1"

    private(set) var profiles: [String: AgentConfigCache] = [:]
    var lastSelection: LaunchSelection?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let decoded = try? JSONDecoder().decode([String: AgentConfigCache].self, from: data) {
            profiles = decoded
        }
        if let data = UserDefaults.standard.data(forKey: Self.lastSelectionKey),
           let decoded = try? JSONDecoder().decode(LaunchSelection.self, from: data) {
            lastSelection = decoded
        }
    }

    /// Learns live models, efforts, and modes whenever any session of `agent` attaches, creates, or updates config.
    func learn(from store: ChatStore) {
        var profile = profiles[store.agent] ?? AgentConfigCache()
        var changed = false

        if let m = store.modelOption, !m.choices.isEmpty {
            let mapped = m.choices.map(CachedChoice.init)
            if profile.models != mapped || profile.modelConfigId != m.id {
                profile.modelConfigId = m.id
                profile.models = mapped
                changed = true
            }
            if let cur = m.current.string, !cur.isEmpty, profile.defaultModel == nil {
                profile.defaultModel = cur
                changed = true
            }
        }
        if let e = store.effortOption, !e.choices.isEmpty {
            let mapped = e.choices.map(CachedChoice.init)
            if profile.efforts != mapped || profile.effortConfigId != e.id {
                profile.effortConfigId = e.id
                profile.efforts = mapped
                changed = true
            }
            if let cur = e.current.string, !cur.isEmpty, profile.defaultEffort == nil {
                profile.defaultEffort = cur
                changed = true
            }
        }
        if let mo = store.modeOption, !mo.choices.isEmpty {
            let mapped = mo.choices.map(CachedChoice.init)
            if profile.modes != mapped || profile.modeConfigId != mo.id {
                profile.modeConfigId = mo.id
                profile.modes = mapped
                changed = true
            }
            if let cur = mo.current.string, !cur.isEmpty, profile.defaultMode == nil {
                profile.defaultMode = cur
                changed = true
            }
        } else if !store.modes.isEmpty {
            let mapped = store.modes.map { CachedChoice(value: $0.id, name: $0.name) }
            if profile.modes != mapped {
                profile.modes = mapped
                changed = true
            }
        }

        if changed {
            profiles[store.agent] = profile
            saveProfiles()
        }
    }

    /// Saves the exact model/effort/mode/workspace used when creating & sending a new conversation.
    func recordLaunch(_ selection: LaunchSelection) {
        lastSelection = selection
        if let data = try? JSONEncoder().encode(selection) {
            UserDefaults.standard.set(data, forKey: Self.lastSelectionKey)
        }
    }

    /// Returns live cached choices for an agent, falling back to curated seed models before first attach.
    func models(for agentId: String, orchestratorEnabled: Bool?) -> [CachedChoice] {
        let raw = profiles[agentId]?.models.isEmpty == false ? profiles[agentId]!.models : Self.seedModels(for: agentId)
        guard orchestratorEnabled == false else { return raw }
        let filtered = raw.filter { !($0.value.localizedCaseInsensitiveContains("orchestrator") || $0.name.localizedCaseInsensitiveContains("orchestrator")) }
        return filtered.isEmpty ? raw : filtered
    }

    func efforts(for agentId: String) -> [CachedChoice] {
        if let cached = profiles[agentId]?.efforts, !cached.isEmpty { return cached }
        return Self.seedEfforts(for: agentId)
    }

    func modes(for agentId: String, hasTurbo: Bool) -> [CachedChoice] {
        var list = (profiles[agentId]?.modes.isEmpty == false ? profiles[agentId]!.modes : Self.seedModes(for: agentId))
        if hasTurbo && !list.contains(where: { $0.value == "turbo" }) {
            list.append(CachedChoice(value: "turbo", name: "Turbo · approve all"))
        }
        return list
    }

    func initialSelection(in model: AppModel) -> LaunchSelection {
        let availableAgents = model.agents.isEmpty ? ["agy"] : model.agents.map(\.id)
        if let saved = lastSelection, availableAgents.contains(saved.agentId) {
            return saved
        }
        let defaultAgent = model.agents.first(where: \.isReady)?.id ?? availableAgents.first ?? "agy"
        let firstModel = models(for: defaultAgent, orchestratorEnabled: model.agent(defaultAgent)?.orchestrator).first
        return LaunchSelection(
            agentId: defaultAgent,
            modelValue: firstModel?.value ?? "",
            modelName: firstModel?.name ?? model.agentLabel(defaultAgent),
            effortValue: profiles[defaultAgent]?.defaultEffort,
            modeValue: profiles[defaultAgent]?.defaultMode,
            canonicalWorkspace: MacWorkspaceMapper.unifiedRecentWorkspaces(in: model).first?.canonicalPath
        )
    }

    private func saveProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }

    // Curated initial seed choices before an agent's first attach returns its exact dynamic list.
    private static func seedModels(for agentId: String) -> [CachedChoice] {
        switch agentId {
        case "claude":
            return [
                CachedChoice(value: "default", name: "Claude Opus (Default)"),
                CachedChoice(value: "sonnet", name: "Claude Sonnet"),
                CachedChoice(value: "haiku", name: "Claude Haiku")
            ]
        case "codex":
            return [
                CachedChoice(value: "gpt-5.4", name: "GPT-5.4"),
                CachedChoice(value: "gpt-5.3-codex", name: "GPT-5.3 Codex")
            ]
        default:
            return [
                CachedChoice(value: "default", name: "Default (Recommended)")
            ]
        }
    }

    private static func seedEfforts(for agentId: String) -> [CachedChoice] {
        switch agentId {
        case "claude", "codex":
            return [
                CachedChoice(value: "low", name: "Low"),
                CachedChoice(value: "medium", name: "Medium"),
                CachedChoice(value: "high", name: "High")
            ]
        default:
            return []
        }
    }

    private static func seedModes(for agentId: String) -> [CachedChoice] {
        switch agentId {
        case "claude":
            return [
                CachedChoice(value: "default", name: "Manual"),
                CachedChoice(value: "acceptEdits", name: "Accept edits"),
                CachedChoice(value: "plan", name: "Plan"),
                CachedChoice(value: "bypassPermissions", name: "Bypass permissions")
            ]
        case "codex":
            return [
                CachedChoice(value: "workspace-write", name: "Workspace access"),
                CachedChoice(value: "read-only", name: "Read-only"),
                CachedChoice(value: "agent-full-access", name: "Full access")
            ]
        default:
            return [
                CachedChoice(value: "default", name: "Ask"),
                CachedChoice(value: "auto", name: "Auto")
            ]
        }
    }
}

// MARK: - Unified Workspace & Claude Code Container Path Mapper

/// Maps project workspaces bidirectionally between native macOS hosts (`agy`, `codex`) and
/// containerized Claude Code (`claude`, whose `/config/workspace` & `/config/Downloads` mount Mac's `~/workspace` & `~/Downloads`).
@MainActor
enum MacWorkspaceMapper {
    /// Mounted host ↔ Claude Code container pairs (mirrors MacFinder.mounts).
    static let ccMounts: [(container: String, macTilde: String)] = [
        ("/config/workspace", "~/workspace"),
        ("/config/Downloads", "~/Downloads")
    ]

    struct CanonicalWorkspace: Identifiable, Hashable {
        /// Normalized home-relative form (`~`, `~/workspace/Leash`, `~/Downloads/foo`) or absolute path if outside home.
        let canonicalPath: String
        let title: String
        let isGeneral: Bool
        var id: String { canonicalPath }
    }

    enum Resolution: Equatable {
        /// Exact path to pass to `session/new` for the target agent, plus optional CC container mapping note for display.
        case mapped(agentPath: String, containerDisplay: String?)
        /// Selected Mac folder is outside the directories mounted inside Claude Code's container.
        case unmountedInCC(macDisplay: String)
    }

    /// Real macOS user home directory (outside sandbox container).
    static let macHome: String = {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }()

    /// True if `agent` runs in a container with `/config` home (Claude Code).
    static func isContainerizedCC(_ agentId: String, in model: AppModel) -> Bool {
        if let h = model.agent(agentId)?.home {
            return h == "/config" || h.hasPrefix("/config/")
        }
        return agentId == "claude"
    }

    /// Converts ANY raw path (Mac absolute `/Users/...`, CC container `/config/workspace/...`, or `~/...`)
    /// into a single canonical path so workspaces merge seamlessly across all 3 agents.
    static func canonicalize(_ raw: String, agent: String? = nil, model: AppModel) -> CanonicalWorkspace {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        if p.isEmpty || p == "~" {
            return CanonicalWorkspace(canonicalPath: "~", title: String(localized: "General"), isGeneral: true)
        }

        // 1. Container mount -> canonical ~/...
        for m in ccMounts {
            if p == m.container {
                let name = (m.macTilde as NSString).lastPathComponent
                return CanonicalWorkspace(canonicalPath: m.macTilde, title: name, isGeneral: false)
            }
            if p.hasPrefix(m.container + "/") {
                let suffix = String(p.dropFirst(m.container.count))
                let tilde = m.macTilde + suffix
                let name = (tilde as NSString).lastPathComponent
                return CanonicalWorkspace(canonicalPath: tilde, title: name, isGeneral: false)
            }
        }

        // 2. Agent home (e.g. /config or /Users/jerryzhou) -> ~
        let agentHome = agent.flatMap { model.home(for: $0) }
        for h in [agentHome, macHome, model.bridgeHome].compactMap({ $0 }) where !h.isEmpty {
            if p == h {
                return CanonicalWorkspace(canonicalPath: "~", title: String(localized: "General"), isGeneral: true)
            }
            if p.hasPrefix(h + "/") {
                let tilde = "~" + String(p.dropFirst(h.count))
                let name = (tilde as NSString).lastPathComponent
                return CanonicalWorkspace(canonicalPath: tilde, title: name, isGeneral: false)
            }
        }

        // 3. Already ~/...
        if p.hasPrefix("~/") {
            let name = (p as NSString).lastPathComponent
            return CanonicalWorkspace(canonicalPath: p, title: name, isGeneral: false)
        }

        let name = (p as NSString).lastPathComponent
        return CanonicalWorkspace(canonicalPath: p, title: name.isEmpty ? p : name, isGeneral: false)
    }

    /// Resolves a canonical workspace to the exact filesystem path expected by `agentId`.
    /// For Claude Code (`claude`), transparently maps `~/workspace/...` → `/config/workspace/...` and
    /// `~/Downloads/...` → `/config/Downloads/...`, and flags unmounted Mac paths clearly!
    static func resolve(_ canonicalPath: String, for agentId: String, in model: AppModel) -> Resolution {
        var p = canonicalPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        if p.isEmpty { p = "~" }

        let cc = isContainerizedCC(agentId, in: model)
        let targetHome = model.home(for: agentId) ?? (cc ? "/config" : macHome)

        if cc {
            if p == "~" || p == "/config" {
                return .mapped(agentPath: targetHome, containerDisplay: targetHome)
            }
            // Already a container path
            if p.hasPrefix("/config/") {
                return .mapped(agentPath: p, containerDisplay: p)
            }
            // Check explicit Mac ↔ Container mounts (both ~/workspace and /Users/.../workspace)
            let asTilde = canonicalize(p, agent: nil, model: model).canonicalPath
            for m in ccMounts {
                if asTilde == m.macTilde {
                    return .mapped(agentPath: m.container, containerDisplay: m.container)
                }
                if asTilde.hasPrefix(m.macTilde + "/") {
                    let mapped = m.container + String(asTilde.dropFirst(m.macTilde.count))
                    return .mapped(agentPath: mapped, containerDisplay: mapped)
                }
            }
            // Mac folder outside mounted volumes
            return .unmountedInCC(macDisplay: asTilde)
        } else {
            // Native Mac / non-CC agent: map /config mounts back to Mac home if needed, expand ~
            let asTilde = canonicalize(p, agent: nil, model: model).canonicalPath
            if asTilde == "~" {
                return .mapped(agentPath: targetHome, containerDisplay: nil)
            }
            if asTilde.hasPrefix("~/") {
                return .mapped(agentPath: targetHome + String(asTilde.dropFirst(1)), containerDisplay: nil)
            }
            return .mapped(agentPath: asTilde, containerDisplay: nil)
        }
    }

    /// Merged, deduplicated recent workspaces across ALL connected agents (newest first).
    static func unifiedRecentWorkspaces(in model: AppModel) -> [CanonicalWorkspace] {
        var seen = Set<String>()
        var out: [CanonicalWorkspace] = []
        for s in model.sessions where !s.cwd.isEmpty && !s.isTaskWorktree {
            let ws = canonicalize(s.cwd, agent: s.agent, model: model)
            if seen.insert(ws.canonicalPath).inserted {
                out.append(ws)
            }
            if out.count >= 16 { break }
        }
        return out
    }
}
