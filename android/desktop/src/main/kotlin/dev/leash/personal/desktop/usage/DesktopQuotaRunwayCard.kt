package dev.leash.personal.desktop.usage

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import dev.leash.personal.core.ForecastFormat
import dev.leash.personal.core.QuotaForecastEngine
import dev.leash.personal.core.QuotaForecastSeverity
import dev.leash.personal.core.QuotaHarnessForecast
import dev.leash.personal.core.QuotaRunwaySummary
import dev.leash.personal.core.QuotaWindowForecast
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.fetchedAtMs
import dev.leash.personal.core.protocol.QuotaCapSource
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.usage_runway_adjust_help
import dev.leash.personal.desktop.res.usage_runway_fetched
import dev.leash.personal.desktop.res.usage_runway_refresh_help
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskShadow
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.quota.QuotaCapCalibrationContent
import dev.leash.personal.ui.quota.QuotaRunwayBar
import dev.leash.personal.ui.quota.badgeText
import dev.leash.personal.ui.quota.runwayOutcomeText
import dev.leash.personal.ui.quota.runwayResetCaption
import dev.leash.personal.ui.quota.runwayVelocityLine
import dev.leash.personal.ui.quota.shortWindowLabel
import dev.leash.personal.ui.quota.tint
import dev.leash.personal.ui.res.quota_left
import dev.leash.personal.ui.res.runway_ledger_badge
import dev.leash.personal.ui.res.runway_title
import dev.leash.personal.ui.res.runway_win_1w
import dev.leash.personal.ui.res.runway_win_5h
import kotlin.math.roundToInt
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res as SharedRes

/**
 * Quota Value & Runway (ios MacQuotaRunwayCard): each harness's 5-hour and weekly windows valued in USD, their burn, and when
 * they run dry or what is left at reset. A window's "/ $cap" opens the calibration popover. Nothing when no harness forecasts.
 */
@Composable
fun DesktopQuotaRunwayCard(report: UsageReport?, selectedAgent: String?, isWide: Boolean) {
    val shell = LocalDesktopShell.current
    val state by shell.model.state.collectAsState()
    val now = rememberTicker(30_000L)
    val (harnesses, summary) = remember(report, state.quotas, state.agents, state.quotaBudgetDrafts, selectedAgent, now) {
        QuotaForecastEngine.build(report, state.quotas, state.agents, state.quotaBudgetDrafts, selectedAgent, now)
    }
    if (harnesses.isEmpty()) return
    Column(Modifier.fillMaxWidth().usageCard()) {
        RunwayHeader(summary)
        CardRule()
        harnesses.forEachIndexed { idx, h ->
            if (idx > 0) CardRule(Modifier.padding(horizontal = 18.dp))
            HarnessSection(h, isWide, now)
        }
    }
}

@Composable
private fun RunwayHeader(summary: QuotaRunwaySummary) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val state by model.state.collectAsState()
    val scope = rememberCoroutineScope()
    var refreshing by remember { mutableStateOf(false) }
    CardHeaderBar(stringResource(SharedRes.string.runway_title), horizontal = 18.dp) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            if (summary.hasFiveHour) SummaryPill(stringResource(SharedRes.string.runway_win_5h), summary.fiveHourRemainingUsd, summary.fiveHourCapUsd)
            if (summary.hasWeekly) SummaryPill(stringResource(SharedRes.string.runway_win_1w), summary.weeklyRemainingUsd, summary.weeklyCapUsd)
        }
        Spacer(Modifier.width(10.dp))
        RefreshGlyph(refreshing, state.isConnected, stringResource(Res.string.usage_runway_refresh_help)) {
            refreshing = true
            scope.launch {
                try { model.refreshQuota(force = true) } finally { refreshing = false }
            }
        }
    }
}

