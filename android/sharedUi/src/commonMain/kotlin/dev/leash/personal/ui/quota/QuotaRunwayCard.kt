package dev.leash.personal.ui.quota

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.Clock
import dev.leash.personal.core.DurationUnit
import dev.leash.personal.core.ForecastFormat
import dev.leash.personal.core.QuotaBudgetAdjustment
import dev.leash.personal.core.QuotaForecastEngine
import dev.leash.personal.core.QuotaForecastOutcome
import dev.leash.personal.core.QuotaForecastSeverity
import dev.leash.personal.core.QuotaHarnessForecast
import dev.leash.personal.core.QuotaWindowForecast
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.protocol.QuotaCapSource
import dev.leash.personal.core.protocol.QuotaInfo
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.Hairline
import dev.leash.personal.ui.design.components.RaisedCard
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.quota_left
import dev.leash.personal.ui.res.quota_resetting
import dev.leash.personal.ui.res.quota_window_5h
import dev.leash.personal.ui.res.quota_window_daily
import dev.leash.personal.ui.res.quota_window_monthly
import dev.leash.personal.ui.res.quota_window_weekly
import dev.leash.personal.ui.res.runway_5h_summary
import dev.leash.personal.ui.res.runway_cap_auto
import dev.leash.personal.ui.res.runway_cap_custom
import dev.leash.personal.ui.res.runway_cap_est
import dev.leash.personal.ui.res.runway_dur_d
import dev.leash.personal.ui.res.runway_dur_h
import dev.leash.personal.ui.res.runway_dur_m
import dev.leash.personal.ui.res.runway_dur_s
import dev.leash.personal.ui.res.runway_est_empty
import dev.leash.personal.ui.res.runway_est_surviving
import dev.leash.personal.ui.res.runway_exhausted
import dev.leash.personal.ui.res.runway_full_capacity
import dev.leash.personal.ui.res.runway_ledger_badge
import dev.leash.personal.ui.res.runway_ledger_idle
import dev.leash.personal.ui.res.runway_ledger_spend
import dev.leash.personal.ui.res.runway_resets_in
import dev.leash.personal.ui.res.runway_rolling_5h
import dev.leash.personal.ui.res.runway_rolling_7d
import dev.leash.personal.ui.res.runway_title
import dev.leash.personal.ui.res.runway_tomorrow
import dev.leash.personal.ui.res.runway_unit_day
import dev.leash.personal.ui.res.runway_unit_hour
import dev.leash.personal.ui.res.runway_warming_up
import dev.leash.personal.ui.res.runway_win_1d
import dev.leash.personal.ui.res.runway_win_1m
import dev.leash.personal.ui.res.runway_win_1w
import dev.leash.personal.ui.res.runway_win_5h
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import org.jetbrains.compose.resources.stringResource

/** A forecast's dot and bar colour by how it looks. */
@Composable
fun QuotaForecastSeverity.tint(): Color {
    val c = Leash.colors
    return when (this) {
        QuotaForecastSeverity.Healthy -> c.success
        QuotaForecastSeverity.Caution -> c.accent
        QuotaForecastSeverity.Warning -> c.attention
        QuotaForecastSeverity.Critical -> c.danger
        QuotaForecastSeverity.Neutral -> c.textSecondary
    }
}

@Composable
fun QuotaWindowForecast.shortWindowLabel(): String = when (window) {
    "5h" -> stringResource(Res.string.runway_win_5h)
    "weekly" -> stringResource(Res.string.runway_win_1w)
    "daily" -> stringResource(Res.string.runway_win_1d)
    "monthly" -> stringResource(Res.string.runway_win_1m)
    else -> window.uppercase()
}

@Composable
fun QuotaWindowForecast.fullWindowLabel(): String = when (window) {
    "5h" -> stringResource(Res.string.quota_window_5h)
    "weekly" -> stringResource(Res.string.quota_window_weekly)
    "daily" -> stringResource(Res.string.quota_window_daily)
    "monthly" -> stringResource(Res.string.quota_window_monthly)
    else -> window
}

/** Where a window's USD value comes from: "Custom", "Auto", "Est.". */
@Composable
fun QuotaCapSource.badgeText(): String = when (this) {
    QuotaCapSource.Custom -> stringResource(Res.string.runway_cap_custom)
    QuotaCapSource.Observed -> stringResource(Res.string.runway_cap_auto)
    QuotaCapSource.Baseline -> stringResource(Res.string.runway_cap_est)
}

