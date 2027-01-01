package dev.leash.personal.desktop.inspector

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.automirrored.outlined.ViewSidebar
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CallToAction
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.TurnStats
import dev.leash.personal.core.latestTurnStats
import dev.leash.personal.desktop.app.InspectorPlacement
import dev.leash.personal.desktop.app.InspectorTab
import dev.leash.personal.desktop.app.InspectorTarget
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.rememberFileOpener
import dev.leash.personal.desktop.chat.secondaryClick
import dev.leash.personal.desktop.res.chatd_commit_message
import dev.leash.personal.desktop.res.insp_back_to_list
import dev.leash.personal.desktop.res.insp_browse_files
import dev.leash.personal.desktop.res.insp_close
import dev.leash.personal.desktop.res.insp_dock_help_bottom
import dev.leash.personal.desktop.res.insp_dock_help_trailing
import dev.leash.personal.desktop.res.insp_metric_duration
import dev.leash.personal.desktop.res.insp_metric_output
import dev.leash.personal.desktop.res.insp_metric_speed
import dev.leash.personal.desktop.res.insp_metric_ttft
import dev.leash.personal.desktop.res.insp_no_changes
import dev.leash.personal.desktop.res.insp_no_changes_desc
import dev.leash.personal.desktop.res.insp_placement_auto
import dev.leash.personal.desktop.res.insp_placement_bottom
import dev.leash.personal.desktop.res.insp_placement_trailing
import dev.leash.personal.desktop.res.insp_plan
import dev.leash.personal.desktop.res.insp_tab_changes
import dev.leash.personal.desktop.res.insp_tab_files
import dev.leash.personal.desktop.res.insp_tab_split
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.sheetRaised
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.ui.chat.ChangesList
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.chat.PlanCard
import dev.leash.personal.ui.chat.SubagentsTray
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.components.Transcript
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.pressable
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource

/**
 * The workspace panel (ios MacInspectorPanel): Changes, Files and Split tabs in a capsule, the dock button (click moves the
 * panel between bottom and side, right-click picks Auto / Stacked / Side by Side) and close.
 */
