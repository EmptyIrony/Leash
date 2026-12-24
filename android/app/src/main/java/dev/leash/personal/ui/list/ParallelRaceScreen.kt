package dev.leash.personal.ui.list

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.Clock
import dev.leash.personal.core.Haptic
import dev.leash.personal.ui.components.errorWords
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.MotionCurve
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.SpaceBackground
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.components.BackButton
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashDialog
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.TextArea
import dev.leash.personal.ui.res.back
import kotlinx.coroutines.launch
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.status_offline
import org.jetbrains.compose.resources.stringResource

internal class RaceLane(
    val agentId: String,
    val label: String,
) {
    var sessionId by mutableStateOf<String?>(null)
    var store by mutableStateOf<ChatStore?>(null)
    var error by mutableStateOf<String?>(null)
    var finishedAtMs by mutableStateOf<Long?>(null)
    var rank by mutableStateOf<Int?>(null)
    var startedAtMs by mutableStateOf(Clock.now())
}

/**
 * Multi-Brain Parallel Race Arena mirroring iOS `IOSParallelRaceSheet.swift` + `IOSParallelRaceLanes.swift`:
 * Stage 1 (Setup): Pick up to 3 agents, workspace, and prompt; launch all simultaneously.
 * Stage 2 (Live Arena): Always-mounted scoreboard strip, swipeable lane pager with Living Horizon & live telemetry, Adopt Winner.
 */
