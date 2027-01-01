package dev.leash.personal.desktop.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.ConfigChoice
import dev.leash.personal.core.ConfigOption
import dev.leash.personal.core.QuotaFormat
import dev.leash.personal.core.SessionMode
import dev.leash.personal.core.fraction
import dev.leash.personal.core.limiting
import dev.leash.personal.core.string
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.chatd_add
import dev.leash.personal.desktop.res.chatd_context
import dev.leash.personal.desktop.res.chatd_effort
import dev.leash.personal.desktop.res.chatd_leave_btw
import dev.leash.personal.desktop.res.chatd_leave_shell
import dev.leash.personal.desktop.res.chatd_model
import dev.leash.personal.desktop.res.chatd_orchestrator
import dev.leash.personal.desktop.res.chatd_quota
import dev.leash.personal.desktop.res.chatd_shell_toggle
import dev.leash.personal.desktop.res.chatd_slash_toggle
import dev.leash.personal.desktop.res.chatd_so_custom
import dev.leash.personal.desktop.res.chatd_so_title
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.FirstFit
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.voice.DesktopVoiceButton
import dev.leash.personal.ui.chat.DraftKind
import dev.leash.personal.ui.chat.SecondOpinion
import dev.leash.personal.ui.chat.compactNumber
import dev.leash.personal.ui.chat.effortName
import dev.leash.personal.ui.chat.modeIcon
import dev.leash.personal.ui.chat.modeName
import dev.leash.personal.ui.chat.quotaChipLabel
import dev.leash.personal.ui.chat.shortModel
import dev.leash.personal.ui.components.ObserveChat
import dev.leash.personal.ui.components.Provider
import dev.leash.personal.ui.components.ProviderIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.RingGauge
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.components.LeashDialog
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.quota.quotaRingTint
import dev.leash.personal.ui.quota.quotaTint
import dev.leash.personal.ui.res.ask_side_question
import dev.leash.personal.ui.res.cancel
import dev.leash.personal.ui.res.choose_files
import dev.leash.personal.ui.res.confirm_bypass_action
import dev.leash.personal.ui.res.confirm_bypass_text
import dev.leash.personal.ui.res.confirm_bypass_title
import dev.leash.personal.ui.res.confirm_turbo_action
import dev.leash.personal.ui.res.confirm_turbo_text
import dev.leash.personal.ui.res.confirm_turbo_title
import dev.leash.personal.ui.res.mode
import dev.leash.personal.ui.res.mode_turbo_all
import dev.leash.personal.ui.res.photo_library
import kotlinx.serialization.json.JsonPrimitive
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res as SharedRes

/**
 * The composer's control bar (ios ChatView+MacBar): "+" (photos, files, a side question, a second opinion) or the button that
 * leaves shell / side-question mode, the shell and slash toggles, model · effort and the permission mode as menus, then the
 * quota and context gauges and the mic on the trailing side. Send sits after it in [DesktopComposer].
 */
