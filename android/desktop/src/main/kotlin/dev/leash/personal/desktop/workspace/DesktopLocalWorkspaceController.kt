package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.AppModel
import dev.leash.personal.core.protocol.WorkspaceAnnounceFrame
import dev.leash.personal.core.protocol.WorkspaceMcpServerInfo
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import dev.leash.personal.core.protocol.WorkspaceResponseFrame
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

data class DesktopLocalWorkspaceState(
    val config: DesktopLocalWorkspaceConfig = DesktopLocalWorkspaceConfig(),
    val mcpSummaries: List<WorkspaceMcpServerInfo> = emptyList(),
    val discoveredSkills: List<DesktopLocalSkillScanner.DiscoveredSkill> = emptyList(),
    val reloading: Boolean = false,
) {
    val enabledSkills: List<DesktopLocalSkillScanner.DiscoveredSkill>
        get() {
            val disabled = config.disabledSkills.toSet()
            return discoveredSkills.filter { it.name !in disabled }
        }

    val totalMcpToolCount: Long
        get() = mcpSummaries.sumOf { it.toolCount }
}

/**
 * Coordinates this desktop PC's local workspace peer: persists config, scans local `SKILL.md` skills,
 * probes local MCP servers, announces capabilities over the bridge WebSocket, and executes incoming
 * `workspace_request` frames off the UI thread.
 */
class DesktopLocalWorkspaceController(
    private val model: AppModel,
    private val scope: CoroutineScope,
    private val configFile: File = DesktopLocalWorkspaceConfig.configFile(),
    autoBind: Boolean = true,
) {
    private val mcp = DesktopLocalMcpManager()
    private val executor = DesktopLocalWorkspaceExecutor()

    private val _state = MutableStateFlow(DesktopLocalWorkspaceState(config = DesktopLocalWorkspaceConfig.load(configFile)))
    val state: StateFlow<DesktopLocalWorkspaceState> = _state

    init {
        if (autoBind) {
            model.onBridgeReadyForWorkspace = { announceCurrentState() }
            model.onWorkspaceRequest = { req -> handleRequest(req) }
            model.onWorkspaceCancel = { c -> executor.cancel(c.id) }
            refreshAll()
        }
    }

    fun setEnabled(enabled: Boolean) {
        updateConfig({ it.copy(enabled = enabled) }, reloadRuntime = enabled)
    }

    fun updateConfig(mutate: (DesktopLocalWorkspaceConfig) -> DesktopLocalWorkspaceConfig, reloadRuntime: Boolean = false) {
        val next = mutate(_state.value.config)
        DesktopLocalWorkspaceConfig.save(next, configFile)
        _state.update { it.copy(config = next) }
        if (reloadRuntime) {
            refreshAll()
        } else {
            rescanSkills()
            announceCurrentState()
        }
    }

    fun importFromClaude(): Int {
        val found = DesktopLocalWorkspaceConfig.discoverClaudeMcpServers()
        val existing = _state.value.config.mcpServers.mapTo(HashSet()) { it.id }
        val fresh = found.filter { it.id !in existing }
        if (fresh.isEmpty()) return 0
        updateConfig({ it.copy(mcpServers = it.mcpServers + fresh) }, reloadRuntime = true)
        return fresh.size
    }

    fun rescanSkills() {
        val cfg = _state.value.config
        val skills = DesktopLocalSkillScanner.scan(cfg.skillPaths)
        _state.update { it.copy(discoveredSkills = skills) }
    }

    fun refreshAll() {
        scope.launch {
            _state.update { it.copy(reloading = true) }
            val cfg = _state.value.config
            val (skills, summaries) = withContext(Dispatchers.IO) {
                val scanned = DesktopLocalSkillScanner.scan(cfg.skillPaths)
                val mcps = if (cfg.enabled) mcp.reload(cfg.mcpServers) else emptyList()
                scanned to mcps
            }
            _state.update { it.copy(discoveredSkills = skills, mcpSummaries = summaries, reloading = false) }
            announceCurrentState()
        }
    }

    fun announceCurrentState() {
        if (!model.state.value.isConnected) return
        val st = _state.value
        val cfg = st.config
        val name = cfg.name.trim().ifEmpty { DesktopLocalWorkspaceConfig.defaultHostName() }
        val frame = WorkspaceAnnounceFrame(
            enabled = cfg.enabled,
            peerId = cfg.peerId,
            name = name,
            platform = DesktopLocalWorkspaceConfig.detectPlatform(),
            home = DesktopLocalWorkspaceConfig.homeDir(),
            roots = cfg.allowedRoots.map(DesktopLocalWorkspaceConfig::expandHome),
            mcpServers = if (cfg.enabled) st.mcpSummaries else emptyList(),
            skills = if (cfg.enabled) st.enabledSkills.map { it.toWire() } else emptyList(),
        )
        model.sendWorkspaceAnnounce(frame)
    }

    private fun handleRequest(req: WorkspaceRequestPush) {
        val cfg = _state.value.config
        if (!cfg.enabled) {
            model.sendWorkspaceResponse(
                WorkspaceResponseFrame(id = req.id, ok = false, payload = null, error = "Local Workspace is disabled on this computer"),
            )
            return
        }
        scope.launch {
            val response = withContext(Dispatchers.IO) {
                executor.execute(req, cfg, mcp)
            }
            model.sendWorkspaceResponse(response)
        }
    }
}