@Composable
private fun formatForecastDuration(seconds: Double): String {
    val parts = ForecastFormat.durationParts(seconds)
    val labels = mutableListOf<String>()
    for (p in parts) {
        labels += when (p.unit) {
            DurationUnit.Day -> stringResource(Res.string.runway_dur_d, p.value)
            DurationUnit.Hour -> stringResource(Res.string.runway_dur_h, p.value)
            DurationUnit.Minute -> stringResource(Res.string.runway_dur_m, p.value)
            DurationUnit.Second -> stringResource(Res.string.runway_dur_s, p.value)
        }
    }
    return labels.joinToString(" ")
}

@Composable
private fun formatClockRelative(targetMs: Long, nowMs: Long): String = when {
    ForecastFormat.isSameDay(targetMs, nowMs) -> ForecastFormat.shortTime(targetMs)
    ForecastFormat.isTomorrow(targetMs, nowMs) -> stringResource(Res.string.runway_tomorrow, ForecastFormat.shortTime(targetMs))
    else -> ForecastFormat.weekdayTime(targetMs)
}

/**
 * Dynamic USD quota valuation & burn-rate runway forecast card mirroring iOS `IOSQuotaRunwayCard.swift`.
 */
@Composable
fun QuotaRunwayCard(
    report: UsageReport?,
    quotas: Map<String, QuotaInfo>,
    agents: List<AgentInfo>,
    drafts: Map<String, QuotaBudgetAdjustment>,
    selectedAgent: String?,
    onCalibrate: (QuotaWindowForecast) -> Unit,
    modifier: Modifier = Modifier,
) {
    val nowMs by produceState(initialValue = Clock.now()) {
        while (true) {
            delay(30_000L)
            value = Clock.now()
        }
    }
    val (harnesses, summary) = remember(report, quotas, agents, drafts, selectedAgent, nowMs) {
        QuotaForecastEngine.build(report, quotas, agents, drafts, selectedAgent, nowMs)
    }
    if (harnesses.isEmpty()) return

    val c = Leash.colors
    RaisedCard(modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                stringResource(Res.string.runway_title),
                style = Leash.type.subheadline.semibold(),
                color = c.textPrimary,
                modifier = Modifier.weight(1f),
            )
            if (summary.hasFiveHour) {
                Box(
                    Modifier
                        .clip(LeashShapes.capsule)
                        .background(c.accent.copy(alpha = 0.12f))
                        .padding(horizontal = 8.dp, vertical = 3.dp),
                ) {
                    Text(
                        stringResource(Res.string.runway_5h_summary, ForecastFormat.capUsd(summary.fiveHourRemainingUsd)),
                        style = Leash.type.caption2.semibold().tabular(),
                        color = c.accent,
                    )
                }
            }
        }

        harnesses.forEachIndexed { hIdx, harness ->
            if (hIdx > 0) Hairline()
            HarnessRunwaySection(harness, nowMs, onCalibrate)
        }
    }
}

@Composable
private fun HarnessRunwaySection(
    harness: QuotaHarnessForecast,
    nowMs: Long,
    onCalibrate: (QuotaWindowForecast) -> Unit,
) {
    val c = Leash.colors
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            AgentIcon(harness.id, 15.dp)
            Text(harness.label, style = Leash.type.footnote.semibold(), color = c.textPrimary)
            harness.planTier?.takeIf { it.isNotEmpty() }?.let { tier ->
                SmallTag(tier, c.textSecondary, c.hairline)
            }
            if (!harness.hasLiveQuota) {
                SmallTag(stringResource(Res.string.runway_ledger_badge), c.textSecondary, c.hairline)
            }
        }
        harness.pools.forEach { pool ->
            if (harness.pools.size > 1) {
                Text(pool.label, style = Leash.type.caption.medium(), color = c.textSecondary)
            }
            pool.primaryWindows.forEach { w ->
                WindowRunwayRow(w, nowMs, onCalibrate)
            }
        }
    }
}

