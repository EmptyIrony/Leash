package dev.leash.personal.text

import android.content.res.Resources
import androidx.compose.runtime.Composable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import dev.leash.personal.R
import dev.leash.personal.core.DurationPart
import dev.leash.personal.core.DurationUnit
import dev.leash.personal.core.protocol.AgentUpdateFailure

// The words for what core reports as data (durations, quota windows, update failures): core has no resources, so it stays
// JVM-testable, and the Android-only wording is here from res/values*/ in the device language. Errors (Issue, the bridge's
// CallProblem kinds, agent problems) are worded by :sharedUi's ui/components/ErrorWords.kt; the transcript's activity words
// are :sharedUi's ui/chat/ActivityText.kt.

/** The resources of the current configuration: a composable that reads them is redone when the language changes. */
@Composable
@ReadOnlyComposable
fun res(): Resources {
    LocalConfiguration.current
    return LocalContext.current.resources
}

// MARK: agents

/** Why a native update failed (its `detail`, the CLI's own words, goes under it). */
fun Resources.agentUpdateFailureText(f: AgentUpdateFailure?): String = getString(
    when (f) {
        AgentUpdateFailure.CliNotFound -> R.string.agent_update_failed_cli_not_found
        AgentUpdateFailure.TimedOut -> R.string.agent_update_failed_timed_out
        AgentUpdateFailure.RestartFailed -> R.string.agent_update_failed_restart
        AgentUpdateFailure.RestartTimedOut -> R.string.agent_update_failed_restart_timed_out
        AgentUpdateFailure.CommandFailed, AgentUpdateFailure.Error, null -> R.string.agent_update_failed
    },
)

// MARK: durations

private fun Resources.unit(u: DurationUnit, value: Long): String = getString(
    when (u) {
        DurationUnit.Day -> R.string.duration_day
        DurationUnit.Hour -> R.string.duration_hour
        DurationUnit.Minute -> R.string.duration_minute
        DurationUnit.Second -> R.string.duration_second
    }, value,
)

/** "1m 3s" in English, "1分钟3秒" in Chinese: the units and their order come from the resources. */
fun Resources.durationText(parts: List<DurationPart>): String =
    parts.joinToString(getString(R.string.duration_separator)) { unit(it.unit, it.value) }

fun Resources.durationText(seconds: Double, maxUnits: Int = 2): String = durationText(dev.leash.personal.core.durationParts(seconds, maxUnits))

// MARK: quota windows

/** Compact window tag next to a percentage: "5h", "wk", "day". */
fun Resources.quotaShortLabel(window: String): String = when (window) {
    "5h" -> getString(R.string.quota_short_5h)
    "weekly" -> getString(R.string.quota_short_weekly)
    "daily" -> getString(R.string.quota_short_daily)
    else -> window
}