@Composable
internal fun RowScope.DesktopComposerBar(
    model: AppModel,
    state: AppState,
    store: ChatStore,
    cs: DeskComposerState,
    kind: DraftKind,
    enabled: Boolean,
    /** A message, and what goes with it, can be written: also without a connection. */
    canWrite: Boolean,
    onPickPhotos: (() -> Unit)?,
    onPickFiles: () -> Unit,
    onSecondOpinion: (peer: String) -> Unit,
    onCustomSecondOpinion: () -> Unit,
    onOpenQuota: () -> Unit,
) {
    val c = Leash.colors
    val text = cs.draft.text
    // The store stays the same object whatever it holds, so a control that is only given the store is skipped when the
    // conversation's options come or its mode changes: what the controls show is read here and handed to them.
    ObserveChat()
    val modelOption = store.modelOption
    val effortOption = store.effortOption
    val modeOption = store.modeOption
    val modes = store.modes
    val currentMode = if (store.autoApprove && state.hasTurbo(store.agent)) "turbo" else (modeOption?.current.string ?: store.currentMode ?: "default")
    val usage = store.usage?.takeIf { it.second > 0 }
    // Send and the mic keep their size; the rest folds step by step rather than cut a word: first context's number goes, then
    // context itself, then quota folds to its ring alongside context's glyph (both numbers in their tooltips), then context
    // goes and the effort, the mode's name and the model's name fold while quota's ring stays at the right end; a last
    // variant drops the ring too so the mic and Send are never squeezed.
    FirstFit(BarFit.entries.size, Modifier.weight(1f).clipToBounds()) { variant, fill ->
        val fit = BarFit.entries[variant]
        Row(
            if (fill) Modifier.fillMaxWidth() else Modifier,
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            when (kind) {
                DraftKind.SideQuestion -> BarIcon(LeashIcons.sideQuestion, c.accent, stringResource(Res.string.chatd_leave_btw)) {
                    cs.setText(text.drop(4).trim()); cs.requestFocus()
                }
                DraftKind.Shell -> BarIcon(LeashIcons.terminal, c.shell, stringResource(Res.string.chatd_leave_shell)) {
                    cs.setText(text.drop(1)); cs.requestFocus()
                }
                DraftKind.Message -> AddMenu(state, store, cs, canWrite, onPickPhotos, onPickFiles, onSecondOpinion, onCustomSecondOpinion)
            }
            // the explicit shell and slash toggles, so nobody has to guess the "!" and "/" syntax
            val shellOn = kind == DraftKind.Shell
            BarToggle(LeashIcons.terminal, shellOn, c.shell, stringResource(Res.string.chatd_shell_toggle), enabled) {
                cs.setText(if (shellOn) text.drop(1) else "!" + text); cs.requestFocus()
            }
            val slashOn = text.startsWith("/")
            BarToggle(LeashIcons.command, slashOn, c.accent, stringResource(Res.string.chatd_slash_toggle), enabled) {
                if (!slashOn) cs.setText("/" + text); cs.requestFocus()
            }
            ModelEffortMenu(model, state, store, modelOption, effortOption, modelLabel = fit.modelLabel, effortLabel = fit.effortLabel)
            ModeMenu(model, state, store, modeOption, modes, currentMode, label = fit.modeLabel)
            val showQuota = fit.quota != GaugeFit.None && state.isConnected
            val showContext = fit.context != GaugeFit.None && usage != null
            if (showQuota || showContext) {
                Spacer(if (fill) Modifier.weight(1f) else Modifier)
                if (showQuota) QuotaButton(state, store.agent, modelOption?.current.string, showLabel = fit.quota == GaugeFit.Full, onOpenQuota = onOpenQuota)
                if (showContext) ContextIndicator(usage, showLabel = fit.context == GaugeFit.Full)
            }
        }
    }
    if (kind == DraftKind.Message) DesktopVoiceButton("chat." + store.sessionId, { cs.draft.text }, cs.unsent::dictate, enabled, onFocus = cs::requestFocus)
}

@Composable
private fun AddMenu(
    state: AppState,
    store: ChatStore,
    cs: DeskComposerState,
    enabled: Boolean,
    onPickPhotos: (() -> Unit)?,
    onPickFiles: () -> Unit,
    onSecondOpinion: (String) -> Unit,
    onCustomSecondOpinion: () -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Box {
        BarIcon(LeashIcons.plus, Leash.colors.textSecondary, stringResource(Res.string.chatd_add), enabled = enabled) { open = true }
        LeashMenu(open, { open = false }) {
            onPickPhotos?.let { LeashMenuItem(stringResource(SharedRes.string.photo_library), { open = false; it() }, icon = LeashIcons.photo) }
            LeashMenuItem(stringResource(SharedRes.string.choose_files), { open = false; onPickFiles() }, icon = LeashIcons.folder)
            if (state.asksSideQuestions(store.agent)) {
                LeashMenuDivider()
                LeashMenuItem(stringResource(SharedRes.string.ask_side_question), {
                    open = false; cs.setText("/btw " + cs.draft.text); cs.requestFocus()
                }, icon = LeashIcons.sideQuestion)
            }
            if (SecondOpinion.canReview(state, store)) {
                LeashMenuDivider()
                val title = stringResource(Res.string.chatd_so_title)
                SecondOpinion.peerAgents(state, store.agent).forEach { peer ->
                    LeashMenuItem(title + " · " + peer.label, { open = false; onSecondOpinion(peer.id) }, icon = LeashIcons.secondOpinion)
                }
                LeashMenuItem(stringResource(Res.string.chatd_so_custom), { open = false; onCustomSecondOpinion() }, icon = LeashIcons.secondOpinion)
            }
        }
    }
}

