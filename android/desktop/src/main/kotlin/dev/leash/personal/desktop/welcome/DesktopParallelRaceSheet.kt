package dev.leash.personal.desktop.welcome

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.Clock
import dev.leash.personal.core.toProblem
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.newsession_cancel
import dev.leash.personal.desktop.res.race_all_finished
import dev.leash.personal.desktop.res.race_cannot_access
import dev.leash.personal.desktop.res.race_ended
import dev.leash.personal.desktop.res.race_many_selected
import dev.leash.personal.desktop.res.race_none_ready
import dev.leash.personal.desktop.res.race_one_selected
import dev.leash.personal.desktop.res.race_partial
import dev.leash.personal.desktop.res.race_prompt
import dev.leash.personal.desktop.res.race_prompt_placeholder
import dev.leash.personal.desktop.res.race_racers
import dev.leash.personal.desktop.res.race_racing
import dev.leash.personal.desktop.res.race_select_all
import dev.leash.personal.desktop.res.race_start
import dev.leash.personal.desktop.res.race_stop_all
import dev.leash.personal.desktop.res.race_subtitle
import dev.leash.personal.desktop.res.race_title
import dev.leash.personal.desktop.res.race_workspace
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.Keycap
import dev.leash.personal.desktop.ui.LiveEqualizer
import dev.leash.personal.desktop.ui.SheetBanner
import dev.leash.personal.desktop.ui.SheetCloseButton
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.SheetSectionLabel
import dev.leash.personal.desktop.ui.sheetSunken
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.MotionCurve
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.welcome.RaceBoard
import dev.leash.personal.ui.welcome.RaceFailure
import dev.leash.personal.ui.welcome.RaceLane
import dev.leash.personal.ui.welcome.RaceProgress
import dev.leash.personal.ui.welcome.WorkspaceMapper
import dev.leash.personal.ui.welcome.WorkspaceResolution
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/**
 * The Parallel Race sheet (ios MacParallelRaceSheet): setup (ready agents, a workspace with the Claude Code mapping, the
 * prompt, Ctrl+Enter) and the live race (lanes side by side with tok/s, elapsed time, rank badges, Adopt). [onAdopt] gets the
 * picked lane's session id.
 */
@Composable
fun DesktopParallelRaceSheet(visible: Boolean, initialPrompt: String, initialWorkspace: String?, onAdopt: (String) -> Unit, onDismiss: () -> Unit) {
    val shell = LocalDesktopShell.current
    var race by remember { mutableStateOf<RaceSetup?>(null) }
    LaunchedEffect(visible) { if (visible) race = RaceSetup(initialPrompt, initialWorkspace ?: "~") }
    var browsing by remember { mutableStateOf<String?>(null) }   // the agent whose computer is browsed
    val r = race
    val wide = r != null && r.racing
    DesktopSheet(visible, onDismiss, maxWidth = if (!wide) 620.dp else if ((r?.lanes?.size ?: 0) >= 3) 1060.dp else 840.dp) {
        if (r != null) RaceContent(r, onAdopt, onDismiss, onBrowse = { browsing = it })
    }
    val agent = browsing
    DesktopFolderBrowserSheet(
        visible = visible && agent != null && r != null,
        initialPath = if (agent != null && r != null) (WorkspaceMapper(shell.model.state.value).resolve(r.workspace, agent) as? WorkspaceResolution.Mapped)?.agentPath else null,
        agent = agent ?: "agy",
        onPick = { picked -> if (r != null && agent != null) r.workspace = WorkspaceMapper(shell.model.state.value).canonicalize(picked, agent).canonicalPath },
        onDismiss = { browsing = null },
    )
}

/** One race's state, from setup to the finish. */
private class RaceSetup(initialPrompt: String, initialWorkspace: String) {
    var prompt by mutableStateOf(initialPrompt)
    var workspace by mutableStateOf(initialWorkspace)
    var selected by mutableStateOf<List<String>?>(null)
    var racing by mutableStateOf(false)
    var lanes by mutableStateOf<List<RaceLane>>(emptyList())
}

