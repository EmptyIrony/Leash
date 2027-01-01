package dev.leash.personal.desktop.welcome

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.border
import androidx.compose.foundation.focusable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.WorkspacePick
import dev.leash.personal.core.permits
import dev.leash.personal.core.protocol.WorkspacePeerSummary
import dev.leash.personal.core.toProblem
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.isBridgeThisComputer
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.newsession_agent
import dev.leash.personal.desktop.res.newsession_browse
import dev.leash.personal.desktop.res.newsession_browse_folders
import dev.leash.personal.desktop.res.newsession_browse_help
import dev.leash.personal.desktop.res.newsession_cancel
import dev.leash.personal.desktop.res.newsession_clear
import dev.leash.personal.desktop.res.newsession_folder
import dev.leash.personal.desktop.res.newsession_hint
import dev.leash.personal.desktop.res.newsession_no_recent
import dev.leash.personal.desktop.res.newsession_no_recent_hint
import dev.leash.personal.desktop.res.newsession_not_running
import dev.leash.personal.desktop.res.newsession_recent
import dev.leash.personal.desktop.res.newsession_start
import dev.leash.personal.desktop.res.newsession_starting
import dev.leash.personal.desktop.res.newsession_subtitle
import dev.leash.personal.desktop.res.newsession_title
import dev.leash.personal.desktop.res.ws_choose_folder
import dev.leash.personal.desktop.res.ws_no_recent_local_hint
import dev.leash.personal.desktop.res.ws_not_permitted
import dev.leash.personal.desktop.res.ws_peer_offline
import dev.leash.personal.desktop.settings.pickLocalDirectory
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.SheetBanner
import dev.leash.personal.desktop.ui.SheetErrorBanner
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.SheetSectionLabel
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.desktop.ui.sheetSunken
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.welcome.FolderPaths
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/**
 * The New Conversation sheet (ios MacNewSessionSheet), in New Thread's grammar: agent pods with live state, an optional
 * Location switcher (This Computer / online desktop peers vs Cloud/Bridge), a folder field that takes a typed or pasted path,
 * and a well of recent folders. One click picks a folder, a double click (or Enter) starts there; Up / Down walk the list and
 * Ctrl+1…9 pick an agent, so Ctrl+N then Enter starts a conversation in the most recent folder. [onCreated] gets the new session's id.
 */
@Composable
fun DesktopNewSessionSheet(visible: Boolean, onCreated: (String) -> Unit, onDismiss: () -> Unit) {
    var browsing by remember { mutableStateOf<BrowseRequest?>(null) }
    var picked by remember { mutableStateOf<String?>(null) }
    var broadAsk by remember { mutableStateOf<BroadFolderAsk?>(null) }
    DesktopSheet(visible, onDismiss, maxWidth = 564.dp) {
        NewSessionContent(onCreated, onDismiss, onBrowse = { browsing = it }, onBroadFolder = { broadAsk = it }, browsedFolder = picked, onBrowsedTaken = { picked = null })
    }
    val req = browsing
    DesktopFolderBrowserSheet(
        visible = visible && req != null,
        initialPath = req?.initialPath,
        agent = req?.agent ?: "agy",
        onPick = { picked = it },
        onDismiss = { browsing = null },
    )
    DesktopBroadFolderDialog(broadAsk.takeIf { visible }) { broadAsk = null }
}

