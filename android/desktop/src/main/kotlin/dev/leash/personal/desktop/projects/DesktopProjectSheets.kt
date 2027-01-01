package dev.leash.personal.desktop.projects

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.ErrorOutline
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.WorkspacePick
import dev.leash.personal.core.createProject
import dev.leash.personal.core.permits
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.WorkspacePeerSummary
import dev.leash.personal.core.updateProject
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.isBridgeThisComputer
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.newsession_cancel
import dev.leash.personal.desktop.res.proj_form_agent
import dev.leash.personal.desktop.res.proj_form_color
import dev.leash.personal.desktop.res.proj_form_create
import dev.leash.personal.desktop.res.proj_form_folder
import dev.leash.personal.desktop.res.proj_form_folder_footer
import dev.leash.personal.desktop.res.proj_form_goal
import dev.leash.personal.desktop.res.proj_form_goal_hint
import dev.leash.personal.desktop.res.proj_form_name
import dev.leash.personal.desktop.res.proj_form_name_hint
import dev.leash.personal.desktop.res.proj_form_notes
import dev.leash.personal.desktop.res.proj_form_notes_hint
import dev.leash.personal.desktop.res.proj_form_save
import dev.leash.personal.desktop.res.proj_form_wakes
import dev.leash.personal.desktop.res.proj_local_footer
import dev.leash.personal.desktop.res.proj_new
import dev.leash.personal.desktop.res.proj_settings
import dev.leash.personal.desktop.res.ws_choose_folder
import dev.leash.personal.desktop.res.ws_location_label
import dev.leash.personal.desktop.res.ws_not_permitted
import dev.leash.personal.desktop.res.ws_peer_offline
import dev.leash.personal.desktop.settings.FormField
import dev.leash.personal.desktop.settings.pickLocalDirectory
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.SheetBanner
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.desktop.welcome.BroadFolderAsk
import dev.leash.personal.desktop.welcome.DesktopBroadFolderDialog
import dev.leash.personal.desktop.welcome.DesktopNewSessionWorkspacePicker
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSwitch
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/** Project tint colors matching Apple's ProjectTint palette. */
internal fun projectTintColor(tint: ProjectTint): Color = when (tint) {
    ProjectTint.Indigo -> Color(0xFF5B6CFA)
    ProjectTint.Cyan -> Color(0xFF0EA5E9)
    ProjectTint.Mint -> Color(0xFF10B981)
    ProjectTint.Amber -> Color(0xFFF59E0B)
    ProjectTint.Coral -> Color(0xFFF97316)
    ProjectTint.Magenta -> Color(0xFFEC4899)
}

@Composable
internal fun ProjectTintBadge(tint: ProjectTint, name: String, size: Dp = 26.dp) {
    val color = projectTintColor(tint)
    val letter = name.trim().firstOrNull()?.uppercaseChar()?.toString() ?: "P"
    Box(
        Modifier
            .size(size)
            .clip(RoundedCornerShape(size * 0.28f))
            .background(color.copy(alpha = 0.16f))
            .border(1.dp, color.copy(alpha = 0.35f), RoundedCornerShape(size * 0.28f)),
        contentAlignment = Alignment.Center,
    ) {
        Text(letter, style = DeskType.of((size.value * 0.48f), FontWeight.Bold), color = color)
    }
}

