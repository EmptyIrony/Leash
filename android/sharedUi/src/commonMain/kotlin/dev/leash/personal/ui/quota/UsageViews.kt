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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.cacheHitRate
import dev.leash.personal.core.id
import dev.leash.personal.core.protocol.UsageCostSource
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.bold
import dev.leash.personal.ui.design.components.Hairline
import dev.leash.personal.ui.design.components.RaisedCard
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.debrief_button
import dev.leash.personal.ui.res.usage_all_agents
import dev.leash.personal.ui.res.usage_api_equiv_note
import dev.leash.personal.ui.res.usage_by_agent
import dev.leash.personal.ui.res.usage_by_model
import dev.leash.personal.ui.res.usage_cache_pct
import dev.leash.personal.ui.res.usage_cli_tag
import dev.leash.personal.ui.res.usage_empty_detail
import dev.leash.personal.ui.res.usage_empty_title
import dev.leash.personal.ui.res.usage_exact_and_est
import dev.leash.personal.ui.res.usage_external_cli
import dev.leash.personal.ui.res.usage_loading
import dev.leash.personal.ui.res.usage_model_sub
import dev.leash.personal.ui.res.usage_period_30d
import dev.leash.personal.ui.res.usage_period_7d
import dev.leash.personal.ui.res.usage_period_all
import dev.leash.personal.ui.res.usage_period_month
import dev.leash.personal.ui.res.usage_period_today
import dev.leash.personal.ui.res.usage_source_est
import dev.leash.personal.ui.res.usage_source_exact
import dev.leash.personal.ui.res.usage_source_mixed
import dev.leash.personal.ui.res.usage_source_unpriced
import dev.leash.personal.ui.res.usage_tokens_cache_read
import dev.leash.personal.ui.res.usage_tokens_cache_write
import dev.leash.personal.ui.res.usage_tokens_input
import dev.leash.personal.ui.res.usage_tokens_output
import dev.leash.personal.ui.res.usage_tokens_turns
import dev.leash.personal.ui.res.usage_unpriced_notice
import dev.leash.personal.ui.res.usage_vs_30d
import dev.leash.personal.ui.res.usage_vs_7d
import dev.leash.personal.ui.res.usage_vs_window
import dev.leash.personal.ui.res.usage_vs_yesterday
import kotlin.math.roundToInt
import org.jetbrains.compose.resources.stringResource

// The cards of the usage dashboard (ios UsageViews.swift IOSUsageContentView); the screen fetches the report and lays them out.

/** The period's name on the period picker: "Today", "7D". */
@Composable
fun UsagePeriod.shortLabel(): String = when (this) {
    UsagePeriod.Today -> stringResource(Res.string.usage_period_today)
    UsagePeriod.Days7 -> stringResource(Res.string.usage_period_7d)
    UsagePeriod.Days30 -> stringResource(Res.string.usage_period_30d)
    UsagePeriod.Month -> stringResource(Res.string.usage_period_month)
    UsagePeriod.All -> stringResource(Res.string.usage_period_all)
}

/** "vs yesterday", "vs prior 7d" beside a change in cost; empty for All. */
@Composable
fun UsagePeriod.comparisonCaption(): String = when (this) {
    UsagePeriod.Today -> stringResource(Res.string.usage_vs_yesterday)
    UsagePeriod.Days7 -> stringResource(Res.string.usage_vs_7d)
    UsagePeriod.Days30 -> stringResource(Res.string.usage_vs_30d)
    UsagePeriod.Month -> stringResource(Res.string.usage_vs_window)
    UsagePeriod.All -> ""
}

/** Where a model's cost comes from: "Exact", "Est.", "Mixed", "Unpriced". */
@Composable
fun costSourceBadge(source: UsageCostSource): String = when (source) {
    UsageCostSource.Reported -> stringResource(Res.string.usage_source_exact)
    UsageCostSource.Mixed -> stringResource(Res.string.usage_source_mixed)
    UsageCostSource.Unpriced -> stringResource(Res.string.usage_source_unpriced)
    UsageCostSource.Estimated -> stringResource(Res.string.usage_source_est)
}

/** "All Agents" and a chip per agent, scrolling sideways; [selected] null is all of them. */
@Composable
fun UsageAgentFilter(agents: List<AgentInfo>, selected: String?, onSelect: (String?) -> Unit) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    Row(
        Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        UsageAgentChip(
            label = stringResource(Res.string.usage_all_agents),
            selected = selected == null,
            tint = c.accent,
            onClick = { haptics.touch(Haptic.Selection); onSelect(null) },
        )
        agents.forEach { a ->
            UsageAgentChip(
                label = a.label,
                selected = selected == a.id,
                tint = c.agentTint(a.id),
                leading = { AgentIcon(a.id, 13.dp) },
                onClick = { haptics.touch(Haptic.Selection); onSelect(a.id) },
            )
        }
    }
}

/** Shown while the first report of a period loads. */
@Composable
fun UsageLoadingRow() {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().padding(vertical = 24.dp),
        horizontalArrangement = Arrangement.Center,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Spinner(size = 18.dp)
        Spacer(Modifier.size(10.dp))
        Text(stringResource(Res.string.usage_loading), style = Leash.type.subheadline, color = c.textSecondary)
    }
}

/** Why the report could not be read, worded by the screen. */
@Composable
fun UsageErrorCard(text: String) {
    val c = Leash.colors
    RaisedCard {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(LeashIcons.warning, null, Modifier.size(18.dp), tint = c.attention)
            Text(text, style = Leash.type.footnote, color = c.textSecondary)
        }
    }
}

