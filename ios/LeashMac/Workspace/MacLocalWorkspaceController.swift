import Foundation
import Observation
import OSLog

/// Coordinates this Mac's local workspace host: loads config, scans local Skills, probes local MCP servers,
/// announces capabilities over the bridge WebSocket, and serves incoming `workspace_request` frames.
///
/// While the feature is off it does nothing: no scan, no child process, and the bridge hears nothing of this Mac.
@Observable
@MainActor
final class MacLocalWorkspaceController {
    static let shared = MacLocalWorkspaceController(home: .user, path: .user)

    private(set) var config: MacLocalWorkspaceConfig
    private(set) var mcpSummaries: [WorkspaceMcpServerInfo] = []
    private(set) var discoveredSkills: [MacLocalSkillScanner.DiscoveredSkill] = []
    private(set) var reloading = false
    /// The settings file could not be read. `aside`: where it was put; nil when it is still there, and nothing is saved.
    private(set) var damagedConfig: (aside: String?, found: Bool) = (nil, false)

    /// What the bridge may ask of this version of the app.
    static let abilities: [WorkspaceAbility] = [.tools, .backgroundCommands, .projectContext, .sameComputer]

    var configPath: String { home.configPath }

    @ObservationIgnored private let home: MacLocalHome
    @ObservationIgnored private let path: MacToolPath
    @ObservationIgnored private let mcp: MacLocalMcpManager
    @ObservationIgnored private let executor: MacLocalWorkspaceExecutor
    @ObservationIgnored private weak var boundModel: AppModel?
    @ObservationIgnored private let log = Logger(subsystem: "Leash", category: "LocalWorkspace")
    /// The bridge has this Mac on its list, on the connection that is up now.
    @ObservationIgnored private var announced = false
    @ObservationIgnored private var refreshes = 0
    @ObservationIgnored private var scans = 0

    init(home: MacLocalHome, path: MacToolPath) {
        self.home = home
        self.path = path
        mcp = MacLocalMcpManager(path: path)
        executor = MacLocalWorkspaceExecutor(home: home, path: path)
        switch MacLocalWorkspaceConfig.load(home: home) {
        case .fine(let loaded): config = loaded
        case .damaged(let aside):
            config = MacLocalWorkspaceConfig()
            damagedConfig = (aside, true)
            log.error("the local workspace settings could not be read; \(aside.map { "kept as " + $0 } ?? "left as they are", privacy: .private)")
        }
    }

    /// Enabled local skills ready to advertise to bridge-hosted agents.
    var enabledSkills: [MacLocalSkillScanner.DiscoveredSkill] {
        let disabled = Set(config.disabledSkills)
        return discoveredSkills.filter { !disabled.contains($0.name) }
    }

    var totalMcpToolCount: Int {
        mcpSummaries.reduce(0) { $0 + $1.toolCount }
    }

    func bind(to model: AppModel) {
        boundModel = model
        model.onBridgeReadyForWorkspace = { [weak self] in
            // a new connection: the bridge has given up on what it asked over the old one
            self?.executor.cancelAll()
            self?.announced = false
            Task { @MainActor in self?.announceCurrentState() }
        }
        model.onWorkspaceRequest = { [weak self] req in
            self?.handleRequest(req)
        }
        model.onWorkspaceCancel = { [weak self] cancel in
            self?.executor.cancel(id: cancel.id)
        }
        stopWorkWhenDisconnected()
        if config.enabled { Task { await refreshAll() } }
    }

    // MARK: settings

    func update(_ mutate: (inout MacLocalWorkspaceConfig) -> Void, reloadRuntime: Bool = false) {
        let before = config
        mutate(&config)
        save()
        if config.permittedRoots != before.permittedRoots {
            Task { [config, executor] in try? await MacWorkerThread.run { executor.stopCommands(notAllowedBy: config) } }
        }
        if reloadRuntime {
            Task { await refreshAll() }
        } else if config.skillPaths != before.skillPaths {
            rescanSkills()
        } else {
            announceCurrentState()
        }
    }

    func setEnabled(_ on: Bool) {
        config.enabled = on
        save()
        if on {
            Task { await refreshAll() }
        } else {
            executor.stopAll()
            announceCurrentState()
            // stops the questions to MCP servers that are still open
            Task { await refreshAll() }
        }
    }

    /// The app quits. Holds it up for as long as what runs for agents takes to end, a few seconds at most.
    func quit() {
        executor.stopAll()
        executor.waitUntilIdle(5)
    }

    private func save() {
        guard !(damagedConfig.found && damagedConfig.aside == nil) else { return }
        do { try config.save(home: home) } catch {
            log.error("the local workspace settings could not be saved: \(error.localizedDescription, privacy: .private)")
        }
    }