@Composable
private fun RaceContent(r: RaceSetup, onAdopt: (String) -> Unit, onDismiss: () -> Unit, onBrowse: (String) -> Unit) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val state by model.state.collectAsState()
    val reduced = LocalReduceMotion.current
    val scope = rememberCoroutineScope()
    val mapper = WorkspaceMapper(state)
    val available = state.agents.ifEmpty { listOf(AgentInfo("agy", state.agentLabel("agy"), if (state.agentReady) "ready" else "offline", imageInput = state.imageInput)) }
    val readyIds = available.filter { state.isReady(it.id) }.map { it.id }
    // first sight: the canonical workspace and the first ready agents (again once agents come up, while none is picked)
    LaunchedEffect(readyIds) {
        if (!r.racing && r.selected.isNullOrEmpty()) {
            r.workspace = mapper.canonicalize(r.workspace).canonicalPath
            r.selected = RaceBoard.defaultSelection(readyIds).ifEmpty { null }
        }
    }
    val selected = r.selected.orEmpty()

    fun launchLane(agentId: String, workspace: String, prompt: String) = scope.launch {
        when (val res = WorkspaceMapper(model.state.value).resolve(workspace, agentId)) {
            is WorkspaceResolution.UnmountedInCC -> r.lanes = RaceBoard.fail(r.lanes, agentId, RaceFailure.Unmounted(res.display), Clock.now())
            is WorkspaceResolution.Mapped -> try {
                val sid = model.newSession(res.agentPath, agentId)
                val store = model.store(sid)
                r.lanes = RaceBoard.launched(r.lanes, agentId, sid, Clock.now())
                model.send(store, prompt)
            } catch (e: Exception) {
                r.lanes = RaceBoard.fail(r.lanes, agentId, RaceFailure.Failed(e.toProblem()), Clock.now())
            }
        }
    }
    fun startRace() {
        val text = r.prompt.trim()
        val st = model.state.value
        if (!RaceBoard.canStart(text, selected, st::isReady)) return
        r.lanes = RaceBoard.start(selected, st::isReady, st::agentLabel, Clock.now())
        r.racing = true
        val ws = r.workspace
        r.lanes.forEach { launchLane(it.agentId, ws, text) }
    }

    AnimatedContent(
        r.racing,
        transitionSpec = { fadeIn(MotionCurve.Layout.spec(reduced)) togetherWith fadeOut(MotionCurve.Layout.spec(reduced)) },
    ) { racing ->
        if (!racing) {
            Column(Modifier.onPreviewKeyEvent { e ->
                if (e.type == KeyEventType.KeyDown && e.isCtrlPressed && (e.key == Key.Enter || e.key == Key.NumPadEnter)) { startRace(); true } else false
            }) {
                SheetHeader(stringResource(Res.string.race_title), close = onDismiss, subtitle = stringResource(Res.string.race_subtitle))
                RaceSetupBody(r, available, readyIds, mapper, onBrowse)
                SheetFooter(leading = {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Keycap("Ctrl+Enter")
                        Text(
                            if (selected.size == 1) stringResource(Res.string.race_one_selected) else stringResource(Res.string.race_many_selected, selected.size),
                            style = DeskType.of(12f), color = Leash.colors.textSecondary,
                        )
                    }
                }) {
                    RaceCapsuleButton(stringResource(Res.string.newsession_cancel), prominent = false, enabled = true, onClick = onDismiss)
                    RaceStartButton(selected, RaceBoard.canStart(r.prompt, selected, state::isReady), ::startRace)
                }
            }
        } else {
            RacingBody(r, mapper, onAdopt, onDismiss)
        }
    }
}