/**
 * The period's total: equivalent USD and the change against the period before, the Debrief button, tokens and turns with the
 * cache hit rate, where the figure comes from, and the four token kinds.
 */
@Composable
fun UsageSummaryCard(report: UsageReport, period: UsagePeriod, onOpenDebrief: (UsagePeriod) -> Unit) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    val t = report.totals
    RaisedCard {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(
                    UsageFormat.usd(t.costUsd),
                    style = Leash.type.largeTitle.bold().tabular().copy(fontSize = 32.sp),
                    color = c.textPrimary,
                )
                val delta = UsageFormat.delta(t.costUsd, report.previous?.costUsd)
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
                        onOpenDebrief(period.debriefPeriod)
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
                Text(stringResource(Res.string.debrief_button), style = Leash.type.footnote.semibold(), color = c.accent)
            }
        }

        // Subtitle: tokens, turns, cache hit badge
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                stringResource(Res.string.usage_tokens_turns, UsageFormat.compactTokens(t.totalTokens), t.turns),
                style = Leash.type.footnote.tabular(),
                color = c.textSecondary,
                modifier = Modifier.weight(1f),
            )
            t.cacheHitRate?.let { rate ->
                val pct = (rate * 100.0).roundToInt()
                SmallTag(
                    stringResource(Res.string.usage_cache_pct, pct),
                    ink = if (pct >= 50) c.success else c.textSecondary,
                    bg = if (pct >= 50) c.success.copy(alpha = 0.14f) else c.hairline,
                )
            }
        }

        // Provenance caption
        val provenance = when (t.provenance) {
            UsageProvenance.ExternalCli -> stringResource(Res.string.usage_external_cli, UsageFormat.usd(t.externalCostUsd), t.externalTurns)
            UsageProvenance.ExactAndEstimated -> stringResource(Res.string.usage_exact_and_est, UsageFormat.usd(t.reportedCostUsd), UsageFormat.usd(t.estimatedCostUsd))
            UsageProvenance.ApiEquivalent -> stringResource(Res.string.usage_api_equiv_note)
        }
        Text(provenance, style = Leash.type.caption, color = c.textTertiary)

        Hairline()

        // 4-column token breakdown
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            TokenStatColumn(stringResource(Res.string.usage_tokens_input), UsageFormat.compactTokens(t.inputTokens), Modifier.weight(1f))
            TokenStatColumn(stringResource(Res.string.usage_tokens_cache_read), UsageFormat.compactTokens(t.cachedReadTokens), Modifier.weight(1f))
            TokenStatColumn(stringResource(Res.string.usage_tokens_cache_write), UsageFormat.compactTokens(t.cachedWriteTokens), Modifier.weight(1f))
            TokenStatColumn(stringResource(Res.string.usage_tokens_output), UsageFormat.compactTokens(t.outputTokens), Modifier.weight(1f))
        }
    }
}

/** Cost per agent, each with a bar against the most expensive one. */
@Composable
fun UsageByAgentCard(report: UsageReport) {
    val c = Leash.colors
    RaisedCard {
        Text(stringResource(Res.string.usage_by_agent), style = Leash.type.subheadline.semibold(), color = c.textPrimary)
        val maxCost = report.byAgent.maxOfOrNull { it.costUsd }?.coerceAtLeast(0.0001) ?: 1.0
        report.byAgent.forEach { row ->
            Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    AgentIcon(row.id, 15.dp)
                    Text(row.label, style = Leash.type.footnote.medium(), color = c.textPrimary)
                    if (row.externalTurns > 0) SmallTag(stringResource(Res.string.usage_cli_tag), c.textSecondary, c.hairline)
                    Spacer(Modifier.weight(1f))
                    Text(UsageFormat.compactTokens(row.totalTokens), style = Leash.type.caption.tabular(), color = c.textTertiary)
                    Text(UsageFormat.usd(row.costUsd), style = Leash.type.footnote.semibold().tabular(), color = c.textPrimary)
                }
                CapacityBar(row.costUsd / maxCost, c.agentTint(row.id))
            }
        }
    }
}

/** Cost per model, with where its price comes from and its tokens. */
@Composable
fun UsageByModelCard(report: UsageReport) {
    val c = Leash.colors
    RaisedCard {
        Text(stringResource(Res.string.usage_by_model), style = Leash.type.subheadline.semibold(), color = c.textPrimary)
        report.byModel.forEachIndexed { idx, row ->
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
                            Res.string.usage_model_sub,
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

/** The models the bridge has no price for, and where to add one. */
@Composable
fun UsageUnpricedNotice(models: List<String>) {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Icon(LeashIcons.info, null, Modifier.size(14.dp).padding(top = 1.dp), tint = c.textTertiary)
        Text(
            stringResource(Res.string.usage_unpriced_notice, models.joinToString(", ")),
            style = Leash.type.caption,
            color = c.textTertiary,
        )
    }
}

/** No turns recorded in the period yet. */
@Composable
fun UsageEmptyCard() {
    val c = Leash.colors
    RaisedCard {
        Text(stringResource(Res.string.usage_empty_title), style = Leash.type.subheadline.semibold(), color = c.textPrimary)
        Text(stringResource(Res.string.usage_empty_detail), style = Leash.type.footnote, color = c.textSecondary)
    }
}
