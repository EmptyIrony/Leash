package dev.leash.personal.ui.chat

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.ConfigChoice
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.QuotaFormat
import dev.leash.personal.core.fraction
import dev.leash.personal.core.j
import dev.leash.personal.core.latestTurnStats
import dev.leash.personal.core.limiting
import dev.leash.personal.core.string
import dev.leash.personal.text.quotaChipLabel
import dev.leash.personal.text.res
import dev.leash.personal.ui.components.ObserveChat
import dev.leash.personal.ui.components.Provider
import dev.leash.personal.ui.components.ProviderIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.RingGauge
import dev.leash.personal.ui.design.components.Chip
import dev.leash.personal.ui.design.components.ChipRow as ChipRowView
import dev.leash.personal.ui.design.components.LeashDialog
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.quota.QuotaSheet
import dev.leash.personal.ui.quota.quotaRingTint
import dev.leash.personal.ui.quota.quotaTint

/** Each CLI's own names for its permission modes (the agents send English names). */
@Composable
fun modeName(id: String, agent: String, fallback: String): String {
    val res = if (agent == "codex") when (id) {
        "read-only" -> R.string.mode_read_only
        "workspace-write" -> R.string.mode_workspace_access
        "agent" -> R.string.mode_auto_review
        "agent-full-access" -> R.string.mode_full_access
        else -> null
    } else if (agent == "claude") when (id) {
        "default" -> R.string.mode_manual
        "acceptEdits" -> R.string.mode_accept_edits
        "plan" -> R.string.mode_plan
        "auto" -> R.string.mode_auto
        "dontAsk" -> R.string.mode_dont_ask
        "bypassPermissions" -> R.string.mode_bypass
        else -> null
    } else when (id) {
        "default" -> R.string.mode_default
        "accept-edits" -> R.string.mode_accept_edits
        "auto" -> R.string.mode_auto
        "plan" -> R.string.mode_plan
        "turbo" -> R.string.mode_turbo
        else -> null
    }
    return res?.let { stringResource(it) } ?: fallback
}

@Composable
fun effortName(id: String, fallback: String): String = when (id) {
    "low" -> stringResource(R.string.effort_low)
    "medium" -> stringResource(R.string.effort_medium)
    "high" -> stringResource(R.string.effort_high)
    "xhigh" -> stringResource(R.string.effort_extra)
    "max" -> stringResource(R.string.effort_max)
    "default" -> stringResource(R.string.effort_default)
    else -> fallback
}

private fun modeIcon(v: String): ImageVector = when (v) {
    "accept-edits", "acceptEdits" -> LeashIcons.modeEdits
    "bypassPermissions", "dontAsk" -> LeashIcons.modeBypass
    "auto" -> LeashIcons.modeAuto
    "plan" -> LeashIcons.modePlan
    "turbo" -> LeashIcons.turbo
    else -> LeashIcons.modeAsk
}

private fun shortModel(n: String): String {
    var s = n.replace("Gemini 4 ", "").replace("Claude ", "").replace("Gemini ", "").trim()
    if (s.endsWith(")")) {
        val open = s.lastIndexOf('(')
        if (open > 0) s = s.substring(0, open).trim()
    }
    return s
}

/**
 * The selectors under the composer (mirrors iOS `IOSChatDock+ActionsAndChips`):
 * combined Model · Effort chip, permission mode, quota, context usage, and settled telemetry chip when typing.
 */
