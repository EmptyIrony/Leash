package dev.leash.personal.ui.team

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.History
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.Clock
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.ThoughtTranslator
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.text.liveText
import dev.leash.personal.text.res
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.bold
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.rememberLivePhase
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.shimmer
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.GroupRow
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.LoadingState
import dev.leash.personal.ui.design.components.TextArea
import kotlinx.coroutines.delay
import dev.leash.personal.text.errorText

/** Extracts the current live step line from a running [ChatStore]. */
@Composable
internal fun rememberLiveStepLine(store: ChatStore?): String? {
    val version = store?.version?.collectAsStateWithLifecycle()?.value ?: 0L
    val resources = res()
    return remember(store, version) {
        if (store == null || !store.running) return@remember null
        for (item in store.displayItems().asReversed()) {
            when (item) {
                is DisplayItem.Segment -> item.segment.liveLine?.let { return@remember resources.liveText(it) }
                is DisplayItem.Activity -> if (item.group.live) return@remember resources.liveText(item.group.liveAction)
                is DisplayItem.Answer -> {
                    val line = item.item.text.lineSequence().lastOrNull { it.isNotBlank() }?.trim()
                    if (!line.isNullOrEmpty()) return@remember line
                }
                is DisplayItem.Thought -> {
                    val src = item.item.displayedThoughtText(ThoughtTranslator.shared.state.value.enabled)
                    val line = src.lineSequence().lastOrNull { it.isNotBlank() }?.trim()
                    if (!line.isNullOrEmpty()) return@remember line
                }
                is DisplayItem.User -> return@remember null
                else -> continue
            }
        }
        null
    }
}

/** Watches & attaches a holder's session while visible on screen. */
@Composable
internal fun FollowLiveSession(model: AppModel, team: TeamController, sessionId: String?, agent: String) {
    val state by model.state.collectAsStateWithLifecycle()
    val sample = team.isSample(state)
    DisposableEffect(sessionId, sample) {
        if (sessionId == null || sample) return@DisposableEffect onDispose {}
        val store = model.store(sessionId)
        if (!store.attached && store.entries.isEmpty() && state.sessions.none { it.id == sessionId }) {
            store.agent = agent
        }
        model.watch(store)
        onDispose { model.unwatch(store) }
    }
    LaunchedEffect(sessionId, sample) {
        if (sessionId == null || sample) return@LaunchedEffect
        val store = model.store(sessionId)
        if (!store.attached) model.attach(store)
    }
}

/** Ticking wall-clock timestamp while [active] is true. */
@Composable
internal fun rememberNowTick(active: Boolean = true, periodMs: Long = 1_000L): Long {
    var now by remember { mutableLongStateOf(Clock.now()) }
    LaunchedEffect(active, periodMs) {
        if (!active) return@LaunchedEffect
        while (true) {
            now = Clock.now()
            delay(periodMs)
        }
    }
    return now
}

/** Live running status line inside a thread card. */
@Composable
internal fun TeamCardLiveLine(
    model: AppModel,
    team: TeamController,
    sessionId: String?,
    agent: String,
    fallback: String,
    modifier: Modifier = Modifier,
) {
    FollowLiveSession(model, team, sessionId, agent)
    val c = Leash.colors
    val store = sessionId?.let { model.existingStore(it) }
    val live = rememberLiveStepLine(store)
    val started = sessionId?.let { model.turnStarts[it] } ?: store?.turnStartedAtMs
    val now = rememberNowTick(started != null, 1_000L)
    val phase = rememberLivePhase(true)
    Row(
        modifier
            .fillMaxWidth()
            .clip(LeashShapes.inset)
            .background(c.codeBg)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text("❯", style = Leash.type.mono.bold(), color = c.agentTint(agent))
        Text(
            live ?: fallback,
            style = Leash.type.mono,
            color = c.codeInk,
            maxLines = 1,
            overflow = TextOverflow.MiddleEllipsis,
            modifier = Modifier.weight(1f).shimmer(true, phase),
        )
        if (started != null) {
            Text(TeamStrings.elapsedTimer(started, now), style = Leash.type.monoSmall.tabular(), color = c.textTertiary)
        } else {
            Spinner(size = 12.dp, color = c.agentTint(agent))
        }
    }
}

