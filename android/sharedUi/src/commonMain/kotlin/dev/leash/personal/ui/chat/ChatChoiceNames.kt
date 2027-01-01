package dev.leash.personal.ui.chat

import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.vector.ImageVector
import dev.leash.personal.ui.design.LeashIcons
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.confirm_bypass_text
import dev.leash.personal.ui.res.confirm_project_tasks_follow
import dev.leash.personal.ui.res.confirm_turbo_text
import dev.leash.personal.ui.res.effort_default
import dev.leash.personal.ui.res.effort_extra
import dev.leash.personal.ui.res.effort_high
import dev.leash.personal.ui.res.effort_low
import dev.leash.personal.ui.res.effort_max
import dev.leash.personal.ui.res.effort_medium
import dev.leash.personal.ui.res.mode_accept_edits
import dev.leash.personal.ui.res.mode_auto
import dev.leash.personal.ui.res.mode_auto_review
import dev.leash.personal.ui.res.mode_bypass
import dev.leash.personal.ui.res.mode_default
import dev.leash.personal.ui.res.mode_dont_ask
import dev.leash.personal.ui.res.mode_full_access
import dev.leash.personal.ui.res.mode_manual
import dev.leash.personal.ui.res.mode_plan
import dev.leash.personal.ui.res.mode_read_only
import dev.leash.personal.ui.res.mode_turbo
import dev.leash.personal.ui.res.mode_workspace_access
import dev.leash.personal.ui.res.quota_short_5h
import dev.leash.personal.ui.res.quota_chip_weekly
import dev.leash.personal.ui.res.quota_chip_daily
import dev.leash.personal.ui.res.quota_chip_monthly

/** Each CLI's own names for its permission modes (the agents send English names). */
@Composable
fun modeName(id: String, agent: String, fallback: String): String {
    val res = if (agent == "codex") when (id) {
        "read-only" -> Res.string.mode_read_only
        "workspace-write" -> Res.string.mode_workspace_access
        "agent" -> Res.string.mode_auto_review
        "agent-full-access" -> Res.string.mode_full_access
        else -> null
    } else if (agent == "claude") when (id) {
        "default" -> Res.string.mode_manual
        "acceptEdits" -> Res.string.mode_accept_edits
        "plan" -> Res.string.mode_plan
        "auto" -> Res.string.mode_auto
        "dontAsk" -> Res.string.mode_dont_ask
        "bypassPermissions" -> Res.string.mode_bypass
        else -> null
    } else when (id) {
        "default" -> Res.string.mode_default
        "accept-edits" -> Res.string.mode_accept_edits
        "auto" -> Res.string.mode_auto
        "plan" -> Res.string.mode_plan
        "turbo" -> Res.string.mode_turbo
        else -> null
    }
    return res?.let { stringResource(it) } ?: fallback
}

@Composable
fun effortName(id: String, fallback: String): String = when (id) {
    "low" -> stringResource(Res.string.effort_low)
    "medium" -> stringResource(Res.string.effort_medium)
    "high" -> stringResource(Res.string.effort_high)
    "xhigh" -> stringResource(Res.string.effort_extra)
    "max" -> stringResource(Res.string.effort_max)
    "default" -> stringResource(Res.string.effort_default)
    else -> fallback
}

/** The glyph of a permission mode. */
fun modeIcon(v: String): ImageVector = when (v) {
    "accept-edits", "acceptEdits" -> LeashIcons.modeEdits
    "bypassPermissions", "dontAsk" -> LeashIcons.modeBypass
    "auto" -> LeashIcons.modeAuto
    "plan" -> LeashIcons.modePlan
    "turbo" -> LeashIcons.turbo
    else -> LeashIcons.modeAsk
}

/** "Sonnet 5.5" for "Claude Sonnet 5.5 (1M context)": the model name on a chip. */
fun shortModel(n: String): String {
    var s = n.replace("Gemini 4 ", "").replace("Claude ", "").replace("Gemini ", "").trim()
    if (s.endsWith(")")) {
        val open = s.lastIndexOf('(')
        if (open > 0) s = s.substring(0, open).trim()
    }
    return s
}

/** The label of a window on the chat's quota chip: "5h", "Week". */
@Composable
fun quotaChipLabel(window: String): String = when (window) {
    "5h" -> stringResource(Res.string.quota_short_5h)
    "weekly" -> stringResource(Res.string.quota_chip_weekly)
    "daily" -> stringResource(Res.string.quota_chip_daily)
    "monthly" -> stringResource(Res.string.quota_chip_monthly)
    else -> window.replaceFirstChar { it.uppercase() }
}

/** Confirmation copy before switching to Bypass permissions or Turbo; a project coordinator's tasks follow. */
@Composable
fun approveAllConfirmMessage(bypass: Boolean, projectCoordinator: Boolean): String {
    val base = stringResource(if (bypass) Res.string.confirm_bypass_text else Res.string.confirm_turbo_text)
    return if (projectCoordinator) base + "\n\n" + stringResource(Res.string.confirm_project_tasks_follow) else base
}