@Composable
fun DesktopInspectorPanel(sessionId: String, modifier: Modifier = Modifier) {
    val nav = LocalDesktopShell.current.navigation
    Column(modifier.background(Desk.colors.sunkenBg)) {
        Row(
            Modifier.fillMaxWidth().height(40.dp).padding(horizontal = 10.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            TabCapsule(nav.inspectorTab) { nav.inspectorTab = it }
            Spacer(Modifier.weight(1f))
            DockButton()
            ToolbarIconButton(LeashIcons.close, stringResource(Res.string.insp_close)) { nav.showInspector = false }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(Desk.colors.hairline))
        Box(Modifier.weight(1f).fillMaxWidth()) {
            when (nav.inspectorTab) {
                InspectorTab.Changes -> {
                    // the changes of Split View's second conversation are shown, and committed, in that one
                    val from = (nav.inspectorTarget as? InspectorTarget.Changes)?.sessionId ?: sessionId
                    key(from) { InspectorChanges(from, primary = from == sessionId) }
                }
                InspectorTab.Files -> InspectorFiles(sessionId)
                InspectorTab.Split -> InspectorSplit(sessionId)
            }
        }
    }
}

@Composable
private fun TabCapsule(tab: InspectorTab, onPick: (InspectorTab) -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(100.dp)
    Row(Modifier.background(c.bgSunken, shape).border(1.dp, Desk.colors.hairline, shape).padding(2.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
        InspectorTab.entries.forEach { t ->
            val on = t == tab
            val label = stringResource(when (t) { InspectorTab.Changes -> Res.string.insp_tab_changes; InspectorTab.Files -> Res.string.insp_tab_files; InspectorTab.Split -> Res.string.insp_tab_split })
            Text(
                label,
                Modifier.background(if (on) Desk.colors.cardBg else c.bgSunken.copy(alpha = 0f), shape)
                    .then(if (on) Modifier.border(1.dp, Desk.colors.cardBorder, shape) else Modifier)
                    .pressable { onPick(t) }.padding(horizontal = 11.dp, vertical = 3.dp),
                style = DeskType.of(12f, if (on) FontWeight.SemiBold else FontWeight.Medium), color = if (on) c.textPrimary else c.textSecondary,
            )
        }
    }
}

@Composable
private fun DockButton() {
    val nav = LocalDesktopShell.current.navigation
    var menu by remember { mutableStateOf(false) }
    val bottom = nav.effectiveInspectorPlacement == InspectorPlacement.Bottom
    Box(Modifier.secondaryClick { menu = true }) {
        ToolbarIconButton(
            if (bottom) Icons.AutoMirrored.Outlined.ViewSidebar else Icons.Outlined.CallToAction,
            stringResource(if (bottom) Res.string.insp_dock_help_bottom else Res.string.insp_dock_help_trailing),
        ) { nav.toggleInspectorDockPosition() }
        LeashMenu(menu, { menu = false }) {
            InspectorPlacement.entries.forEach { p ->
                LeashMenuItem(
                    stringResource(when (p) { InspectorPlacement.Auto -> Res.string.insp_placement_auto; InspectorPlacement.Bottom -> Res.string.insp_placement_bottom; InspectorPlacement.Trailing -> Res.string.insp_placement_trailing }),
                    { menu = false; nav.inspectorPlacement = p },
                    checkable = true, checked = nav.inspectorPlacement == p,
                )
            }
        }
    }
}

// MARK: changes

/**
 * This turn at a glance (ios MacInspectorChangesTab): the numbers, the changed files with Commit and the diff, the plan, the
 * running subagents. All of it is [sessionId]'s, the selected conversation or ([primary] false) the second in Split View.
 */
@Composable
private fun InspectorChanges(sessionId: String, primary: Boolean) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val nav = shell.navigation
    val store = remember(sessionId) { model.store(sessionId) }
    val state by model.state.collectAsState()
    val version by store.version.collectAsState()
    val c = Leash.colors
    // the Changes tab took the place of the second conversation's pane, which kept it attached
    if (!primary) {
        LaunchedEffect(store) { if (!store.attached) model.attach(store) }
        DisposableEffect(store) {
            model.watch(store)
            onDispose { model.unwatch(store) }
        }
    }
    val items = remember(store, version, state.sessions) { store.displayItems() }
    val target = (nav.inspectorTarget as? InspectorTarget.Changes)?.changes
    val latest = target ?: items.lastOrNull { it is DisplayItem.Changes }?.let { (it as DisplayItem.Changes).changes }
    val plan = items.lastOrNull { it is DisplayItem.PlanDoc }?.let { (it as DisplayItem.PlanDoc).plan }
    val subagents = store.runningSubagents
    val stats = store.latestTurnStats
    val cwd = store.cwd
    val pending = state.pendingFor(sessionId)
    val commitEnabled = state.isReady(store.agent) && store.attached && !store.running && pending.isEmpty()
    CompositionLocalProvider(
        LocalChatVersion provides version,
        LocalTranscript provides Transcript(store.agent, sessionId),
        LocalOpenFile provides rememberFileOpener(sessionId, primary),
    ) {
        if (latest == null && plan == null && subagents.isEmpty() && stats == null) {
            Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
                EmptyState(LeashIcons.diff, stringResource(Res.string.insp_no_changes), Modifier.padding(24.dp), message = stringResource(Res.string.insp_no_changes_desc))
                LeashButton(stringResource(Res.string.insp_browse_files), { nav.browseFiles() }, style = ButtonStyle.Tinted, size = ButtonSize.Small, icon = LeashIcons.folder)
            }
            return@CompositionLocalProvider
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            stats?.let { Metrics(it) }
            if (latest != null) Column(Modifier.fillMaxWidth().sheetRaised(DeskRadius.card).padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (target != null) Row(Modifier.padding(horizontal = 12.dp).deskHover(6.dp).pressable { nav.clearInspectorTarget() }.padding(horizontal = 4.dp, vertical = 2.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Icon(LeashIcons.back, null, Modifier.size(12.dp), tint = c.accent)
                    Text(stringResource(Res.string.insp_back_to_list), style = DeskType.of(12f, FontWeight.Medium), color = c.accent)
                }
                val commitText = stringResource(Res.string.chatd_commit_message, latest.files.joinToString(", ") { it.relative(cwd) })
                ChangesList(
                    latest, cwd,
                    onCommit = if (latest.canCommit) ({ store.composerError = null; model.send(store, commitText) }) else null,
                    commitEnabled = commitEnabled,
                )
            }
            plan?.let { p ->
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(stringResource(Res.string.insp_plan), style = DeskType.of(11.5f, FontWeight.SemiBold), color = c.textSecondary)
                    PlanCard(p)
                }
            }
            if (subagents.isNotEmpty()) SubagentsTray(subagents, collapsed = false) { }
        }
    }
}

/** Speed, first token, output and time of the last turn, as small tiles. */
@Composable
private fun Metrics(stats: TurnStats) {
    val tiles = buildList {
        stats.tokensPerSecond?.takeIf { it > 0.1 }?.let { add(Res.string.insp_metric_speed to "${it.roundToInt()}/s") }
        stats.ttftMs?.takeIf { it > 0 }?.let { add(Res.string.insp_metric_ttft to seconds(it)) }
        stats.outputTokens?.takeIf { it > 0 }?.let { add(Res.string.insp_metric_output to compact(it)) }
        stats.durationMs?.takeIf { it > 0 }?.let { add(Res.string.insp_metric_duration to seconds(it)) }
    }
    if (tiles.isEmpty()) return
    val c = Leash.colors
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        tiles.forEach { (label, value) ->
            Column(Modifier.weight(1f).sheetRaised(DeskRadius.row).padding(horizontal = 10.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(stringResource(label), style = DeskType.meta, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(value, style = DeskType.of(14f, FontWeight.SemiBold, mono = true), color = c.textPrimary, maxLines = 1)
            }
        }
    }
}

private fun seconds(ms: Int): String = if (ms < 1000) "${ms}ms" else if (ms < 60_000) ((ms / 100) / 10.0).toString() + "s" else "${ms / 60_000}m ${(ms % 60_000) / 1000}s"

private fun compact(n: Int): String = when {
    n >= 1_000_000 -> ((n / 100_000) / 10.0).toString() + "M"
    n >= 1_000 -> ((n / 100) / 10.0).toString() + "k"
    else -> n.toString()
}
