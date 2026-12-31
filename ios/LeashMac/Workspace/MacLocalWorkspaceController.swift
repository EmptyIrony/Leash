import Foundation
import Observation

/// Coordinates this Mac's local workspace host: loads config, scans local Skills, probes local MCP servers,
/// announces capabilities over the bridge WebSocket, and serves incoming `workspace_request` frames.
@Observable
@MainActor
final class MacLocalWorkspaceController {
    static let shared = MacLocalWorkspaceController()

    var config: MacLocalWorkspaceConfig
    var mcpSummaries: [WorkspaceMcpServerInfo] = []
    var discoveredSkills: [MacLocalSkillScanner.DiscoveredSkill] = []
    var reloading = false

    @ObservationIgnored private let mcp = MacLocalMcpManager()
    @ObservationIgnored private let executor = MacLocalWorkspaceExecutor()
    @ObservationIgnored private weak var boundModel: AppModel?

    private init() {
        self.config = MacLocalWorkspaceConfig.load()
    }

    /// Enabled local skills ready to advertise to bridge-hosted agents.
    var enabledSkills: [MacLocalSkillScanner.DiscoveredSkill] {
        let disabled = Set(config.disabledSkills)
        return discoveredSkills.filter { !disabled.contains($0.name) }
    }

    /// Enabled MCP servers currently ready on this Mac.
    var activeMcpCount: Int {
        mcpSummaries.filter { $0.error == nil }.count
    }

    var totalMcpToolCount: Int {
        mcpSummaries.reduce(0) { $0 + $1.toolCount }
    }

    func bind(to model: AppModel) {
        boundModel = model
        model.onBridgeReadyForWorkspace = { [weak self] in
            Task { @MainActor in self?.announceCurrentState() }
        }
        model.onWorkspaceRequest = { [weak self] req in
            self?.handleRequest(req)
        }
        model.onWorkspaceCancel = { [weak self] cancel in
            self?.executor.cancel(id: cancel.id)
        }
        Task { await refreshAll() }
    }

    func update(_ mutate: (inout MacLocalWorkspaceConfig) -> Void, reloadRuntime: Bool = false) {
        mutate(&config)
        config.save()
        if reloadRuntime {
            Task { await refreshAll() }
        } else {
            rescanSkills()
            announceCurrentState()
        }
    }

    func setEnabled(_ on: Bool) {
        config.enabled = on
        config.save()
        if on {
            Task { await refreshAll() }
        } else {
            announceCurrentState()
        }
    }

    func importFromClaude() -> Int {
        let found = MacLocalWorkspaceConfig.discoverClaudeMcpServers()
        let existingIds = Set(config.mcpServers.map(\.id))
        let fresh = found.filter { !existingIds.contains($0.id) }
        guard !fresh.isEmpty else { return 0 }
        config.mcpServers.append(contentsOf: fresh)
        config.save()
        Task { await refreshAll() }
        return fresh.count
    }

    func rescanSkills() {
        discoveredSkills = MacLocalSkillScanner.scan(skillPaths: config.skillPaths)
    }

    func refreshAll() async {
        reloading = true
        defer { reloading = false }
        rescanSkills()
        if config.enabled {
            mcpSummaries = await mcp.reload(configs: config.mcpServers)
        } else {
            mcpSummaries = []
        }
        announceCurrentState()
    }

    func announceCurrentState() {
        guard let model = boundModel, model.isConnected else { return }
        let frame = WorkspaceAnnounceFrame(
            enabled: config.enabled,
            peerId: config.peerId,
            name: config.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (Host.current().localizedName ?? "Mac")
                : config.name,
            platform: .macos,
            home: FileManager.default.homeDirectoryForCurrentUser.path,
            roots: config.allowedRoots.map(MacLocalWorkspaceConfig.expandTilde),
            mcpServers: config.enabled ? mcpSummaries : [],
            skills: config.enabled ? enabledSkills.map(\.wire) : [],
            // the executor does not take the typed tool requests yet: the bridge tells the agent so instead of sending them
            abilities: nil
        )
        model.sendWorkspaceAnnounce(frame)
    }

    private func handleRequest(_ req: WorkspaceRequestPush) {
        guard config.enabled else {
            boundModel?.sendWorkspaceResponse(
                WorkspaceResponseFrame(id: req.id, ok: false, payload: nil, error: "Local Workspace is disabled on this Mac")
            )
            return
        }
        let cfg = config
        let exec = executor
        let mcpMgr = mcp
        Task.detached(priority: .userInitiated) { [weak self] in
            let response = await exec.execute(req: req, config: cfg, mcp: mcpMgr)
            await MainActor.run {
                self?.boundModel?.sendWorkspaceResponse(response)
            }
        }
    }
}