@Composable
private fun SummaryPill(window: String, remaining: Double, cap: Double) {
    val c = Leash.colors
    Row(
        Modifier.clip(LeashShapes.capsule).background(c.bgRaised.copy(alpha = 0.8f))
            .border(1.dp, c.hairline.copy(alpha = c.hairline.alpha * 0.85f), LeashShapes.capsule)
            .padding(horizontal = 8.dp, vertical = 3.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Text(window, style = DeskType.of(10f, FontWeight.SemiBold), color = c.textTertiary, maxLines = 1)
        Text("≈ " + ForecastFormat.capUsd(remaining), style = DeskType.of(11.5f, FontWeight.SemiBold).tabular(), color = c.textPrimary, maxLines = 1)
        Text("/ " + ForecastFormat.capUsd(cap), style = DeskType.of(11f).tabular(), color = c.textTertiary, maxLines = 1)
    }
}

@Composable
private fun HarnessSection(h: QuotaHarnessForecast, isWide: Boolean, now: Long) {
    val c = Leash.colors
    val state by LocalDesktopShell.current.model.state.collectAsState()
    Column(Modifier.padding(horizontal = 18.dp, vertical = 15.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            AgentIcon(h.id, 15.dp)
            Text(h.label, style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
            h.planTier?.takeIf { it.isNotEmpty() }?.let { MetaBadge(it) }
            if (!h.hasLiveQuota) MetaBadge(stringResource(SharedRes.string.runway_ledger_badge))
            Spacer(Modifier.weight(1f))
            state.quotas[h.id]?.let { q ->
                Text(stringResource(Res.string.usage_runway_fetched, agoText(q.fetchedAtMs, now)), style = DeskType.of(11f), color = c.textTertiary, maxLines = 1)
            }
        }
        h.pools.forEachIndexed { pIdx, pool ->
            Column(verticalArrangement = Arrangement.spacedBy(9.dp)) {
                if (h.pools.size > 1) {
                    Text(
                        pool.label,
                        style = DeskType.of(11.5f, FontWeight.Medium),
                        color = c.textSecondary,
                        modifier = Modifier.padding(top = if (pIdx > 0) 4.dp else 0.dp),
                    )
                }
                PoolWindows(pool.primaryWindows, isWide, now)
            }
        }
    }
}

@Composable
private fun PoolWindows(windows: List<QuotaWindowForecast>, isWide: Boolean, now: Long) {
    val c = Leash.colors
    when {
        isWide && windows.size == 2 -> Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(20.dp)) {
            Box(Modifier.weight(1f)) { WindowCell(windows[0], now) }
            Box(Modifier.width(1.dp).fillMaxHeight().padding(vertical = 2.dp).background(c.hairline.copy(alpha = c.hairline.alpha * 0.65f)))
            Box(Modifier.weight(1f)) { WindowCell(windows[1], now) }
        }
        isWide && windows.size > 2 -> Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
            windows.chunked(2).forEach { row ->
                Row(horizontalArrangement = Arrangement.spacedBy(22.dp)) {
                    row.forEach { w -> Box(Modifier.weight(1f)) { WindowCell(w, now) } }
                    if (row.size == 1) Spacer(Modifier.weight(1f))
                }
            }
        }
        else -> Column(verticalArrangement = Arrangement.spacedBy(14.dp)) { windows.forEach { WindowCell(it, now) } }
    }
}