/**
 * Model · effort as one flat control; its menu lists the models, then the effort levels (ios ModelEffortPopover). Narrow, it
 * drops the effort ([effortLabel]), then the model's name too ([modelLabel]: the provider mark alone), naming both in a tooltip.
 */
@Composable
private fun ModelEffortMenu(model: AppModel, state: AppState, store: ChatStore, m: ConfigOption?, e: ConfigOption?, modelLabel: Boolean, effortLabel: Boolean) {
    if (m == null && e == null) return
    val c = Leash.colors
    var open by remember { mutableStateOf(false) }
    val modelName = m?.let { shortModel(it.currentName) }
    val effort = e?.let { effortName(it.current.string ?: "", it.currentName) }
    val shownModel = modelName?.takeIf { modelLabel }
    // without a model choice the effort is the control's only name, so it stays as long as a name does
    val shownEffort = effort?.takeIf { modelLabel && (effortLabel || m == null) }
    val folded = shownModel != modelName || shownEffort != effort
    val fullLabel = listOfNotNull(modelName, effort).joinToString(" · ")
    Box {
        FoldTooltip(if (folded) fullLabel else null) {
            Row(
                Modifier.height(28.dp).deskHover(7.dp).pressable(onClickLabel = fullLabel) { open = true }
                    .semantics { contentDescription = fullLabel }.padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                if (m != null) {
                    ProviderIcon(if (store.agent == "claude") Provider.Anthropic else Provider.of(m.current.string), 14.dp)
                    shownModel?.let { Text(it, style = DeskType.composerControl, color = c.textPrimary, maxLines = 1) }
                } else {
                    Icon(LeashIcons.effort, null, Modifier.size(13.dp), tint = c.textPrimary)
                }
                if (shownEffort != null) {
                    if (shownModel != null) Text("·", style = DeskType.composerControl, color = c.textTertiary)
                    Text(shownEffort, style = DeskType.composerControl, color = if (m == null) c.textPrimary else c.textSecondary, maxLines = 1)
                }
                Icon(LeashIcons.chevronDown, null, Modifier.size(12.dp), tint = c.textTertiary)
            }
        }
        LeashMenu(open, { open = false }) {
            if (m != null) {
                MenuSection(stringResource(Res.string.chatd_model))
                m.choices.forEach { ch ->
                    LeashMenuItem(ch.name, {
                        open = false
                        if (ch.value != m.current.string) model.setConfig(store, m, JsonPrimitive(ch.value))
                    }, supporting = ch.description?.takeIf { it.isNotEmpty() }, checkable = true, checked = ch.value == m.current.string)
                }
                state.agent(store.agent)?.orchestrator?.let { on ->
                    LeashMenuItem(stringResource(Res.string.chatd_orchestrator), { model.setOrchestrator(!on, store.agent) }, icon = LeashIcons.subagent, checkable = true, checked = on)
                }
            }
            if (e != null) {
                if (m != null) LeashMenuDivider()
                MenuSection(stringResource(Res.string.chatd_effort))
                e.choices.forEach { ch ->
                    LeashMenuItem(effortName(ch.value, ch.name), {
                        open = false
                        if (ch.value != e.current.string) model.setConfig(store, e, JsonPrimitive(ch.value))
                    }, checkable = true, checked = ch.value == e.current.string)
                }
            }
        }
    }
}

/**
 * The permission mode: neutral normally, tinted in Plan, in the Turbo colour with a hairline when it approves all. Without
 * [label] (a narrow pane) only its glyph shows, the name in a tooltip.
 */
