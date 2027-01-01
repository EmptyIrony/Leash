package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.AppModel
import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.core.protocol.WorkspaceAbility
import dev.leash.personal.core.protocol.WorkspaceAnnounceFrame
import dev.leash.personal.core.protocol.WorkspaceMcpServerInfo
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import dev.leash.personal.core.protocol.WorkspaceResponseFrame
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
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

    /** Counts the refreshes: a slow one must not put its result over a later one's. */
    private val refreshes = AtomicInteger()

    private val _state = MutableStateFlow(DesktopLocalWorkspaceState(config = DesktopLocalWorkspaceConfig.load(configFile)))
    val state: StateFlow<DesktopLocalWorkspaceState> = _state

    init {
        if (autoBind) {
            model.onBridgeReadyForWorkspace = { announceCurrentState() }
            model.onWorkspaceRequest = { req -> handleRequest(req) }
            model.onWorkspaceCancel = { c -> executor.cancel(c.id) }
            // Without the bridge nobody waits for the answers any more, and no cancel can arrive. Commands in the background
            // go on: they have a time limit of their own, and the agent asks about them again when the bridge is back.
            scope.launch {
                model.state.map { it.isConnected }.distinctUntilChanged().collect { connected -> if (!connected) stopRequests() }
            }
            // Quitting the app ends them; without this they would go on without anyone who knows about them.
            Runtime.getRuntime().addShutdownHook(Thread { executor.stopCommands() })
            refreshAll()
            scope.launch(Dispatchers.IO) { DesktopLocalProcess.sweepScripts() }
        }
    }

    fun setEnabled(enabled: Boolean) {
        updateConfig({ it.copy(enabled = enabled) }, reloadRuntime = enabled)
    }

    fun updateConfig(mutate: (DesktopLocalWorkspaceConfig) -> DesktopLocalWorkspaceConfig, reloadRuntime: Boolean = false) {
        val before = DesktopLocalWorkspaceConfig.current(_state.value.config, configFile)
        val next = mutate(before)
        DesktopLocalWorkspaceConfig.save(next, configFile)
        _state.update { it.copy(config = next) }
        if (before.enabled && !next.enabled) switchedOff()
        else if (before.permittedRoots != next.permittedRoots) scope.launch(Dispatchers.IO) { executor.stopCommandsOutside(next) }
        if (reloadRuntime) {
            refreshAll()
        } else {
            rescanSkills()
            announceCurrentState()
        }
    }

    /**
     * The user chose `path` on this computer for a conversation or a project: agents may work in it from now on. `agreed`
     * when they were asked about their home folder or a whole drive (`needsConsent`).
     */
    fun rememberPickedRoot(path: String, agreed: Boolean = false) {
        val before = DesktopLocalWorkspaceConfig.current(_state.value.config, configFile)
        val next = before.withPickedRoot(path, agreed)
        if (next == before) return
        DesktopLocalWorkspaceConfig.save(next, configFile)
        _state.update { it.copy(config = next) }
        announceCurrentState()
    }

    /** The file `path` names in a conversation's desktop folder, when that folder is on this very computer; null otherwise. */
    suspend fun fileHere(workspace: SessionWorkspaceRef, path: String): File? {
        val config = _state.value.config
        if (workspace.peerId != config.peerId) return null
        return withContext(Dispatchers.IO) { executor.find(path, workspace.root, config) }
    }

    /**
     * Where the whole path `path` (C:\...) leads on this PC, wherever that is, for a conversation in a folder of this PC. Only to
     * show the user the place. Null for any other path, and for a conversation in a folder of another computer.
     */
    internal suspend fun elsewhereHere(workspace: SessionWorkspaceRef, path: String): DesktopLocalPaths.Place? {
        if (workspace.peerId != _state.value.config.peerId) return null
        val name = path.removePrefix("/")   // file:///C:/...
        if (!Regex("[A-Za-z]:[/\\\\].*").matches(name) || !File(name).isAbsolute) return null
        return withContext(Dispatchers.IO) { DesktopLocalPaths.findLocal(name, File(workspace.root).toPath()) }
    }

    private fun switchedOff() {
        refreshes.incrementAndGet()
        stopRequests()
        scope.launch(Dispatchers.IO) { executor.stopCommands() }
        mcp.stop()
        _state.update { it.copy(mcpSummaries = emptyList(), reloading = false) }
    }

    private fun stopRequests() {
        val running = executor.running()
        // Listing and ending processes takes a moment: not on the UI thread.
        if (running.isNotEmpty()) scope.launch(Dispatchers.IO) { running.forEach { it.cancel() } }
    }

    fun importFromClaude(): Int {
        val fresh = _state.value.config.newServersFrom(DesktopLocalWorkspaceConfig.discoverClaudeMcpServers())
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
        val number = refreshes.incrementAndGet()
        val cfg = _state.value.config
        val probing = mcp.begin(if (cfg.enabled) cfg.mcpServers else emptyList())
        _state.update { it.copy(reloading = true, mcpSummaries = mcp.summaries()) }
        scope.launch {
            val skills = withContext(Dispatchers.IO) { DesktopLocalSkillScanner.scan(cfg.skillPaths) }
            if (number != refreshes.get()) return@launch
            _state.update { it.copy(discoveredSkills = skills) }
            val summaries = withContext(Dispatchers.IO) {
                probing.await { known ->
                    // Someone is slow: the servers that did answer are usable already.
                    scope.launch {
                        if (number == refreshes.get()) {
                            _state.update { it.copy(mcpSummaries = known) }
                            announceCurrentState()
                        }
                    }
                }
            }
            if (summaries == null || number != refreshes.get()) return@launch
            _state.update { it.copy(mcpSummaries = summaries, reloading = false) }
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
            roots = cfg.permittedRoots.map(DesktopLocalWorkspaceConfig::expandHome),
            mcpServers = if (cfg.enabled) st.mcpSummaries else emptyList(),
            skills = if (cfg.enabled) st.enabledSkills.map { it.toWire() } else emptyList(),
            abilities = listOf(WorkspaceAbility.Tools, WorkspaceAbility.BackgroundCommands, WorkspaceAbility.ProjectContext),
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
        val job = executor.open(req)
        scope.launch {
            val response = withContext(Dispatchers.IO) {
                executor.execute(req, cfg, mcp, job)
            }
            model.sendWorkspaceResponse(response)
        }
    }
}