@Composable
internal fun DesktopNewProjectSheet(
    visible: Boolean,
    onCreated: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val shell = LocalDesktopShell.current
    val state by shell.model.state.collectAsState()
    val wsState by shell.localWorkspace.state.collectAsState()
    val scope = rememberCoroutineScope()
    val c = Leash.colors

    val agents = state.agents
    val chooseFolderTitle = stringResource(Res.string.ws_choose_folder)
    val localPeerId = wsState.config.peerId
    val bridgeTarget = Triple(state.host, state.port, state.useDemo)

    fun defaultAgent(st: AppState): String =
        st.agents.firstOrNull { st.isReady(it.id) }?.id ?: st.agents.firstOrNull()?.id ?: "claude"

    var name by remember { mutableStateOf("") }
    var tint by remember { mutableStateOf(ProjectTint.Indigo) }
    var agent by remember { mutableStateOf(defaultAgent(state)) }
    val bridgeIsThisComputer = remember(state.bridgeHome, state.bridgeHostname, state.bridgePlatform, agent, state.agents) {
        isBridgeThisComputer(state, agent)
    }
    val omitPeerId = if (bridgeIsThisComputer) localPeerId else null
    var selectedPeerId by remember(bridgeTarget) {
        mutableStateOf(
            WorkspacePick.initialPeerId(wsState.config.enabled, localPeerId, state.workspacePeers, bridgeIsThisComputer),
        )
    }
    var lastPeer by remember(bridgeTarget) { mutableStateOf<WorkspacePeerSummary?>(null) }
    val pick = remember(selectedPeerId, state.workspacePeers, lastPeer, omitPeerId) {
        WorkspacePick.of(selectedPeerId, state.workspacePeers, lastPeer, omitPeerId)
    }
    val effectiveSelectedPeerId = pick.id
    // What the user switched off, per computer: a fresh announcement of the same one must not switch it on again.
    var mcpOff by remember(effectiveSelectedPeerId, visible) { mutableStateOf(emptySet<String>()) }
    var skillsOff by remember(effectiveSelectedPeerId, visible) { mutableStateOf(emptySet<String>()) }
    var folder by remember { mutableStateOf("") }
    var goal by remember { mutableStateOf("") }
    var notes by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var broadAsk by remember { mutableStateOf<BroadFolderAsk?>(null) }

    LaunchedEffect(omitPeerId) {
        if (omitPeerId != null) {
            if (selectedPeerId == omitPeerId) selectedPeerId = null
            if (lastPeer?.peerId == omitPeerId) lastPeer = null
        }
    }
    LaunchedEffect(pick) { if (pick.online) lastPeer = pick.peer }
    val activePeer = pick.peer
    val peerChoices = pick.choices(state.workspacePeers, omitPeerId)
    val isThisPc = activePeer?.peerId == localPeerId

    LaunchedEffect(visible) {
        if (visible) {
            name = ""
            goal = ""
            notes = ""
            error = null
            busy = false
            val st = shell.model.state.value
            val taken = st.projectsBoard?.projects?.map { it.tint }?.toSet().orEmpty()
            tint = ProjectTint.entries.firstOrNull { it !in taken } ?: ProjectTint.Indigo
            val nextAgent = defaultAgent(st)
            agent = nextAgent
            val localCfg = wsState.config
            selectedPeerId = WorkspacePick.initialPeerId(
                localEnabled = localCfg.enabled,
                localPeerId = localCfg.peerId,
                peers = st.workspacePeers,
                bridgeIsThisComputer = isBridgeThisComputer(st, nextAgent),
            )
            lastPeer = null
        }
    }

    LaunchedEffect(effectiveSelectedPeerId, visible) {
        if (!visible) return@LaunchedEffect
        val peer = activePeer ?: return@LaunchedEffect
        // With nothing to go by the field stays empty: which folder agents get on a desktop is the user's choice.
        val known = state.recentLocalFolders(peer.peerId) + peer.roots
        folder = (if (isThisPc) wsState.config.proposal(known) else known.firstOrNull()).orEmpty()
    }

    // On the bridge's computer each agent has a home and folders of its own.
    LaunchedEffect(effectiveSelectedPeerId, visible, agent) {
        if (!visible || effectiveSelectedPeerId != null) return@LaunchedEffect
        folder = state.recentFolders(agent).firstOrNull() ?: state.home(agent).orEmpty()
    }

    val canCreate = name.trim().isNotEmpty() && state.isReady(agent) && (effectiveSelectedPeerId == null || folder.trim().isNotEmpty()) && !busy && !pick.blocked

    fun create(agreed: Boolean = false) {
        val trimmedFolder = folder.trim()
        if (isThisPc && !agreed && wsState.config.needsConsent(trimmedFolder)) {
            broadAsk = BroadFolderAsk(trimmedFolder) { create(agreed = true) }
            return
        }
        val ws = pick.ref(trimmedFolder, mcpOff, skillsOff)
        if (isThisPc) shell.localWorkspace.rememberPickedRoot(trimmedFolder, agreed)
        busy = true
        error = null
        scope.launch {
            runCatching {
                shell.model.createProject(
                    name = name.trim(),
                    agent = agent,
                    cwd = trimmedFolder.ifEmpty { null },
                    workspace = ws,
                    tint = tint,
                    context = notes.trim().ifEmpty { null },
                    goal = goal.trim().ifEmpty { null },
                )
            }.onSuccess { made ->
                busy = false
                onCreated(made.id)
            }.onFailure { e ->
                busy = false
                error = desktopErrorText(e)
            }
        }
    }

    DesktopSheet(visible = visible, onDismiss = { if (!busy) onDismiss() }, maxWidth = 540.dp) {
        SheetHeader(stringResource(Res.string.proj_new), close = { if (!busy) onDismiss() })
        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 520.dp)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 4.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            error?.let { SheetBanner(it, Icons.Outlined.ErrorOutline, c.danger) }

            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(stringResource(Res.string.proj_form_name), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                FormField(name, { name = it }, stringResource(Res.string.proj_form_name_hint))
            }

            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(stringResource(Res.string.proj_form_color), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                Spacer(Modifier.weight(1f))
                TintRow(tint) { tint = it }
            }

            if (agents.isNotEmpty()) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(Res.string.proj_form_agent), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        agents.forEach { a ->
                            val ready = state.isReady(a.id)
                            val sel = a.id == agent
                            Box(
                                Modifier
                                    .weight(1f)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(if (sel) c.accent.copy(alpha = 0.14f) else c.bgSunken)
                                    .border(1.dp, if (sel) c.accent.copy(alpha = 0.55f) else c.hairline, RoundedCornerShape(8.dp))
                                    .clickable(enabled = ready) { agent = a.id }
                                    .padding(horizontal = 10.dp, vertical = 7.dp),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    a.label,
                                    style = DeskType.of(12f, if (sel) FontWeight.SemiBold else FontWeight.Medium),
                                    color = if (!ready) c.textTertiary else if (sel) c.accent else c.textPrimary,
                                    maxLines = 1,
                                )
                            }
                        }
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
                    onToggleSkill = { sk -> skillsOff = if (sk in skillsOff) skillsOff - sk else skillsOff + sk },
                    onOpenSettings = { shell.openSettings() },
                    bridgeIsThisComputer = bridgeIsThisComputer,
                )
                if (pick.blocked) SheetBanner(stringResource(Res.string.ws_peer_offline, activePeer?.name.orEmpty()), Icons.Outlined.ErrorOutline, c.attention)
            }

            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(Res.string.proj_form_folder), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                    Spacer(Modifier.weight(1f))
                    if (isThisPc) {
                        LeashButton(
                            stringResource(Res.string.ws_choose_folder),
                            { pickLocalDirectory(chooseFolderTitle, folder.ifBlank { null })?.let { folder = it } },
                            style = ButtonStyle.Plain,
                            size = ButtonSize.Small,
                        )
                    }
                }
                FormField(folder, { folder = it }, if (activePeer != null) "~/…" else state.home(agent).orEmpty(), mono = true)
                if (activePeer != null && !isThisPc && pick.online && !activePeer.permits(folder)) {
                    SheetBanner(stringResource(Res.string.ws_not_permitted, activePeer.name), Icons.Outlined.ErrorOutline, c.attention)
                }
                if (activePeer != null) {
                    Text(stringResource(Res.string.proj_local_footer, activePeer.name), style = DeskType.of(11f), color = c.textTertiary)
                }
            }

            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(stringResource(Res.string.proj_form_goal), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                FormField(goal, { goal = it }, stringResource(Res.string.proj_form_goal_hint), singleLine = false, minLines = 2, maxLines = 5)
            }

            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(stringResource(Res.string.proj_form_notes), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                FormField(notes, { notes = it }, stringResource(Res.string.proj_form_notes_hint), singleLine = false, minLines = 2, maxLines = 5)
            }
        }
        SheetFooter(leading = {}) {
            LeashButton(stringResource(Res.string.newsession_cancel), onDismiss, style = ButtonStyle.Plain, size = ButtonSize.Large, enabled = !busy)
            LeashButton(
                stringResource(Res.string.proj_form_create),
                { create() },
                style = ButtonStyle.Prominent,
                size = ButtonSize.Large,
                enabled = canCreate,
            )
        }
    }
    DesktopBroadFolderDialog(broadAsk.takeIf { visible }) { broadAsk = null }
}