@Composable
private fun WindowRunwayRow(
    w: QuotaWindowForecast,
    nowMs: Long,
    onCalibrate: (QuotaWindowForecast) -> Unit,
) {
    val c = Leash.colors
    val sevTint = w.severity.tint()
    val custom = w.capSource == QuotaCapSource.Custom
    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            SmallTag(w.shortWindowLabel(), c.textSecondary, c.hairline)
            val remainingFraction = w.remainingFraction
            Text(
                text = if (w.hasLiveQuota && remainingFraction != null) {
                    stringResource(Res.string.quota_left, (remainingFraction * 100.0).roundToInt())
                } else {
                    UsageFormat.usd(w.windowSpendUsd)
                },
                style = Leash.type.footnote.medium().tabular(),
                color = c.textPrimary,
                modifier = Modifier.weight(1f),
            )
            // Tappable USD calibration chip
            Row(
                Modifier
                    .pressable(scale = PressScale.Compact) { onCalibrate(w) }
                    .clip(LeashShapes.capsule)
                    .background(if (custom) c.accent.copy(alpha = 0.14f) else c.bgSunken)
                    .border(0.8.dp, if (custom) c.accent.copy(alpha = 0.45f) else c.hairline, LeashShapes.capsule)
                    .padding(horizontal = 8.dp, vertical = 3.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text(
                    text = "≈ ${ForecastFormat.capUsd(w.remainingUsd)} / ${ForecastFormat.capUsd(w.capUsd)}",
                    style = Leash.type.caption2.medium().tabular(),
                    color = if (custom) c.accent else c.textSecondary,
                )
                Icon(LeashIcons.sliders, contentDescription = null, tint = if (custom) c.accent else c.textTertiary, modifier = Modifier.size(11.dp))
            }
        }

        QuotaRunwayBar(
            usedFraction = w.usedFraction,
            projectedEndUsedFraction = w.projectedEndUsedFraction,
            elapsedFraction = w.elapsedFraction,
            tint = sevTint,
            dangerColor = c.danger,
        )

        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.size(5.dp).clip(CircleShape).background(sevTint))
            Text(
                text = runwayOutcomeText(w, nowMs),
                style = Leash.type.caption,
                color = c.textSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            Text(
                text = runwayResetCaption(w),
                style = Leash.type.caption2.tabular(),
                color = c.textTertiary,
                maxLines = 1,
            )
        }

        val vel = runwayVelocityLine(w)
        if (vel != null) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(vel, style = Leash.type.caption2.tabular(), color = c.textTertiary, modifier = Modifier.weight(1f))
                Text(w.capSource.badgeText(), style = Leash.type.caption2, color = if (custom) c.accent else c.textTertiary)
            }
        }
    }
}

/**
 * Custom runway gauge bar matching iOS `QuotaRunwayBar`:
 * Neutral track, 45° diagonal hatched projected zone, solid consumed fill, right-edge danger wall cap,
 * and vertical "Now" elapsed-time hairline needle.
 */
@Composable
fun QuotaRunwayBar(
    usedFraction: Double,
    projectedEndUsedFraction: Double?,
    elapsedFraction: Double?,
    tint: Color,
    dangerColor: Color,
    barHeight: Dp = 6.dp,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    Canvas(modifier.fillMaxWidth().height(barHeight + 6.dp)) {
        val w = size.width
        val bh = barHeight.toPx()
        val topY = 3.dp.toPx()
        val radius = CornerRadius(bh / 2f, bh / 2f)

        // 1. Neutral track
        drawRoundRect(c.textTertiary.copy(alpha = 0.14f), Offset(0f, topY), Size(w, bh), radius)

        val used = usedFraction.toFloat().coerceIn(0f, 1f)
        val proj = projectedEndUsedFraction?.toFloat()?.coerceIn(used, 1f)

        // 2. Projected extension zone with 45° diagonal hatch
        if (proj != null && proj > used + 0.005f) {
            val x0 = w * used
            val x1 = w * proj
            val segW = x1 - x0
            drawRoundRect(tint.copy(alpha = 0.11f), Offset(x0, topY), Size(segW, bh), radius)
            clipRect(left = x0, top = topY, right = x1, bottom = topY + bh) {
                val step = 5.dp.toPx()
                val stroke = 1.1.dp.toPx()
                val lines = Path()
                var hx = x0 - bh
                while (hx < x1 + bh) {
                    lines.moveTo(hx, topY + bh)
                    lines.lineTo(hx + bh, topY)
                    hx += step
                }
                // in one go: whatever moves beside the bars draws them again in every frame
                drawPath(lines, tint.copy(alpha = 0.42f), style = Stroke(stroke))
            }
        }

        // 3. Solid consumed fill
        if (used > 0.002f) {
            val fillW = (w * used).coerceAtLeast(4.dp.toPx())
            drawRoundRect(tint, Offset(0f, topY), Size(fillW, bh), radius)
        }

        // 4. Right-edge danger wall cap when projected to exceed 100%
        if (projectedEndUsedFraction != null && projectedEndUsedFraction > 1.001) {
            val capW = 2.5.dp.toPx()
            drawRoundRect(dangerColor, Offset(w - capW, topY), Size(capW, bh), CornerRadius(capW / 2f, capW / 2f))
        }

        // 5. Vertical "Now" elapsed-time hairline needle
        if (elapsedFraction != null && elapsedFraction in 0.01..0.99) {
            val nx = w * elapsedFraction.toFloat()
            drawLine(c.bgRaised.copy(alpha = 0.9f), Offset(nx, 0f), Offset(nx, size.height), strokeWidth = 3.2.dp.toPx())
            drawLine(c.textPrimary.copy(alpha = 0.72f), Offset(nx, 0.5.dp.toPx()), Offset(nx, size.height - 0.5.dp.toPx()), strokeWidth = 1.5.dp.toPx())
        }
    }
}