/** Horizontal selectable agent pods (used by New Thread, Schedule, and Hand Over sheets). */
@Composable
internal fun TeamAgentPods(
    members: List<TeamMember>,
    board: TeamBoard,
    team: TeamController,
    state: AppState,
    selected: String,
    onSelect: (String) -> Unit,
    usual: String? = null,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    Row(
        modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        for (m in members) {
            val isSel = selected == m.id
            val presence = board.presence(m.id)
            val role = team.role(m, state)
            Column(
                Modifier
                    .widthIn(min = 128.dp)
                    .heightIn(min = 56.dp)
                    .pressable { haptics.touch(Haptic.Selection); onSelect(m.id) }
                    .clip(LeashShapes.row)
                    .background(if (isSel) c.accent.copy(alpha = 0.10f) else c.bgSunken)
                    .border(if (isSel) 1.5.dp else 1.dp, if (isSel) c.accent.copy(alpha = 0.75f) else c.hairline, LeashShapes.row)
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    AgentIcon(m.id, size = 18.dp)
                    Text(m.name, style = Leash.type.subheadline.semibold(), color = c.textPrimary, maxLines = 1)
                    if (m.isRemote) Icon(LeashIcons.server, null, Modifier.size(12.dp), tint = c.textTertiary)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(6.dp).clip(CircleShape).background(TeamPresenceStyle.tint(presence)))
                    Text(TeamPresenceStyle.label(presence), style = Leash.type.caption, color = c.textSecondary, maxLines = 1)
                    if (usual == m.id) Text("· ${TeamStrings.usual}", style = Leash.type.caption, color = c.accent, maxLines = 1)
                }
                if (role.isNotEmpty()) {
                    Text(role, style = Leash.type.caption2, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}

/** Editable folder path + Recent Folders menu + Browse button inside forms. */
@Composable
internal fun TeamFolderField(
    state: AppState,
    isSample: Boolean,
    agent: String,
    folder: String,
    onFolderChange: (String) -> Unit,
    placeholder: String = TeamStrings.folder,
    onBrowse: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val recents = remember(state.sessions, agent) { state.recentFolders(agent) }
    var recentsOpen by remember { mutableStateOf(false) }
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        TextArea(value = folder, onValueChange = onFolderChange, placeholder = placeholder, singleLine = true)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            if (recents.isNotEmpty()) {
                Box {
                    LeashButton(TeamStrings.recentFolders, { recentsOpen = true }, style = ButtonStyle.Tinted, size = ButtonSize.Small, icon = Icons.Rounded.History)
                    LeashMenu(recentsOpen, { recentsOpen = false }) {
                        recents.forEach { f ->
                            LeashMenuItem(state.shortPath(f, agent), { recentsOpen = false; onFolderChange(f) }, icon = LeashIcons.folder)
                        }
                    }
                }
            }
            LeashButton(
                TeamStrings.browse,
                onBrowse,
                style = ButtonStyle.Tinted,
                size = ButtonSize.Small,
                icon = LeashIcons.folder,
                enabled = state.isConnected && !isSample,
            )
        }
    }
}

/** Inline form error row. */
@Composable
internal fun TeamFormError(message: String, modifier: Modifier = Modifier) {
    val c = Leash.colors
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top) {
        Icon(LeashIcons.warning, null, Modifier.padding(top = 1.dp).size(16.dp), tint = c.danger)
        Text(message, style = Leash.type.footnote, color = c.danger, modifier = Modifier.weight(1f))
    }
}

/** In-sheet remote folder browser using `model.browse(path, agent)`. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun TeamFolderBrowserSheet(
    model: AppModel,
    agent: String,
    onPick: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val words = res()
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    var path by remember { mutableStateOf<String?>(null) }
    var result by remember { mutableStateOf<BrowseResult?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(path, agent) {
        error = null
        result = null
        try {
            result = model.browse(path, agent)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            error = words.errorText(e)
        }
    }
    LeashSheet(
        onDismiss = onDismiss,
        title = result?.path?.trimEnd('/')?.substringAfterLast('/')?.ifEmpty { "/" } ?: state.agentLabel(agent),
        doneLabel = TeamStrings.cancel,
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            val r = result
            if (r != null) {
                Text(state.shortPath(r.path, agent), style = Leash.type.footnote, color = c.textSecondary, modifier = Modifier.padding(horizontal = 20.dp))
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (r.parent != null) {
                        LeashButton("..", { path = r.parent }, style = ButtonStyle.Tinted, size = ButtonSize.Regular, icon = LeashIcons.back)
                    }
                    LeashButton(TeamStrings.useThisFolder, { onPick(r.path) }, Modifier.weight(1f), icon = LeashIcons.doneFilled)
                }
                LazyColumn(Modifier.fillMaxWidth().height(340.dp), contentPadding = PaddingValues(vertical = 8.dp)) {
                    itemsIndexed(r.dirs, key = { _, d -> d }) { i, d ->
                        GroupRow(
                            Modifier.padding(horizontal = 16.dp).clip(LeashShapes.row).background(c.bgRaised),
                            last = i == r.dirs.lastIndex,
                            onClick = { path = r.path.trimEnd('/') + "/" + d },
                        ) {
                            Icon(LeashIcons.folder, null, Modifier.size(20.dp), tint = c.accent)
                            Text(d, style = Leash.type.body, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                            Icon(LeashIcons.chevronRight, null, Modifier.size(16.dp), tint = c.textTertiary)
                        }
                    }
                }
            } else if (error != null) {
                Box(Modifier.padding(16.dp)) { TeamFormError(error.orEmpty()) }
            } else {
                LoadingState(TeamStrings.connecting)
            }
        }
    }
}