@Composable
internal fun DesktopProjectSettingsSheet(
    project: Project?,
    onDismiss: () -> Unit,
) {
    val shell = LocalDesktopShell.current
    val state by shell.model.state.collectAsState()
    val wsState by shell.localWorkspace.state.collectAsState()
    val scope = rememberCoroutineScope()
    val c = Leash.colors
    val chooseFolderTitle = stringResource(Res.string.ws_choose_folder)

    var name by remember(project?.id) { mutableStateOf(project?.name.orEmpty()) }
    var tint by remember(project?.id) { mutableStateOf(project?.tint ?: ProjectTint.Indigo) }
    var folder by remember(project?.id) { mutableStateOf(project?.cwd.orEmpty()) }
    var wakes by remember(project?.id) { mutableStateOf(project?.wakes?.enabled ?: true) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var broadAsk by remember { mutableStateOf<BroadFolderAsk?>(null) }

    val p = project
    val changed = p != null && (name.trim() != p.name || tint != p.tint || folder.trim() != p.cwd || wakes != p.wakes.enabled)
    val isThisPc = p?.workspace?.peerId == wsState.config.peerId

    fun save(p: Project, agreed: Boolean = false) {
        val newFolder = folder.trim().takeIf { it != p.cwd }
        if (isThisPc && newFolder != null) {
            if (!agreed && wsState.config.needsConsent(newFolder)) {
                broadAsk = BroadFolderAsk(newFolder) { save(p, agreed = true) }
                return
            }
            shell.localWorkspace.rememberPickedRoot(newFolder, agreed)
        }
        busy = true
        error = null
        scope.launch {
            runCatching {
                shell.model.updateProject(
                    projectId = p.id,
                    name = name.trim().takeIf { it != p.name },
                    tint = tint.takeIf { it != p.tint },
                    cwd = newFolder,
                    wakes = wakes.takeIf { it != p.wakes.enabled },
                )
            }.onSuccess {
                busy = false
                onDismiss()
            }.onFailure { e ->
                busy = false
                error = desktopErrorText(e)
            }
        }
    }

    DesktopSheet(visible = p != null, onDismiss = { if (!busy) onDismiss() }, maxWidth = 480.dp) {
        if (p == null) return@DesktopSheet
        SheetHeader(stringResource(Res.string.proj_settings), close = { if (!busy) onDismiss() })
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            error?.let { SheetBanner(it, Icons.Outlined.ErrorOutline, c.danger) }
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(stringResource(Res.string.proj_form_name), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                FormField(name, { name = it }, stringResource(Res.string.proj_form_name_hint))
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(Res.string.proj_form_color), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                Spacer(Modifier.weight(1f))
                TintRow(tint) { tint = it }
            }
            val ws = p.workspace
            if (ws != null) {
                val online = state.workspacePeers.any { it.peerId == ws.peerId && it.online }
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(Res.string.ws_location_label), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                    Spacer(Modifier.weight(1f))
                    Box(Modifier.size(7.dp).background(if (online) c.success else c.attention, CircleShape))
                    Icon(Icons.Outlined.Computer, null, Modifier.size(14.dp), tint = c.accent)
                    Text(ws.peerName ?: ws.peerId, style = DeskType.of(12.5f, FontWeight.Medium), color = c.textPrimary)
                }
            }
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(Res.string.proj_form_folder), style = DeskType.of(12f, FontWeight.Medium), color = c.textSecondary)
                    Spacer(Modifier.weight(1f))
                    if (isThisPc) {
                        LeashButton(
                            stringResource(Res.string.ws_choose_folder),
                            { pickLocalDirectory(chooseFolderTitle, folder.ifBlank { null })?.let { folder = it } },
                            style = ButtonStyle.Plain,
                            size = ButtonSize.Small,
                        )
                    }
                }
                FormField(folder, { folder = it }, p.cwd, mono = true)
                val peer = ws?.let { w -> state.workspacePeers.firstOrNull { it.peerId == w.peerId && it.online } }
                if (peer != null && !isThisPc && !peer.permits(folder)) {
                    SheetBanner(stringResource(Res.string.ws_not_permitted, peer.name), Icons.Outlined.ErrorOutline, c.attention)
                }
                Text(stringResource(Res.string.proj_form_folder_footer), style = DeskType.of(11f), color = c.textTertiary)
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(Res.string.proj_form_wakes), style = DeskType.of(12.5f), color = c.textPrimary, modifier = Modifier.weight(1f))
                LeashSwitch(checked = wakes, onCheckedChange = { wakes = it })
            }
        }
        SheetFooter(leading = {}) {
            LeashButton(stringResource(Res.string.newsession_cancel), onDismiss, style = ButtonStyle.Plain, size = ButtonSize.Large, enabled = !busy)
            LeashButton(
                stringResource(Res.string.proj_form_save),
                { save(p) },
                style = ButtonStyle.Prominent,
                size = ButtonSize.Large,
                enabled = changed && name.trim().isNotEmpty() && !busy,
            )
        }
    }
    DesktopBroadFolderDialog(broadAsk.takeIf { p != null }) { broadAsk = null }
}

@Composable
private fun TintRow(selected: ProjectTint, onPick: (ProjectTint) -> Unit) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        ProjectTint.entries.forEach { t ->
            val col = projectTintColor(t)
            val isSel = t == selected
            Box(
                Modifier
                    .size(22.dp)
                    .clip(CircleShape)
                    .then(if (isSel) Modifier.border(2.dp, col, CircleShape).padding(3.dp) else Modifier)
                    .background(col, CircleShape)
                    .clickable { onPick(t) },
            )
        }
    }
}