/** What the window is heading for: "Est. empty 16:40 (in 2h 5m)", "Est. 31% left at reset (≈ $6.2)" … */
@Composable
fun runwayOutcomeText(w: QuotaWindowForecast, nowMs: Long): String = when (val o = w.outcome) {
    QuotaForecastOutcome.Resetting -> stringResource(Res.string.quota_resetting)
    is QuotaForecastOutcome.Exhausted -> stringResource(Res.string.runway_exhausted)
    is QuotaForecastOutcome.Idle -> stringResource(Res.string.runway_full_capacity)
    is QuotaForecastOutcome.WarmingUp -> stringResource(Res.string.runway_warming_up, (o.usedFraction * 100.0).roundToInt())
    is QuotaForecastOutcome.Depleting -> stringResource(
        Res.string.runway_est_empty,
        formatClockRelative(o.atMs, nowMs),
        formatForecastDuration(o.inSeconds),
    )
    is QuotaForecastOutcome.Surviving -> stringResource(
        Res.string.runway_est_surviving,
        (o.remainingFraction * 100.0).roundToInt(),
        ForecastFormat.capUsd(o.remainingUsd),
    )
    is QuotaForecastOutcome.LedgerOnly -> {
        if (o.windowSpendUsd <= 0.001) stringResource(Res.string.runway_ledger_idle)
        else stringResource(Res.string.runway_ledger_spend, UsageFormat.usd(o.windowSpendUsd), ForecastFormat.capUsd(o.capUsd))
    }
}

/** "Resets in 2h 5m", or the rolling window a ledger-only one covers. */
@Composable
fun runwayResetCaption(w: QuotaWindowForecast): String {
    if (!w.hasLiveQuota) {
        return when (w.window) {
            "5h" -> stringResource(Res.string.runway_rolling_5h)
            "weekly" -> stringResource(Res.string.runway_rolling_7d)
            else -> w.fullWindowLabel()
        }
    }
    val rem = w.timeRemainingSeconds
    return if (rem != null && rem > 0.0) stringResource(Res.string.runway_resets_in, formatForecastDuration(rem))
    else ""
}

/** The window's burn: "$2.40/h · 12%/h · 1.30×", or null while nothing burns. */
@Composable
fun runwayVelocityLine(w: QuotaWindowForecast): String? {
    val usdRate = w.burnUsdPerUnit ?: return null
    if (usdRate <= 0.001) return null
    val unit = stringResource(if (w.isDailyUnit) Res.string.runway_unit_day else Res.string.runway_unit_hour)
    val parts = mutableListOf(UsageFormat.usd(usdRate) + unit)
    w.burnPctPerUnit?.takeIf { it > 0.05 }?.let { parts += ForecastFormat.pctRate(it, unit) }
    w.paceRatio?.takeIf { it > 0.01 }?.let { parts += ForecastFormat.pace(it) }
    return parts.joinToString(" · ")
}

/** A small capsule tag ("Pro", "Ledger", "CLI"). */
@Composable
fun SmallTag(text: String, ink: Color, bg: Color) {
    Box(Modifier.clip(LeashShapes.capsule).background(bg).padding(horizontal = 6.dp, vertical = 2.dp)) {
        Text(text, style = Leash.type.caption2.medium(), color = ink, maxLines = 1)
    }
}