@Composable
private fun ModeMenu(model: AppModel, state: AppState, store: ChatStore, option: ConfigOption?, modes: List<SessionMode>, current: String, label: Boolean) {
    val choices: List<ConfigChoice> = option?.choices ?: modes.map { ConfigChoice(it.id, it.name, null, null) }
    if (choices.isEmpty()) return
    val c = Leash.colors
    val agent = store.agent
    val turbo = state.hasTurbo(agent)
    val approveAll = AppModel.approvesAll(current)
    val ink = when { approveAll -> c.turbo; current == "plan" -> c.running; else -> c.textSecondary }
    val fill = when { approveAll -> c.turbo.copy(alpha = 0.12f); current == "plan" -> c.running.copy(alpha = 0.10f); else -> Color.Transparent }
    var open by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf<String?>(null) }
    val shape = ContinuousShape(7.dp)
    val name = modeName(current, agent, choices.firstOrNull { it.value == current }?.name ?: stringResource(SharedRes.string.mode))
    Box {
        FoldTooltip(if (label) null else name) {
            Row(
                Modifier.height(28.dp).background(fill, shape)
                    .then(if (approveAll) Modifier.border(0.75.dp, c.turbo.copy(alpha = 0.35f), shape) else Modifier)
                    .deskHover(7.dp).pressable(onClickLabel = name) { open = true }
                    .semantics { contentDescription = name }.padding(horizontal = 8.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                Icon(modeIcon(current), null, Modifier.size(13.dp), tint = ink)
                if (label) Text(name, style = DeskType.composerControl, color = ink, maxLines = 1)
                Icon(LeashIcons.chevronDown, null, Modifier.size(12.dp), tint = ink.copy(alpha = 0.6f))
            }
        }
        val choose = { v: String -> open = false; if (model.needsApproveAllConfirmation(v)) confirm = v else model.choose(v, store) }
        LeashMenu(open, { open = false }) {
            choices.forEach { ch -> LeashMenuItem(modeName(ch.value, agent, ch.name), { choose(ch.value) }, icon = modeIcon(ch.value), checkable = true, checked = ch.value == current) }
            if (turbo) LeashMenuItem(stringResource(SharedRes.string.mode_turbo_all), { choose("turbo") }, icon = modeIcon("turbo"), checkable = true, checked = current == "turbo")
        }
    }
    confirm?.let { mode ->
        val bypass = mode == "bypassPermissions"
        LeashDialog(
            onDismiss = { confirm = null },
            title = stringResource(if (bypass) SharedRes.string.confirm_bypass_title else SharedRes.string.confirm_turbo_title),
            message = stringResource(if (bypass) SharedRes.string.confirm_bypass_text else SharedRes.string.confirm_turbo_text),
            confirmLabel = stringResource(if (bypass) SharedRes.string.confirm_bypass_action else SharedRes.string.confirm_turbo_action),
            onConfirm = { model.confirmApproveAll(mode); confirm = null; model.choose(mode, store) },
            dismissLabel = stringResource(SharedRes.string.cancel),
            destructive = true,
        )
    }
}