/** What the folder browser opens on. */
private class BrowseRequest(val initialPath: String?, val agent: String)

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun NewSessionContent(
    onCreated: (String) -> Unit,
    onDismiss: () -> Unit,
    onBrowse: (BrowseRequest) -> Unit,
    onBroadFolder: (BroadFolderAsk) -> Unit,
    browsedFolder: String?,
    onBrowsedTaken: () -> Unit,
) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val state by model.state.collectAsState()
    val localWs by shell.localWorkspace.state.collectAsState()
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val chooseFolderTitle = stringResource(Res.string.ws_choose_folder)

    val localPeerId = localWs.config.peerId
    val agentIds = if (state.agents.isEmpty()) listOf("agy") else state.agents.map { it.id }
    var agent by remember { mutableStateOf(state.lastNewAgent.takeIf { it in agentIds } ?: agentIds.first()) }
    val bridgeIsThisComputer = remember(state.bridgeHome, state.bridgeHostname, state.bridgePlatform, agent, state.agents) {
        isBridgeThisComputer(state, agent)
    }
    val omitPeerId = if (bridgeIsThisComputer) localPeerId else null
    val bridgeTarget = Triple(state.host, state.port, state.useDemo)
    var selectedPeerId by remember(bridgeTarget) {
        mutableStateOf(
            WorkspacePick.initialPeerId(localWs.config.enabled, localPeerId, state.workspacePeers, bridgeIsThisComputer),
        )
    }
    var lastPeer by remember(bridgeTarget) { mutableStateOf<WorkspacePeerSummary?>(null) }
    val pick = remember(selectedPeerId, state.workspacePeers, lastPeer, omitPeerId) {
        WorkspacePick.of(selectedPeerId, state.workspacePeers, lastPeer, omitPeerId)
    }
    val effectiveSelectedPeerId = pick.id
    LaunchedEffect(omitPeerId) {
        if (omitPeerId != null) {
            if (selectedPeerId == omitPeerId) selectedPeerId = null
            if (lastPeer?.peerId == omitPeerId) lastPeer = null
        }
    }
    LaunchedEffect(pick) { if (pick.online) lastPeer = pick.peer }
    val activePeer = pick.peer
    val isLocalThisComputer = activePeer?.peerId == localPeerId
    // What the user switched off, per computer: a fresh announcement of the same one must not switch it on again.
    var mcpOff by remember(effectiveSelectedPeerId) { mutableStateOf(emptySet<String>()) }
    var skillsOff by remember(effectiveSelectedPeerId) { mutableStateOf(emptySet<String>()) }

    var folderPath by remember { mutableStateOf("") }
    var selectedFolder by remember { mutableStateOf<String?>(null) }
    var creating by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    val fieldFocus = remember { FocusRequester() }
    val listFocus = remember { FocusRequester() }
    var fieldFocused by remember { mutableStateOf(false) }

    val peerChoices = pick.choices(state.workspacePeers, omitPeerId)
    val recent = remember(state.sessions, agent, activePeer) {
        if (activePeer != null) {
            (state.recentLocalFolders(activePeer.peerId) + activePeer.roots).distinct()
        } else {
            state.recentFolders(agent)
        }
    }
    val ready = state.isReady(agent)
    val canBrowse = if (activePeer != null) isLocalThisComputer && creating == null else state.isConnected && ready && creating == null
    fun displayPath(cwd: String): String =
        if (activePeer != null) state.shortLocalPath(cwd, activePeer.home) else state.shortPath(cwd, agent)

    val activeHome = activePeer?.home ?: state.home(agent)
    val resolvedPath = selectedFolder?.takeIf { folderPath == displayPath(it) } ?: FolderPaths.expandHome(folderPath, activeHome)
    val canStart = resolvedPath.isNotEmpty() && ready && creating == null && !pick.blocked
    val notPermitted = activePeer != null && !isLocalThisComputer && pick.online && !activePeer.permits(resolvedPath)
    // one height across agents, so switching never resizes the sheet; short only when no agent has any
    val wellHeight = if (agentIds.any { state.recentFolders(it).isNotEmpty() } || recent.isNotEmpty()) 216.dp else 140.dp

    fun choose(cwd: String) {
        selectedFolder = cwd
        folderPath = displayPath(cwd)
        error = null
    }
    fun resetFolder(st: AppState, a: String) {
        val list = if (activePeer != null) (st.recentLocalFolders(activePeer.peerId) + activePeer.roots).distinct() else st.recentFolders(a)
        val first = if (isLocalThisComputer) localWs.config.proposal(list) else list.firstOrNull()
        if (first != null) {
            selectedFolder = first
            folderPath = displayPath(first)
        } else if (activePeer != null) {
            // Which folder agents get on a desktop is the user's choice.
            selectedFolder = null
            folderPath = ""
        } else {
            selectedFolder = null
            folderPath = st.home(a)?.let { st.shortPath(it, a) }.orEmpty()
        }
        error = null
    }
    fun isSelected(cwd: String) = selectedFolder == cwd && folderPath == displayPath(cwd)
    fun move(delta: Int): Boolean {
        if (recent.isEmpty() || creating != null) return false
        val at = recent.indexOfFirst { isSelected(it) }
        val next = if (at >= 0) (at + delta).coerceIn(0, recent.lastIndex) else if (delta > 0) 0 else recent.lastIndex
        choose(recent[next])
        return true
    }
    fun pickAgent(id: String) {
        if (id == agent) return
        agent = id
        model.setLastNewAgent(id)
    }
    fun triggerBrowse() {
        if (isLocalThisComputer) {
            val pickedDir = pickLocalDirectory(chooseFolderTitle, resolvedPath.ifEmpty { null })
            if (pickedDir != null) choose(pickedDir)
        } else {
            onBrowse(BrowseRequest(resolvedPath.ifEmpty { null }, agent))
        }
    }
    // Enter can arrive twice (the field and the sheet), so it checks creating first
    fun start(folder: String? = null, agreed: Boolean = false) {
        if (creating != null || !ready || pick.blocked) return
        if (folder != null) choose(folder)
        val cwd = folder ?: resolvedPath
        if (cwd.isEmpty()) return
        if (isLocalThisComputer && !agreed && localWs.config.needsConsent(cwd)) {
            onBroadFolder(BroadFolderAsk(cwd) { start(cwd, agreed = true) })
            return
        }
        val a = agent
        val wsRef = pick.ref(cwd, mcpOff, skillsOff)
        if (isLocalThisComputer) shell.localWorkspace.rememberPickedRoot(cwd, agreed)
        creating = cwd
        error = null
        scope.launch {
            try {
                val id = model.newSession(cwd, a, workspace = wsRef)
                creating = null
                onCreated(id)
            } catch (e: Exception) {
                error = problemText(e.toProblem())
                creating = null
            }
        }
    }

    LaunchedEffect(agent, effectiveSelectedPeerId) {
        resetFolder(model.state.value, agent)
        runCatching { if (recent.isEmpty()) fieldFocus.requestFocus() else listFocus.requestFocus() }
    }
    LaunchedEffect(browsedFolder) {
        if (browsedFolder != null) { choose(browsedFolder); onBrowsedTaken() }
    }

    Column(
        Modifier.onPreviewKeyEvent { e ->
            if (e.type != KeyEventType.KeyDown || creating != null) return@onPreviewKeyEvent false
            val digit = DIGITS.indexOf(e.key)
            when {
                e.isCtrlPressed && digit in agentIds.indices.take(9) -> { pickAgent(agentIds[digit]); true }
                e.key == Key.Enter || e.key == Key.NumPadEnter -> { start(); true }
                e.key == Key.DirectionDown -> move(1)
                e.key == Key.DirectionUp -> move(-1)
                else -> false
            }
        },
    ) {
        SheetHeader(stringResource(Res.string.newsession_title), close = onDismiss, subtitle = stringResource(Res.string.newsession_subtitle))
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            if (agentIds.size > 1 || !ready) {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    SheetSectionLabel(stringResource(Res.string.newsession_agent))
                    val remoteIds = remember(state.teamBoard, state.teamSupported, state.teamSampleBoard) {
                        if (shell.team.isSample(state)) emptySet() else shell.team.board(state).members.filter { it.isRemote }.map { it.id }.toSet()
                    }
                    if (agentIds.size <= 3) {
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            agentIds.forEach { id ->
                                NewSessionAgentPod(id, state.agentLabel(id), podState(state, id), id in remoteIds, id == agent, Modifier.weight(1f)) { pickAgent(id) }
                            }
                        }
                    } else {
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp), maxItemsInEachRow = 3) {
                            agentIds.forEach { id ->
                                NewSessionAgentPod(id, state.agentLabel(id), podState(state, id), id in remoteIds, id == agent, Modifier.weight(1f).widthIn(min = 155.dp)) { pickAgent(id) }
                            }
                        }
                    }
                    AnimatedVisibility(!ready) {
                        SheetBanner(stringResource(Res.string.newsession_not_running, state.agentLabel(agent)), LeashIcons.agentExited, c.attention)
                    }
                }
            }

            if (peerChoices.isNotEmpty()) {
                DesktopNewSessionWorkspacePicker(
                    peers = peerChoices,
                    localPeerId = localPeerId,
                    bridgeHostname = state.bridgeHostname,
                    selectedPeerId = effectiveSelectedPeerId,
                    onSelectPeer = { selectedPeerId = it },
                    selectedMcpIds = pick.mcpServers.mapTo(HashSet()) { it.id } - mcpOff,
                    onToggleMcp = { id -> mcpOff = if (id in mcpOff) mcpOff - id else mcpOff + id },
                    selectedSkillNames = activePeer?.skills.orEmpty().mapTo(HashSet()) { it.name } - skillsOff,
                    onToggleSkill = { name -> skillsOff = if (name in skillsOff) skillsOff - name else skillsOff + name },
                    onOpenSettings = { shell.openSettings() },
                    bridgeIsThisComputer = bridgeIsThisComputer,
                )
                AnimatedVisibility(pick.blocked) {
                    SheetBanner(stringResource(Res.string.ws_peer_offline, activePeer?.name.orEmpty()), LeashIcons.warning, c.attention)
                }
            }

            // Folder
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    SheetSectionLabel(stringResource(Res.string.newsession_folder))
                    Spacer(Modifier.weight(1f))
                    BrowseButton(stringResource(Res.string.newsession_browse), canBrowse) { triggerBrowse() }
                }
                val hover = remember { MutableInteractionSource() }
                val hovered by hover.collectIsHoveredAsState()
                Row(
                    Modifier.fillMaxWidth().height(34.dp).hoverable(hover)
                        .sheetSunken(stroke = if (fieldFocused) c.accent.copy(alpha = 0.65f) else c.hairline)
                        .padding(start = 10.dp, end = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(LeashIcons.folder, null, Modifier.size(14.dp), tint = c.textSecondary)
                    DeskTextField(
                        folderPath, { folderPath = it }, "~/…",
                        modifier = Modifier.focusRequester(fieldFocus).onFocusChanged { fieldFocused = it.isFocused },
                        enabled = creating == null,
                    )
                    if (folderPath.isNotEmpty() && (fieldFocused || hovered)) {
                        FieldClearButton(stringResource(Res.string.newsession_clear)) {
                            folderPath = ""
                            selectedFolder = null
                            runCatching { fieldFocus.requestFocus() }
                        }
                    }
                }
                AnimatedVisibility(notPermitted) {
                    SheetBanner(stringResource(Res.string.ws_not_permitted, activePeer?.name.orEmpty()), LeashIcons.warning, c.attention)
                }
            }

            // Recent folders
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SheetSectionLabel(stringResource(Res.string.newsession_recent))
                Box(Modifier.fillMaxWidth().height(wellHeight).sheetSunken()) {
                    if (recent.isEmpty()) {
                        Column(Modifier.fillMaxSize().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically)) {
                            Icon(LeashIcons.folder, null, Modifier.size(24.dp), tint = c.textTertiary)
                            Text(stringResource(Res.string.newsession_no_recent), style = DeskType.of(13f, FontWeight.Medium), color = c.textSecondary)
                            Text(
                                if (activePeer != null) stringResource(Res.string.ws_no_recent_local_hint, activePeer.name)
                                else stringResource(Res.string.newsession_no_recent_hint, state.agentLabel(agent)),
                                style = DeskType.of(12f),
                                color = c.textTertiary,
                            )
                            if (canBrowse) {
                                BrowseButton(stringResource(Res.string.newsession_browse_folders), canBrowse) { triggerBrowse() }
                            }
                        }
                    } else {
                        val list = rememberLazyListState()
                        LaunchedEffect(selectedFolder) {
                            val i = recent.indexOf(selectedFolder)
                            if (i >= 0) list.animateScrollToItem(i)
                        }
                        LazyColumn(
                            Modifier.fillMaxSize().focusRequester(listFocus).focusable(),
                            state = list,
                            contentPadding = androidx.compose.foundation.layout.PaddingValues(4.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            items(recent, key = { it }) { cwd ->
                                RecentFolderRow(
                                    name = FolderPaths.folderName(cwd),
                                    path = displayPath(cwd),
                                    selected = isSelected(cwd),
                                    busy = creating == cwd,
                                    onSelect = { choose(cwd); runCatching { listFocus.requestFocus() } },
                                    onConfirm = { start(cwd) },
                                )
                            }
                        }
                    }
                }
            }
            val err = error
            AnimatedVisibility(err != null) { SheetErrorBanner(err.orEmpty()) }
        }
        SheetFooter(leading = {
            if (creating != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Spinner(size = 13.dp)
                    Text(stringResource(Res.string.newsession_starting), style = DeskType.of(12f), color = c.textSecondary)
                }
            } else {
                Text(stringResource(Res.string.newsession_hint), style = DeskType.of(12f), color = c.textSecondary)
            }
        }) {
            LeashButton(stringResource(Res.string.newsession_cancel), onDismiss, style = ButtonStyle.Tinted, size = ButtonSize.Small)
            LeashButton(stringResource(Res.string.newsession_start), { start() }, size = ButtonSize.Small, enabled = canStart)
        }
    }
}

private val DIGITS = listOf(Key.One, Key.Two, Key.Three, Key.Four, Key.Five, Key.Six, Key.Seven, Key.Eight, Key.Nine)

private fun podState(state: AppState, id: String): PodLiveness = when {
    state.isReady(id) -> PodLiveness.Ready
    state.isConnected && state.agent(id)?.state.let { it == "starting" || it == "connecting" } -> PodLiveness.Starting
    else -> PodLiveness.Offline
}

@Composable
private fun BrowseButton(text: String, enabled: Boolean, onClick: () -> Unit) {
    DeskTooltip(stringResource(Res.string.newsession_browse_help)) {
        AccentLinkButton(text, LeashIcons.folder, enabled, onClick)
    }
}