@Composable
private fun RaceSetupBody(r: RaceSetup, available: List<AgentInfo>, readyIds: List<String>, mapper: WorkspaceMapper, onBrowse: (String) -> Unit) {
    val state by LocalDesktopShell.current.model.state.collectAsState()
    val c = Leash.colors
    val selected = r.selected.orEmpty()
    // the workspace is checked against the containerized Claude Code when it races
    val workspaceAgent = selected.firstOrNull { mapper.isContainerizedCC(it) } ?: selected.firstOrNull() ?: readyIds.firstOrNull() ?: "agy"
    var mappedNote: String? = null
    var unmountedNote: String? = null
    for (id in selected) {
        if (!mapper.isContainerizedCC(id)) continue
        when (val res = mapper.resolve(r.workspace, id)) {
            is WorkspaceResolution.Mapped -> mappedNote = res.containerDisplay
            is WorkspaceResolution.UnmountedInCC -> unmountedNote = stringResource(Res.string.race_cannot_access, state.agentLabel(id), res.display)
        }
        break
    }
    val ws = mapper.canonicalize(r.workspace)
    var showWorkspaces by remember { mutableStateOf(false) }
    val promptFocus = remember { FocusRequester() }
    var promptFocused by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { runCatching { promptFocus.requestFocus() } }

    Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 18.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                SheetSectionLabel(stringResource(Res.string.race_racers))
                Spacer(Modifier.weight(1f))
                if (RaceBoard.canSelectAllReady(selected, readyIds)) {
                    AccentLinkButton(stringResource(Res.string.race_select_all), null) { r.selected = RaceBoard.defaultSelection(readyIds) }
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                available.forEach { a ->
                    RaceAgentChip(a, state.isReady(a.id), a.id in selected, Modifier.weight(1f)) { r.selected = RaceBoard.toggle(selected, a.id, state.isReady(a.id)) }
                }
            }
            if (readyIds.isEmpty()) SheetBanner(stringResource(Res.string.race_none_ready), LeashIcons.agentExited, c.attention)
        }

        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SheetSectionLabel(stringResource(Res.string.race_workspace))
            Box {
                Row(
                    Modifier.fillMaxWidth()
                        .pressable(scale = PressScale.Row, onClickLabel = ws.canonicalPath) { showWorkspaces = !showWorkspaces }
                        .sheetSunken(10.dp, if (unmountedNote != null) c.attention.copy(alpha = 0.45f) else c.hairline)
                        .padding(horizontal = 12.dp, vertical = 9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(9.dp),
                ) {
                    Icon(if (ws.isGeneral) LeashIcons.general else LeashIcons.folder, null, Modifier.size(14.dp), tint = if (unmountedNote != null) c.attention else c.accent)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text(workspaceTitle(ws), style = DeskType.of(13f, FontWeight.Medium), color = c.textPrimary, maxLines = 1)
                        Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                            Text(ws.canonicalPath, style = DeskType.of(11f, mono = true), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis, modifier = Modifier.weight(1f, fill = false))
                            mappedNote?.let { Text("→ $it", style = DeskType.of(10.5f, mono = true), color = c.agentTint("claude"), maxLines = 1, overflow = TextOverflow.MiddleEllipsis) }
                        }
                    }
                    Icon(LeashIcons.unfoldMore, null, Modifier.size(12.dp), tint = c.textTertiary)
                }
                AnchoredPopover(showWorkspaces, { showWorkspaces = false }, yOffset = 56) {
                    WorkspacePopoverContent(
                        mapper, workspaceAgent, r.workspace, browseEnabled = state.isReady(workspaceAgent),
                        onPick = { r.workspace = it; showWorkspaces = false },
                        onBrowseRemote = { showWorkspaces = false; onBrowse(workspaceAgent) },
                    )
                }
            }
            unmountedNote?.let { SheetBanner(it, LeashIcons.warning, c.attention) }
        }

        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SheetSectionLabel(stringResource(Res.string.race_prompt))
            BasicTextField(
                value = r.prompt,
                onValueChange = { r.prompt = it },
                textStyle = DeskType.of(13.5f).copy(color = c.textPrimary),
                cursorBrush = SolidColor(c.accent),
                modifier = Modifier.fillMaxWidth().heightIn(min = 112.dp, max = 168.dp)
                    .sheetSunken(12.dp, if (promptFocused) c.accent.copy(alpha = 0.55f) else c.hairline)
                    .focusRequester(promptFocus).onFocusChanged { promptFocused = it.isFocused }
                    .padding(horizontal = 13.dp, vertical = 10.dp),
                decorationBox = { inner ->
                    Box {
                        if (r.prompt.isEmpty()) Text(stringResource(Res.string.race_prompt_placeholder), style = DeskType.of(13.5f), color = c.textTertiary)
                        inner()
                    }
                },
            )
        }
    }
}