/** One window (5H or 1W) of a pool: what is left, its runway bar, the forecast and the reset, the burn and where the cap comes from. */
@Composable
private fun WindowCell(f: QuotaWindowForecast, now: Long) {
    val c = Leash.colors
    var showCalibration by remember { mutableStateOf(false) }
    val capSource = remember { MutableInteractionSource() }
    val hoveringCap by capSource.collectIsHoveredAsState()
    val custom = f.capSource == QuotaCapSource.Custom
    val outcomeColor = when (f.severity) {
        QuotaForecastSeverity.Critical -> c.danger
        QuotaForecastSeverity.Warning -> c.attention
        QuotaForecastSeverity.Healthy, QuotaForecastSeverity.Caution -> c.textPrimary
        QuotaForecastSeverity.Neutral -> c.textSecondary
    }
    val rem = f.remainingFraction
    val remainingInk = when {
        !f.hasLiveQuota || rem == null -> c.textPrimary
        rem < 0.15 -> c.danger
        rem < 0.35 -> c.attention
        else -> c.textPrimary
    }
    val adjustHelp = stringResource(Res.string.usage_runway_adjust_help)

    Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            val tag = ContinuousShape(5.dp)
            Text(
                f.shortWindowLabel(),
                style = DeskType.of(10.5f, FontWeight.SemiBold),
                color = c.textSecondary,
                maxLines = 1,
                modifier = Modifier.background(c.bgSunken, tag).border(1.dp, c.hairline.copy(alpha = c.hairline.alpha * 0.9f), tag).padding(horizontal = 6.dp, vertical = 2.dp),
            )
            Text(
                if (f.hasLiveQuota && rem != null) stringResource(SharedRes.string.quota_left, (rem * 100).roundToInt()) else UsageFormat.usd(f.windowSpendUsd),
                style = DeskType.of(13.5f, FontWeight.SemiBold).tabular(),
                color = if (f.hasLiveQuota && rem != null) remainingInk else c.textPrimary,
                maxLines = 1,
            )
            Spacer(Modifier.weight(1f))
            Text("≈ " + ForecastFormat.capUsd(f.remainingUsd), style = DeskType.of(13f, FontWeight.SemiBold).tabular(), color = c.textPrimary, maxLines = 1)
            Box {
                DeskTooltip(adjustHelp) {
                    Row(
                        Modifier.clip(ContinuousShape(5.dp))
                            .background(if (hoveringCap) dev.leash.personal.desktop.ui.Desk.colors.hoverBg else if (custom) c.accent.copy(alpha = 0.08f) else Color.Transparent)
                            .hoverable(capSource)
                            .pressable(scale = PressScale.Text, onClickLabel = adjustHelp) { showCalibration = !showCalibration }
                            .padding(horizontal = 5.dp, vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(3.dp),
                    ) {
                        val lit = hoveringCap || custom
                        Text("/ " + ForecastFormat.capUsd(f.capUsd), style = DeskType.of(11.5f, FontWeight.Medium).tabular(), color = if (lit) c.textPrimary else c.textTertiary, maxLines = 1)
                        Icon(LeashIcons.sliders, null, Modifier.size(11.dp), tint = if (lit) c.accent else c.textTertiary.copy(alpha = 0.75f))
                    }
                }
                if (showCalibration) CalibrationPopover(f) { showCalibration = false }
            }
        }

        QuotaRunwayBar(
            usedFraction = f.usedFraction,
            projectedEndUsedFraction = f.projectedEndUsedFraction,
            elapsedFraction = f.elapsedFraction,
            tint = f.severity.tint(),
            dangerColor = c.danger,
            barHeight = 6.dp,
        )

        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.size(5.5.dp).clip(CircleShape).background(f.severity.tint()))
            Text(
                runwayOutcomeText(f, now),
                style = DeskType.of(12f, FontWeight.Medium).tabular(),
                color = outcomeColor,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Text(runwayResetCaption(f), style = DeskType.of(11f).tabular(), color = c.textTertiary, maxLines = 1)
        }

        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(runwayVelocityLine(f) ?: " ", style = DeskType.of(11f).tabular(), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Text(
                f.capSource.badgeText(),
                style = DeskType.of(10f, FontWeight.Medium),
                color = if (custom) c.accent else c.textTertiary,
                modifier = Modifier.pressable(scale = PressScale.Text, onClickLabel = adjustHelp) { showCalibration = !showCalibration },
            )
        }
    }
}

/** The calibration under the window's cap (ios popover with QuotaCapCalibrationView). */
@Composable
private fun CalibrationPopover(f: QuotaWindowForecast, onDismiss: () -> Unit) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val c = Leash.colors
    Popup(
        alignment = Alignment.TopEnd,
        offset = IntOffset(0, 24),
        onDismissRequest = onDismiss,
        properties = PopupProperties(focusable = true),
    ) {
        val shape = ContinuousShape(12.dp)
        Column(
            Modifier.width(340.dp)
                .deskShadow(shape, Color.Black.copy(alpha = 0.22f), 20.dp)
                .background(c.panel, shape)
                .border(1.dp, c.hairline, shape)
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(f.agentLabel + " · " + f.shortWindowLabel(), style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
            QuotaCapCalibrationContent(
                f,
                onPreview = { adj -> model.previewQuotaBudget(f.id, adj) },
                // the shell's scope: closing the popover right after releasing the slider must not cancel the save
                onCommit = { adj -> shell.scope.launch { model.commitQuotaBudget(f.id, adj) } },
            )
        }
    }
}
