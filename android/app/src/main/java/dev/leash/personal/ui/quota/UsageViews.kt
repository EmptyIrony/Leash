package dev.leash.personal.ui.quota

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.QuotaWindowForecast
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.cacheHitRate
import dev.leash.personal.core.id
import dev.leash.personal.core.protocol.UsageCostSource
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.text.problemText
import dev.leash.personal.text.res
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.bold
import dev.leash.personal.ui.design.components.Hairline
import dev.leash.personal.ui.design.components.RaisedCard
import dev.leash.personal.ui.design.components.SegmentedControl
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular
import kotlin.math.roundToInt
import kotlinx.coroutines.launch

@Composable
private fun UsagePeriod.shortLabel(): String = when (this) {
    UsagePeriod.Today -> stringResource(R.string.usage_period_today)
    UsagePeriod.Days7 -> stringResource(R.string.usage_period_7d)
    UsagePeriod.Days30 -> stringResource(R.string.usage_period_30d)
    UsagePeriod.Month -> stringResource(R.string.usage_period_month)
    UsagePeriod.All -> stringResource(R.string.usage_period_all)
}

@Composable
private fun UsagePeriod.comparisonCaption(): String = when (this) {
    UsagePeriod.Today -> stringResource(R.string.usage_vs_yesterday)
    UsagePeriod.Days7 -> stringResource(R.string.usage_vs_7d)
    UsagePeriod.Days30 -> stringResource(R.string.usage_vs_30d)
    UsagePeriod.Month -> stringResource(R.string.usage_vs_window)
    UsagePeriod.All -> ""
}

@Composable
private fun costSourceBadge(source: UsageCostSource): String = when (source) {
    UsageCostSource.Reported -> stringResource(R.string.usage_source_exact)
    UsageCostSource.Mixed -> stringResource(R.string.usage_source_mixed)
    UsageCostSource.Unpriced -> stringResource(R.string.usage_source_unpriced)
    UsageCostSource.Estimated -> stringResource(R.string.usage_source_est)
}

/**
 * Full SQLite usage ledger dashboard mirroring iOS `IOSUsageContentView` (`UsageViews.swift`).
 */