@Composable
fun ChipRow(
    model: AppModel,
    store: ChatStore,
    enabled: Boolean,
    composerFocused: Boolean = false,
    onOpenTelemetry: (() -> Unit)? = null,
) {
    ObserveChat()
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val agent = store.agent
    var modelEffortSheet by remember { mutableStateOf(false) }
    var modeMenu by remember { mutableStateOf(false) }
    var contextMenu by remember { mutableStateOf(false) }
    var quotaSheet by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf<String?>(null) }

    val modelOpt = store.modelOption
    val effortOpt = store.effortOption

    ChipRowView {
        if (modelOpt != null || effortOpt != null) {
            val effortLabel = effortOpt?.let { effortName(it.current.string ?: "", it.currentName) }
            val chipLabel = when {
                modelOpt != null && effortLabel != null -> "${shortModel(modelOpt.currentName)} · $effortLabel"
                modelOpt != null -> shortModel(modelOpt.currentName)
                else -> effortLabel.orEmpty()
            }
            Chip(
                chipLabel,
                { modelEffortSheet = true },
                leading = modelOpt?.let { opt ->
                    { ProviderIcon(if (agent == "claude") Provider.Anthropic else Provider.of(opt.current.string), 14.dp) }
                },
                icon = if (modelOpt == null) LeashIcons.effort else null,
            )
            if (modelEffortSheet) {
                ModelEffortSheet(
                    modelOption = modelOpt,
                    effortOption = effortOpt,
                    agent = agent,
                    quota = state.quotas[agent],
                    orchestrator = state.agent(agent)?.orchestrator,
                    onToggleOrchestrator = { v -> model.setOrchestrator(v, agent); model.hooks.haptic(Haptic.Selection) },
                    onSelectModel = { v -> modelOpt?.let { model.setConfig(store, it, j(v)) }; model.hooks.haptic(Haptic.Selection) },
                    onSelectEffort = { v -> effortOpt?.let { model.setConfig(store, it, j(v)) } },
                    dismiss = { modelEffortSheet = false },
                )
            }
        }
        val choices: List<ConfigChoice> = store.modeOption?.choices ?: store.modes.map { ConfigChoice(it.id, it.name, null, null) }
        if (choices.isNotEmpty()) {
            val turbo = state.hasTurbo(agent)
            val current = if (store.autoApprove && turbo) "turbo" else (store.modeOption?.current.string ?: store.currentMode ?: "default")
            val approveAll = AppModel.approvesAll(current)
            val tint = if (approveAll) c.turbo else if (current == "plan") c.running else Color.Unspecified
            val borderTint = if (approveAll) c.turbo.copy(alpha = 0.35f) else Color.Unspecified
            val choose = { v: String -> modeMenu = false; if (model.needsApproveAllConfirmation(v)) confirm = v else model.choose(v, store) }
            Box {
                Chip(
                    modeName(current, agent, choices.firstOrNull { it.value == current }?.name ?: stringResource(R.string.mode)),
                    { modeMenu = true },
                    icon = modeIcon(current),
                    tint = tint,
                    borderTint = borderTint,
                    ink = if (tint == Color.Unspecified) c.textPrimary else tint,
                )
                LeashMenu(modeMenu, { modeMenu = false }) {
                    choices.forEach { ch ->
                        LeashMenuItem(modeName(ch.value, agent, ch.name), { choose(ch.value) }, icon = modeIcon(ch.value), checkable = true, checked = ch.value == current)
                    }
                    if (turbo) LeashMenuItem(stringResource(R.string.mode_turbo_all), { choose("turbo") }, icon = modeIcon("turbo"), checkable = true, checked = current == "turbo")
                }
            }
            confirm?.let { mode ->
                val bypass = mode == "bypassPermissions"
                LeashDialog(
                    onDismiss = { confirm = null },
                    title = stringResource(if (bypass) R.string.confirm_bypass_title else R.string.confirm_turbo_title),
                    message = stringResource(if (bypass) R.string.confirm_bypass_text else R.string.confirm_turbo_text),
                    confirmLabel = stringResource(if (bypass) R.string.confirm_bypass_action else R.string.confirm_turbo_action),
                    onConfirm = { model.confirmApproveAll(mode); confirm = null; model.choose(mode, store) },
                    dismissLabel = stringResource(R.string.cancel),
                    destructive = true,
                )
            }
        }
        if (state.isConnected) {
            val limit = state.quotas[agent]?.limiting(store.modelOption?.current.string, agent)
            val b = limit?.second
            val f = b?.fraction
            val tight = QuotaFormat.isTight(f)
            val desc = limit?.first?.let { stringResource(R.string.quota_rings_desc, it.label, QuotaFormat.percent(f ?: 0.0)) } ?: stringResource(R.string.quota_chip)
            Chip(
                if (b != null && f != null) res().quotaChipLabel(b.window) + " " + QuotaFormat.percent(f) + "%" else stringResource(R.string.quota_chip),
                { quotaSheet = true },
                modifier = Modifier.semantics { contentDescription = desc },
                leading = { RingGauge(f?.toFloat(), size = 14.dp, tint = quotaRingTint(f)) },
                ink = if (tight) quotaTint(f) else if (f != null) c.textPrimary else c.textSecondary, chevron = false,
            )
            if (quotaSheet) QuotaSheet(model) { quotaSheet = false }
        }
        store.usage?.takeIf { it.second > 0 }?.let { (used, size) ->
            val f = used.toDouble() / size
            Box {
                Chip(
                    "" + Math.round(f * 100) + "%", { contextMenu = true },
                    leading = { RingGauge(f.toFloat(), size = 14.dp, tint = if (f > 0.85) c.danger else if (f > 0.6) c.attention else c.accent) },
                    ink = if (f > 0.8) c.attention else c.textPrimary, chevron = false,
                )
                LeashMenu(contextMenu, { contextMenu = false }) {
                    LeashMenuItem(stringResource(R.string.context_usage, compactNumber(used), compactNumber(size)), { contextMenu = false }, icon = LeashIcons.context)
                }
            }
        }
        if (!store.running && composerFocused && onOpenTelemetry != null) {
            store.latestTurnStats?.let { stats ->
                SettledTelemetryChip(stats, onOpenTelemetry)
            }
        }
    }
}