@Composable
fun ParallelRaceScreen(
    model: AppModel,
    onClose: () -> Unit,
    onAdoptChat: (String) -> Unit,
) {
    val words = errorWords()
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val context = LocalContext.current
    val reduced = LocalReduceMotion.current
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()

    val readyAgents = remember(state.agents) { state.agents.take(3) }
    var selectedIds by remember(readyAgents) {
        mutableStateOf(readyAgents.filter { it.isReady }.map { it.id }.take(3).toSet())
    }
    val recentFolders = remember(state.sessions, state.agents) {
        val seen = linkedSetOf<String>()
        for (s in state.sessions) {
            if (s.cwd.isNotEmpty() && !s.isTaskWorktree) {
                val short = state.shortPath(s.cwd, s.agent).trim()
                if (short.isNotEmpty() && short != "~") seen += short
            }
        }
        seen.take(12)
    }
    var workspace by remember { mutableStateOf<String?>(null) } // null = Home (~)
    var prompt by remember { mutableStateOf("") }
    var racing by remember { mutableStateOf(false) }
    val lanes = remember { mutableStateListOf<RaceLane>() }
    var finishCounter by remember { mutableIntStateOf(0) }
    var confirmClose by remember { mutableStateOf(false) }
    var adoptedSessionId by remember { mutableStateOf<String?>(null) }

    // Detach non-adopted lanes directly when leaving the arena (never mutate watchers / visibleSessionId)
    DisposableEffect(Unit) {
        onDispose {
            for (lane in lanes) {
                val st = lane.store ?: continue
                if (st.sessionId != adoptedSessionId) {
                    model.detach(st)
                }
            }
        }
    }

    fun resolveLaneCwd(agentId: String): Pair<String?, String?> {
        val targetHome = (state.home(agentId) ?: state.bridgeHome)?.trim()?.trimEnd('/')
        val isContainer = targetHome == "/config"
        val shortPath = workspace?.trim()?.takeIf { it.isNotEmpty() && it != "~" }
            ?: return (targetHome ?: "~") to null
        if (shortPath.startsWith("~/")) {
            val rel = shortPath.removePrefix("~/")
            if (isContainer) {
                val mounted = rel == "workspace" || rel.startsWith("workspace/") || rel == "Downloads" || rel.startsWith("Downloads/")
                if (!mounted) return null to context.getString(R.string.race_folder_not_mounted, shortPath, state.agentLabel(agentId))
            }
            return (if (!targetHome.isNullOrEmpty()) "$targetHome/$rel" else shortPath) to null
        }
        return if (isContainer) {
            null to context.getString(R.string.race_folder_not_mounted, shortPath, state.agentLabel(agentId))
        } else {
            shortPath to null
        }
    }

    fun startRace() {
        val text = prompt.trim()
        val chosen = readyAgents.filter { it.id in selectedIds && it.isReady }
        if (text.isEmpty() || chosen.size < 2) return
        lanes.clear()
        finishCounter = 0
        chosen.forEach { a -> lanes += RaceLane(a.id, a.label) }
        racing = true
        haptics.touch(Haptic.Medium)

        lanes.forEach { lane ->
            scope.launch {
                val (cwd, err) = resolveLaneCwd(lane.agentId)
                if (cwd == null) {
                    lane.error = err ?: "Folder not available"
                    return@launch
                }
                try {
                    val sid = model.newSession(cwd, lane.agentId)
                    val st = model.store(sid)
                    if (!st.attached) model.attach(st)
                    lane.sessionId = sid
                    lane.store = st
                    lane.startedAtMs = Clock.now()
                    model.send(st, text)
                } catch (e: Exception) {
                    lane.error = words.errorText(e)
                }
            }
        }
    }

    fun stopAll() {
        lanes.forEach { l -> l.store?.let { if (it.running) model.cancel(it) } }
        haptics.touch(Haptic.Heavy)
    }

    val anyActive = racing && lanes.any { l -> l.error == null && l.finishedAtMs == null && (l.store == null || l.store?.running == true) }
    BackHandler(enabled = anyActive) { confirmClose = true }

    val leadAgentId = readyAgents.firstOrNull { it.id in selectedIds && it.isReady }?.id ?: readyAgents.firstOrNull()?.id ?: "agy"
    val leadTint = c.agentTint(leadAgentId)

    Box(Modifier.fillMaxSize()) {
        SpaceBackground()
        Box(
            Modifier
                .fillMaxSize()
                .drawBehind {
                    drawRect(
                        Brush.radialGradient(
                            colors = listOf(leadTint.copy(alpha = if (c.dark) 0.14f else 0.08f), Color.Transparent),
                            center = Offset(size.width * 0.5f, 0f),
                            radius = size.width * 0.95f,
                        ),
                    )
                },
        )
        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            // Top bar
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                BackButton(stringResource(Res.string.back), onClick = {
                    if (anyActive) confirmClose = true else onClose()
                })
                Column(Modifier.weight(1f)) {
                    Text(
                        stringResource(if (racing) R.string.parallel_race else R.string.race_new_title),
                        style = Leash.type.headline,
                        color = c.textPrimary,
                        maxLines = 1,
                    )
                    if (racing) {
                        val doneCount = lanes.count { it.finishedAtMs != null }
                        val statusStr = when {
                            doneCount == 0 -> stringResource(R.string.race_status_racing)
                            doneCount < lanes.size -> stringResource(R.string.race_status_partial, doneCount, lanes.size)
                            else -> stringResource(R.string.race_status_all_done, lanes.size)
                        }
                        Text(statusStr, style = Leash.type.caption, color = if (doneCount == lanes.size && lanes.isNotEmpty()) c.success else c.textSecondary)
                    }
                }
                if (racing && anyActive) {
                    LeashButton(stringResource(R.string.race_stop_all), ::stopAll, style = ButtonStyle.Destructive, size = ButtonSize.Small)
                }
            }

            AnimatedContent(
                targetState = racing,
                modifier = Modifier.weight(1f),
                transitionSpec = {
                    val f = MotionCurve.Layout.spec<Float>(reduced, 0.001f)
                    if (reduced) fadeIn(f) togetherWith fadeOut(f)
                    else (scaleIn(f, initialScale = 0.96f) + fadeIn(f)) togetherWith (scaleOut(f, targetScale = 0.96f) + fadeOut(f))
                },
                label = "raceStage",
            ) { isRacing ->
                if (!isRacing) {
                    RaceSetupContent(
                        agents = readyAgents,
                        selectedIds = selectedIds,
                        onToggleAgent = { id ->
                            haptics.touch(Haptic.Selection)
                            selectedIds = if (id in selectedIds) selectedIds - id else (selectedIds + id).take(3).toSet()
                        },
                        onSelectAll = {
                            haptics.touch(Haptic.Selection)
                            selectedIds = readyAgents.filter { it.isReady }.map { it.id }.take(3).toSet()
                        },
                        workspace = workspace,
                        shortWorkspace = workspace ?: stringResource(R.string.race_home),
                        recentFolders = recentFolders,
                        shortPath = { it },
                        onSelectWorkspace = { workspace = it },
                        prompt = prompt,
                        onPromptChange = { prompt = it },
                        onStart = ::startRace,
                        modifier = Modifier.fillMaxSize(),
                    )
                } else {
                    RaceArenaContent(
                        lanes = lanes,
                        promptSummary = prompt.trim(),
                        workspaceLabel = workspace ?: stringResource(R.string.race_home),
                        onLaneFinished = { lane ->
                            if (lane.finishedAtMs == null) {
                                lane.finishedAtMs = Clock.now()
                                finishCounter++
                                lane.rank = finishCounter
                                if (finishCounter == 1) {
                                    haptics.touch(Haptic.Success)
                                }
                            }
                        },
                        onAdopt = { lane ->
                            val sid = lane.sessionId ?: return@RaceArenaContent
                            adoptedSessionId = sid
                            haptics.touch(Haptic.Medium)
                            onAdoptChat(sid)
                        },
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }

        if (confirmClose) {
            LeashDialog(
                onDismiss = { confirmClose = false; onClose() },
                title = stringResource(R.string.race_close_title),
                message = stringResource(R.string.race_close_message),
                confirmLabel = stringResource(R.string.race_stop_and_close),
                onConfirm = { confirmClose = false; stopAll(); onClose() },
                dismissLabel = stringResource(R.string.race_keep_running),
                destructive = true,
            )
        }
    }
}

@Composable
private fun RaceSetupContent(
    agents: List<AgentInfo>,
    selectedIds: Set<String>,
    onToggleAgent: (String) -> Unit,
    onSelectAll: () -> Unit,
    workspace: String?,
    shortWorkspace: String,
    recentFolders: List<String>,
    shortPath: (String) -> String,
    onSelectWorkspace: (String?) -> Unit,
    prompt: String,
    onPromptChange: (String) -> Unit,
    onStart: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    var wsMenu by remember { mutableStateOf(false) }
    val selectedReady = agents.filter { it.id in selectedIds && it.isReady }
    val canStart = selectedReady.size >= 2 && prompt.isNotBlank()

    Column(modifier.fillMaxWidth().navigationBarsPadding()) {
        Column(
            Modifier
                .weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            // Racers header
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.race_racers_header), style = Leash.type.subheadline.semibold(), color = c.textSecondary, modifier = Modifier.weight(1f))
                    Text(
                        stringResource(R.string.race_select_all),
                        style = Leash.type.footnote.semibold(),
                        color = c.accent,
                        modifier = Modifier.pressable(scale = PressScale.Text, onClick = onSelectAll).padding(horizontal = 4.dp, vertical = 2.dp),
                    )
                }
                agents.forEach { a ->
                    val on = a.id in selectedIds && a.isReady
                    val tint = c.agentTint(a.id)
                    val scale by animateFloatAsState(if (on) 1f else 0.985f, Motion.jellyPill(), label = "pillScale")
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .scale(scale)
                            .pressable(enabled = a.isReady, scale = PressScale.Row) { onToggleAgent(a.id) }
                            .clip(LeashShapes.row)
                            .background(if (on) tint.copy(alpha = 0.15f) else c.bgRaised)
                            .border(if (on) 1.5.dp else 1.dp, if (on) tint.copy(alpha = 0.62f) else c.hairline, LeashShapes.row)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        AgentIcon(a.id, 18.dp)
                        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                            Text(a.label, style = Leash.type.body.medium(), color = c.textPrimary)
                            Text(
                                if (!a.isReady) stringResource(Res.string.status_offline)
                                else stringResource(if (on) R.string.race_agent_racing else R.string.race_agent_ready),
                                style = Leash.type.caption,
                                color = if (on) tint else c.textSecondary,
                            )
                        }
                        Icon(
                            if (on) LeashIcons.doneFilled else LeashIcons.radioOff,
                            contentDescription = null,
                            tint = if (on) tint else c.textTertiary,
                            modifier = Modifier.size(20.dp),
                        )
                    }
                }
            }

            // Workspace picker
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(stringResource(R.string.race_workspace), style = Leash.type.subheadline.semibold(), color = c.textSecondary)
                Box {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .pressable(scale = PressScale.Row) { wsMenu = true }
                            .clip(LeashShapes.row)
                            .background(c.bgRaised)
                            .border(1.dp, c.hairline, LeashShapes.row)
                            .padding(horizontal = 12.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(LeashIcons.folder, null, Modifier.size(18.dp), tint = c.accent)
                        Text(shortWorkspace, style = Leash.type.subheadline, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.StartEllipsis, modifier = Modifier.weight(1f))
                        Icon(LeashIcons.chevronDown, null, Modifier.size(16.dp), tint = c.textTertiary)
                    }
                    LeashMenu(wsMenu, { wsMenu = false }) {
                        LeashMenuItem(stringResource(R.string.race_home), { wsMenu = false; onSelectWorkspace(null) }, checkable = true, checked = workspace == null)
                        recentFolders.forEach { folder ->
                            LeashMenuItem(shortPath(folder), { wsMenu = false; onSelectWorkspace(folder) }, checkable = true, checked = workspace == folder)
                        }
                    }
                }
            }

            // Prompt
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(stringResource(R.string.race_prompt), style = Leash.type.subheadline.semibold(), color = c.textSecondary)
                TextArea(
                    value = prompt,
                    onValueChange = onPromptChange,
                    placeholder = stringResource(R.string.race_prompt_placeholder),
                    maxLines = 8,
                )
            }
        }

        // Bottom Launch CTA with multi-agent gradient
        val gradColors = selectedReady.map { c.agentTint(it.id) }.let { list ->
            when {
                list.size >= 2 -> list
                list.size == 1 -> listOf(list[0], c.accent)
                else -> listOf(c.hairline, c.hairline)
            }
        }
        Box(
            Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 12.dp)
                .pressable(enabled = canStart, scale = PressScale.Compact, onClick = onStart)
                .heightIn(min = 50.dp)
                .clip(LeashShapes.capsule)
                .background(if (canStart) Brush.horizontalGradient(gradColors) else Brush.horizontalGradient(listOf(c.hairline, c.hairline)))
                .padding(horizontal = 20.dp),
            contentAlignment = Alignment.Center,
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(LeashIcons.raceFlag, null, Modifier.size(18.dp), tint = if (canStart) Color.White else c.textTertiary)
                Text(
                    stringResource(R.string.race_start_cta, selectedReady.size),
                    style = Leash.type.body.semibold(),
                    color = if (canStart) Color.White else c.textTertiary,
                )
                if (canStart) {
                    Text(
                        stringResource(R.string.race_brains_pill, selectedReady.size),
                        style = Leash.type.caption.semibold(),
                        color = Color.White,
                        modifier = Modifier
                            .clip(LeashShapes.capsule)
                            .background(Color.White.copy(alpha = 0.22f))
                            .padding(horizontal = 8.dp, vertical = 3.dp),
                    )
                }
            }
        }
    }
}