@Composable
fun UsageContentView(
    model: AppModel,
    period: UsagePeriod,
    onPeriodChange: (UsagePeriod) -> Unit,
    onOpenDebrief: (UsagePeriod) -> Unit,
) {
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()
    var selectedAgent by remember { mutableStateOf<String?>(null) }
    var report by remember { mutableStateOf<UsageReport?>(state.usageReports[period]) }
    var reportAgent by remember { mutableStateOf<String?>(null) }
    var calibrating by remember { mutableStateOf<QuotaWindowForecast?>(null) }

    // Fetch report whenever period, agent filter, usageVersion, or quotas change (race-guarded)
    LaunchedEffect(period, selectedAgent, state.usageVersion, state.quotas.size) {
        val targetPeriod = period
        val targetAgent = selectedAgent
        if (targetAgent == null) {
            state.usageReports[targetPeriod]?.let {
                report = it
                reportAgent = null
            }
        }
        val fetched = model.refreshUsage(targetPeriod, targetAgent)
        if (fetched != null && period == targetPeriod && selectedAgent == targetAgent) {
            report = fetched
            reportAgent = targetAgent
        }
    }

    val activeReport = if (reportAgent == selectedAgent && report?.period == period) report else null

    Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
        // 1. Period segmented control
        val periods = UsagePeriod.entries
        SegmentedControl(
            options = periods.map { it.shortLabel() },
            selected = periods.indexOf(period).coerceAtLeast(0),
            onSelect = { onPeriodChange(periods[it]) },
            modifier = Modifier.fillMaxWidth(),
        )

        // 2. Agent filter chips when multiple agents exist
        if (state.agents.size > 1) {
            Row(
                Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                UsageAgentChip(
                    label = stringResource(R.string.usage_all_agents),
                    selected = selectedAgent == null,
                    tint = c.accent,
                    onClick = { haptics.touch(Haptic.Selection); selectedAgent = null },
                )
                state.agents.forEach { a ->
                    UsageAgentChip(
                        label = a.label,
                        selected = selectedAgent == a.id,
                        tint = c.agentTint(a.id),
                        leading = { AgentIcon(a.id, 13.dp) },
                        onClick = { haptics.touch(Haptic.Selection); selectedAgent = a.id },
                    )
                }
            }
        }

        // 3. Loading / Error / Data
        val err = state.usageError
        if (activeReport == null && state.usageLoading) {
            Row(
                Modifier.fillMaxWidth().padding(vertical = 24.dp),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Spinner(size = 18.dp)
                Spacer(Modifier.size(10.dp))
                Text(stringResource(R.string.usage_loading), style = Leash.type.subheadline, color = c.textSecondary)
            }
        } else if (activeReport == null && err != null) {
            RaisedCard {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(LeashIcons.warning, null, Modifier.size(18.dp), tint = c.attention)
                    Text(res().problemText(err), style = Leash.type.footnote, color = c.textSecondary)
                }
            }
        } else if (activeReport != null && activeReport.totals.turns > 0) {
            val t = activeReport.totals

            // 3a. Summary Card + Debrief button
            RaisedCard {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(
                            UsageFormat.usd(t.costUsd),
                            style = Leash.type.largeTitle.bold().tabular().copy(fontSize = 32.sp),
                            color = c.textPrimary,
                        )
                        val delta = UsageFormat.delta(t.costUsd, activeReport.previous?.costUsd)
                        val comp = period.comparisonCaption()
                        if (delta != null && comp.isNotEmpty()) {
                            Text(
                                "${delta.first} $comp",
                                style = Leash.type.caption.medium().tabular(),
                                color = if (delta.second) c.attention else c.success,
                            )
                        }
                    }
                    // Debrief capsule button
                    Row(
                        Modifier
                            .pressable(scale = PressScale.Compact) {
                                haptics.touch(Haptic.Light)
                                onOpenDebrief(if (period == UsagePeriod.Today) UsagePeriod.Today else UsagePeriod.Days7)
                            }
                            .heightIn(min = 34.dp)
                            .clip(LeashShapes.capsule)
                            .background(c.accent.copy(alpha = 0.14f))
                            .border(0.8.dp, c.accent.copy(alpha = 0.35f), LeashShapes.capsule)
                            .padding(horizontal = 12.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Icon(LeashIcons.sparkles, null, Modifier.size(14.dp), tint = c.accent)
                        Text(stringResource(R.string.debrief_button), style = Leash.type.footnote.semibold(), color = c.accent)
                    }
                }

                // Subtitle: tokens, turns, cache hit badge
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        stringResource(R.string.usage_tokens_turns, UsageFormat.compactTokens(t.totalTokens), t.turns),
                        style = Leash.type.footnote.tabular(),
                        color = c.textSecondary,
                        modifier = Modifier.weight(1f),
                    )
                    t.cacheHitRate?.let { rate ->
                        val pct = (rate * 100.0).roundToInt()
                        SmallTag(
                            stringResource(R.string.telemetry_cache_pct, pct),
                            ink = if (pct >= 50) c.success else c.textSecondary,
                            bg = if (pct >= 50) c.success.copy(alpha = 0.14f) else c.hairline,
                        )
                    }
                }

                // Provenance caption
                val provenance = when {
                    t.externalTurns > 0 -> stringResource(R.string.usage_external_cli, UsageFormat.usd(t.externalCostUsd), t.externalTurns)
                    t.reportedCostUsd > 0.001 && t.estimatedCostUsd > 0.001 ->
                        stringResource(R.string.usage_exact_and_est, UsageFormat.usd(t.reportedCostUsd), UsageFormat.usd(t.estimatedCostUsd))
                    else -> stringResource(R.string.usage_api_equiv_note)
                }
                Text(provenance, style = Leash.type.caption, color = c.textTertiary)

                Hairline()

                // 4-column token breakdown
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    TokenStatColumn(stringResource(R.string.usage_input), UsageFormat.compactTokens(t.inputTokens), Modifier.weight(1f))
                    TokenStatColumn(stringResource(R.string.usage_cache_read), UsageFormat.compactTokens(t.cachedReadTokens), Modifier.weight(1f))
                    TokenStatColumn(stringResource(R.string.usage_cache_write), UsageFormat.compactTokens(t.cachedWriteTokens), Modifier.weight(1f))
                    TokenStatColumn(stringResource(R.string.usage_output), UsageFormat.compactTokens(t.outputTokens), Modifier.weight(1f))
                }
            }

            // 3b. Quota Value & Runway Card
            QuotaRunwayCard(
                report = activeReport,
                quotas = state.quotas,
                agents = state.agents,
                drafts = state.quotaBudgetDrafts,
                selectedAgent = selectedAgent,
                onCalibrate = { calibrating = it },
            )

            // 3c. Interactive Stacked Bar Chart
            if (activeReport.buckets.isNotEmpty()) {
                UsageBarChartCard(
                    buckets = activeReport.buckets,
                    agentOrder = activeReport.byAgent.map { it.id },
                    agentLabels = activeReport.byAgent.associate { it.id to it.label },
                    showLegend = activeReport.byAgent.size > 1 && selectedAgent == null,
                )
            }

            // 3d. By Agent Breakdown
            if (activeReport.byAgent.isNotEmpty() && selectedAgent == null) {
                RaisedCard {
                    Text(stringResource(R.string.usage_by_agent), style = Leash.type.subheadline.semibold(), color = c.textPrimary)
                    val maxCost = activeReport.byAgent.maxOfOrNull { it.costUsd }?.coerceAtLeast(0.0001) ?: 1.0
                    activeReport.byAgent.forEach { row ->
                        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                AgentIcon(row.id, 15.dp)
                                Text(row.label, style = Leash.type.footnote.medium(), color = c.textPrimary)
                                if (row.externalTurns > 0) SmallTag("CLI", c.textSecondary, c.hairline)
                                Spacer(Modifier.weight(1f))
                                Text(UsageFormat.compactTokens(row.totalTokens), style = Leash.type.caption.tabular(), color = c.textTertiary)
                                Text(UsageFormat.usd(row.costUsd), style = Leash.type.footnote.semibold().tabular(), color = c.textPrimary)
                            }
                            CapacityBar(row.costUsd / maxCost, c.agentTint(row.id))
                        }
                    }
                }
            }

            // 3e. By Model Breakdown
            if (activeReport.byModel.isNotEmpty()) {
                RaisedCard {
                    Text(stringResource(R.string.usage_by_model), style = Leash.type.subheadline.semibold(), color = c.textPrimary)
                    activeReport.byModel.forEachIndexed { idx, row ->
                        if (idx > 0) Hairline()
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            AgentIcon(row.agent, 14.dp)
                            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                    Text(row.model, style = Leash.type.footnote.medium(), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                                    SmallTag(costSourceBadge(row.costSource), c.textSecondary, c.hairline)
                                }
                                Text(
                                    stringResource(
                                        R.string.usage_model_sub,
                                        UsageFormat.compactTokens(row.inputTokens),
                                        UsageFormat.compactTokens(row.cachedReadTokens),
                                        UsageFormat.compactTokens(row.outputTokens),
                                        row.turns,
                                    ),
                                    style = Leash.type.caption2.tabular(),
                                    color = c.textTertiary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                            Text(UsageFormat.usd(row.costUsd), style = Leash.type.footnote.semibold().tabular(), color = c.textPrimary)
                        }
                    }
                }
            }

            // 3f. Unpriced models notice
            if (t.unpricedModels.isNotEmpty()) {
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    Icon(LeashIcons.info, null, Modifier.size(14.dp).padding(top = 1.dp), tint = c.textTertiary)
                    Text(
                        stringResource(R.string.usage_unpriced_notice, t.unpricedModels.joinToString(", ")),
                        style = Leash.type.caption,
                        color = c.textTertiary,
                    )
                }
            }
        } else {
            // Empty usage state (still show Quota Runway Card if live quota exists)
            RaisedCard {
                Text(stringResource(R.string.usage_empty_title), style = Leash.type.subheadline.semibold(), color = c.textPrimary)
                Text(stringResource(R.string.usage_empty_detail), style = Leash.type.footnote, color = c.textSecondary)
            }
            QuotaRunwayCard(
                report = null,
                quotas = state.quotas,
                agents = state.agents,
                drafts = state.quotaBudgetDrafts,
                selectedAgent = selectedAgent,
                onCalibrate = { calibrating = it },
            )
        }
    }

    calibrating?.let { win ->
        QuotaCapCalibrationSheet(
            window = win,
            onPreview = { adj -> model.previewQuotaBudget(win.id, adj) },
            onCommit = { adj -> scope.launch { model.commitQuotaBudget(win.id, adj) } },
            onDismiss = { calibrating = null },
        )
    }
}