@Composable
private fun RacingBody(r: RaceSetup, mapper: WorkspaceMapper, onAdopt: (String) -> Unit, onDismiss: () -> Unit) {
    val model = LocalDesktopShell.current.model
    val c = Leash.colors
    // the lanes' stores tell whether anything still works
    val versions = r.lanes.map { lane -> lane.sessionId?.let { model.existingStore(it) }?.version?.collectAsState()?.value }
    versions.size
    val anyRunning = r.lanes.any { RaceBoard.isLive(it, it.sessionId?.let(model::existingStore)) }
    val progress = RaceBoard.progress(r.lanes, anyRunning)
    val statusText = when (progress) {
        RaceProgress.Racing -> stringResource(Res.string.race_racing)
        RaceProgress.Ended -> stringResource(Res.string.race_ended)
        is RaceProgress.AllFinished -> stringResource(Res.string.race_all_finished, progress.total)
        is RaceProgress.Partial -> stringResource(Res.string.race_partial, progress.finished, progress.total)
    }
    val tone = if (anyRunning) c.running else c.success
    val ws = mapper.canonicalize(r.workspace)
    Column(Modifier.height(640.dp)) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 13.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            if (anyRunning) LiveEqualizer(c.running, 13.dp) else Icon(LeashIcons.trophy, null, Modifier.size(16.dp), tint = c.success)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(Res.string.race_title), style = DeskType.of(14.5f, FontWeight.SemiBold), color = c.textPrimary)
                    Text(statusText, style = DeskType.of(11.5f, FontWeight.SemiBold), color = tone, modifier = Modifier.background(tone.copy(alpha = 0.12f), CircleShape).padding(horizontal = 8.dp, vertical = 2.dp))
                }
                Text("${workspaceTitle(ws)} · ${r.prompt.trim()}", style = DeskType.of(11.5f), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (anyRunning) {
                Row(
                    Modifier.pressable(scale = PressScale.Compact) { r.lanes.forEach { l -> l.sessionId?.let(model::existingStore)?.takeIf { it.running }?.let(model::cancel) } }
                        .background(c.danger.copy(alpha = 0.12f), CircleShape).border(1.dp, c.danger.copy(alpha = 0.32f), CircleShape)
                        .height(28.dp).padding(horizontal = 11.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Icon(LeashIcons.stop, null, Modifier.size(11.dp), tint = c.danger)
                    Text(stringResource(Res.string.race_stop_all), style = DeskType.of(12f, FontWeight.SemiBold), color = c.danger)
                }
            }
            SheetCloseButton(onDismiss)
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.hairline))
        Row(Modifier.weight(1f).fillMaxWidth().padding(16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            r.lanes.forEach { lane ->
                RaceLaneColumn(
                    lane = lane,
                    store = lane.sessionId?.let(model::existingStore),
                    onFinish = { cancelled -> r.lanes = RaceBoard.finish(r.lanes, lane.id, cancelled, Clock.now()) },
                    onFail = { p -> r.lanes = RaceBoard.fail(r.lanes, lane.id, RaceFailure.Failed(p), Clock.now()) },
                    onAdopt = onAdopt,
                    modifier = Modifier.weight(1f).fillMaxHeight(),
                )
            }
        }
    }
}

/** The capsule buttons of the race footer (ios: Cancel on the raised surface). */
@Composable
private fun RaceCapsuleButton(text: String, prominent: Boolean, enabled: Boolean, onClick: () -> Unit) {
    val c = Leash.colors
    Text(
        text,
        style = DeskType.of(12.5f, FontWeight.Medium),
        color = if (prominent) Color.White else c.textPrimary,
        modifier = Modifier.pressable(enabled, PressScale.Compact, onClickLabel = text, onClick = onClick)
            .background(c.bgRaised, CircleShape).border(1.dp, c.hairline, CircleShape)
            .padding(horizontal = 14.dp, vertical = 8.dp),
    )
}

/** Start Race: the racers' colours across the capsule, faded until it can start. */
@Composable
private fun RaceStartButton(selected: List<String>, enabled: Boolean, onClick: () -> Unit) {
    val c = Leash.colors
    val colors = selected.map { c.agentTint(it) }.ifEmpty { listOf(c.agentTint("agy")) }
    val brush = if (colors.size >= 2) Brush.horizontalGradient(colors) else Brush.horizontalGradient(listOf(colors[0], colors[0].copy(alpha = 0.8f)))
    val text = stringResource(Res.string.race_start)
    Row(
        Modifier.pressable(enabled, PressScale.Compact, onClickLabel = text, onClick = onClick)
            .background(brush, CircleShape, alpha = if (enabled) 1f else 0.35f)
            .height(34.dp).padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(LeashIcons.raceFlag, null, Modifier.size(12.dp), tint = Color.White)
        Text(text, style = DeskType.of(13f, FontWeight.SemiBold), color = Color.White)
    }
}