/** What is left of the pool the selected model draws from (its tightest window); opens Quota & Capacity. */
@Composable
private fun QuotaButton(state: AppState, agent: String, modelId: String?, showLabel: Boolean, onOpenQuota: () -> Unit) {
    if (!state.isConnected) return
    val c = Leash.colors
    val limit = state.quotas[agent]?.limiting(modelId, agent)
    val b = limit?.second
    val f = b?.fraction
    val tight = QuotaFormat.isTight(f)
    val words = if (b != null && f != null) quotaChipLabel(b.window) + " " + QuotaFormat.percent(f) + "%" else null
    val label = words ?: stringResource(Res.string.chatd_quota)
    val pool = limit?.first?.label?.takeIf { it.isNotBlank() }
    val tip = when {
        !showLabel && words != null -> listOfNotNull(pool, words).joinToString(" · ")
        else -> pool ?: words ?: stringResource(Res.string.chatd_quota)
    }
    DeskTooltip(tip) {
        Row(
            Modifier.height(28.dp).deskHover(7.dp).pressable(onClickLabel = tip, onClick = onOpenQuota)
                .semantics { contentDescription = tip }.padding(horizontal = 7.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            RingGauge(f?.toFloat(), size = 12.dp, stroke = 1.8.dp, tint = quotaRingTint(f))
            if (showLabel) Text(label, style = DeskType.stats, color = if (tight) quotaTint(f) else c.textSecondary, maxLines = 1)
        }
    }
}

/** Context-window use, with its own glyph so it isn't taken for quota; the numbers in the tooltip. */
@Composable
private fun ContextIndicator(usage: Pair<Int, Int>, showLabel: Boolean) {
    val (used, size) = usage
    val c = Leash.colors
    val f = used.toDouble() / size
    val tip = stringResource(Res.string.chatd_context, compactNumber(used), compactNumber(size))
    DeskTooltip(tip) {
        Row(
            Modifier.height(28.dp).semantics { contentDescription = tip }.padding(horizontal = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(LeashIcons.context, null, Modifier.size(12.dp), tint = if (f > 0.8) c.attention else c.textSecondary)
            if (showLabel) Text("" + Math.round(f * 100) + "%", style = DeskType.stats, color = if (f > 0.8) c.attention else c.textSecondary, maxLines = 1)
        }
    }
}

private enum class GaugeFit { Full, Icon, None }

/** How much of the bar a pane has room for, widest first. */
private enum class BarFit(
    val modelLabel: Boolean,
    val effortLabel: Boolean,
    val modeLabel: Boolean,
    val quota: GaugeFit,
    val context: GaugeFit,
) {
    Full(true, true, true, GaugeFit.Full, GaugeFit.Full),
    CompactContext(true, true, true, GaugeFit.Full, GaugeFit.Icon),
    QuotaOnly(true, true, true, GaugeFit.Full, GaugeFit.None),
    CompactGauges(true, true, true, GaugeFit.Icon, GaugeFit.Icon),
    QuotaRing(true, true, true, GaugeFit.Icon, GaugeFit.None),
    NoEffort(true, false, true, GaugeFit.Icon, GaugeFit.None),
    NoModeLabel(true, false, false, GaugeFit.Icon, GaugeFit.None),
    IconsOnly(false, false, false, GaugeFit.Icon, GaugeFit.None),
    Bare(false, false, false, GaugeFit.None, GaugeFit.None),
}

/** A chip whose name a narrow pane hid says it on hover. */
@Composable
private fun FoldTooltip(text: String?, content: @Composable () -> Unit) {
    if (text == null) content() else DeskTooltip(text, content = content)
}

@Composable
private fun MenuSection(title: String) {
    Text(title, Modifier.padding(start = 14.dp, end = 14.dp, top = 6.dp, bottom = 2.dp), style = DeskType.of(11f, androidx.compose.ui.text.font.FontWeight.SemiBold), color = Leash.colors.textTertiary)
}

@Composable
internal fun BarIcon(icon: ImageVector, tint: Color, help: String, enabled: Boolean = true, onClick: () -> Unit) {
    DeskTooltip(help) {
        Box(Modifier.size(28.dp).deskHover(7.dp).pressable(enabled = enabled, onClickLabel = help, onClick = onClick), contentAlignment = Alignment.Center) {
            Icon(icon, help, Modifier.size(15.dp), tint = if (enabled) tint else tint.copy(alpha = 0.4f))
        }
    }
}

@Composable
private fun BarToggle(icon: ImageVector, on: Boolean, tint: Color, help: String, enabled: Boolean, onClick: () -> Unit) {
    val c = Leash.colors
    DeskTooltip(help) {
        Box(
            Modifier.size(28.dp).background(if (on) tint.copy(alpha = 0.15f) else Color.Transparent, ContinuousShape(7.dp))
                .deskHover(7.dp).pressable(enabled = enabled, onClickLabel = help, onClick = onClick),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, help, Modifier.size(14.dp), tint = (if (on) tint else c.textSecondary).let { if (enabled) it else it.copy(alpha = 0.4f) })
        }
    }
}