    func addServer(_ server: MacLocalMcpServerConfig) {
        update({ config in
            var server = server
            server.id = MacLocalWorkspaceConfig.freeServerId(for: server.name, taken: config.mcpServers.map(\.id))
            config.mcpServers.append(server)
        }, reloadRuntime: true)
    }

    func importFromClaude() -> Int {
        var added = 0
        let found = MacLocalWorkspaceConfig.discoverClaudeMcpServers(home: home)
        guard !found.isEmpty else { return 0 }
        update({ added = $0.add(found) }, reloadRuntime: true)
        return added
    }

    /// The user chose `folder` of this Mac in a form, for a conversation or project: agents may work in it from now on.
    /// Only for that; a folder the bridge names is none the user chose. `agreed`: see `needsConsent`.
    func rememberPicked(_ folder: String, agreed: Bool) {
        guard config.enabled, config.notePicked(folder, agreed: agreed, home: home) else { return }
        save()
        announceCurrentState()
    }

    /// The user must be asked before `rememberPicked`: it is their home folder or a whole volume.
    func needsConsent(_ folder: String) -> Bool { config.needsConsent(folder, home: home) }

    /// The first of `folders` a form may fill in by itself.
    func proposal(_ folders: [String]) -> String? { config.proposal(folders, home: home) }

    // MARK: what this Mac offers

    /// Looks through the skill folders in the background, then tells the bridge.
    func rescanSkills() { Task { await scanSkills(); announceCurrentState() } }

    private func scanSkills() async {
        scans += 1
        let mine = scans
        let (paths, home) = (config.skillPaths, home)
        let found = try? await MacWorkerThread.run { MacLocalSkillScanner.scan(skillPaths: paths, home: home) }
        if mine == scans, let found { discoveredSkills = found }
    }

    /// `fromUser`: the Reload button, which also asks the shell for its PATH again.
    func refreshAll(fromUser: Bool = false) async {
        refreshes += 1
        let mine = refreshes
        if fromUser { path.forget() }
        guard config.enabled else {
            mcpSummaries = []
            reloading = false
            _ = await mcp.reload(configs: [])
            return
        }
        reloading = true
        await scanSkills()
        guard mine == refreshes else { return }
        mcpSummaries = mcpSummaries.filter { known in config.mcpServers.contains { $0.enabled && $0.id == known.id } }
        // the folders and the quick servers do not wait for the slowest one
        announceCurrentState()
        let found = await mcp.reload(configs: config.mcpServers) { [weak self] sofar in await self?.show(sofar, of: mine) }
        guard mine == refreshes else { return }
        if let found { mcpSummaries = found }
        reloading = false
        announceCurrentState()
    }

    private func show(_ servers: [WorkspaceMcpServerInfo], of refresh: Int) {
        guard refresh == refreshes, config.enabled, servers != mcpSummaries else { return }
        mcpSummaries = servers
        announceCurrentState()
    }

    func announceCurrentState() {
        guard let model = boundModel, model.isConnected else { return }
        guard config.enabled else {
            // only to take back what was said before
            guard announced else { return }
            announced = false
            model.sendWorkspaceAnnounce(WorkspaceAnnounceFrame(
                enabled: false, peerId: config.peerId, name: "", platform: .macos, home: "", roots: [], mcpServers: [], skills: [], abilities: nil
            ))
            return
        }
        announced = true
        let name = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        model.sendWorkspaceAnnounce(WorkspaceAnnounceFrame(
            enabled: true,
            peerId: config.peerId,
            name: name.isEmpty ? (Host.current().localizedName ?? "Mac") : name,
            platform: .macos,
            home: home.path,
            roots: config.permittedRoots.map(home.expandTilde),
            mcpServers: mcpSummaries,
            skills: enabledSkills.map(\.wire),
            abilities: Self.abilities
        ))
    }

    // MARK: requests

    /// The bridge drops what it asked when the connection goes; nobody would get the answers. Commands in the background go
    /// on: the agent finds them again.
    private func stopWorkWhenDisconnected() {
        guard let model = boundModel else { return }
        let connected = withObservationTracking { model.isConnected } onChange: { [weak self] in
            Task { @MainActor in self?.stopWorkWhenDisconnected() }
        }
        if !connected { executor.cancelAll() }
    }

    private func handleRequest(_ req: WorkspaceRequestPush) {
        guard config.enabled else {
            boundModel?.sendWorkspaceResponse(
                WorkspaceResponseFrame(id: req.id, ok: false, payload: nil, error: "Local Workspace is disabled on this Mac")
            )
            return
        }
        // here, not in the task: a cancel can be the very next message
        executor.accept(req.id)
        Task { [config, executor, mcp, weak self] in
            let response = await executor.execute(req: req, config: config, mcp: mcp)
            self?.boundModel?.sendWorkspaceResponse(response)
        }
    }
}
