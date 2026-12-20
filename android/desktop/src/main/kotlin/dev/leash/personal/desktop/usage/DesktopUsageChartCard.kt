package dev.leash.personal.desktop.usage

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.protocol.UsageBucket
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.usage_chart_cost_title
import dev.leash.personal.desktop.res.usage_chart_hover
import dev.leash.personal.desktop.res.usage_chart_tokens_title
import dev.leash.personal.desktop.res.usage_metric_cost
import dev.leash.personal.desktop.res.usage_metric_tokens
import dev.leash.personal.desktop.team.TeamTabsPicker
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.quota.UsageChartMetric
import dev.leash.personal.ui.quota.UsageDesk
import kotlin.math.roundToLong
import org.jetbrains.compose.resources.stringResource

private val CHART_HEIGHT = 176.dp
private val Y_AXIS = 56.dp

/**
 * The workspace's stacked bar chart (ios MacUsageChartCard): dashed reference lines at the top and the middle, the y-axis on
 * the trailing side, Cost or Tokens, and a hovered bar's date, cost, tokens, turns and per-agent split in the header.
 */
@Composable
fun DesktopUsageChartCard(report: UsageReport, agentOrder: List<String>, agentLabels: Map<String, String>, showAgentLegend: Boolean) {
    val c = Leash.colors
    var metric by remember { mutableStateOf(UsageChartMetric.Cost) }
    var hoveredId by remember(report.period) { mutableStateOf<String?>(null) }
    val buckets = report.buckets
    val maxValue = UsageDesk.chartMax(buckets, metric)
    val hovered = buckets.firstOrNull { it.key == hoveredId }

    Column(Modifier.fillMaxWidth().usageCard().padding(18.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        // header, or the hovered bar's figures
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            if (hovered != null) {
                Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(hovered.label, style = DeskType.of(13f, FontWeight.SemiBold).tabular(), color = c.textPrimary, maxLines = 1)
                    Text(UsageFormat.usd(hovered.costUsd), style = DeskType.of(13f, FontWeight.Bold).tabular(), color = c.accent, maxLines = 1)
                    Text(
                        stringResource(Res.string.usage_chart_hover, UsageFormat.compactTokens(hovered.totalTokens), hovered.turns),
                        style = DeskType.of(12f).tabular(), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                    val active = UsageDesk.orderedAgents(hovered, agentOrder)
                    if (active.size > 1) active.forEach { aid ->
                        val amount = hovered.byAgent[aid] ?: 0.0
                        if (amount > 0) Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            Box(Modifier.size(6.dp).clip(CircleShape).background(c.agentTint(aid)))
                            Text(UsageFormat.usd(amount), style = DeskType.of(11f).tabular(), color = c.textTertiary, maxLines = 1)
                        }
                    }
                }
            } else {
                Text(
                    stringResource(if (metric == UsageChartMetric.Cost) Res.string.usage_chart_cost_title else Res.string.usage_chart_tokens_title),
                    style = DeskType.of(13f, FontWeight.SemiBold),
                    color = c.textPrimary,
                    modifier = Modifier.weight(1f),
                    maxLines = 1,
                )
            }
            Box(Modifier.width(148.dp)) {
                TeamTabsPicker(
                    listOf(stringResource(Res.string.usage_metric_cost), stringResource(Res.string.usage_metric_tokens)),
                    metric.ordinal,
                ) { metric = UsageChartMetric.entries[it] }
            }
        }

        // the plot
        Box(Modifier.fillMaxWidth().height(CHART_HEIGHT)) {
            GridLines(Modifier.fillMaxSize().padding(end = Y_AXIS))
            Row(Modifier.fillMaxSize()) {
                Row(Modifier.weight(1f).fillMaxHeight(), horizontalArrangement = Arrangement.spacedBy(if (buckets.size > 20) 3.dp else 7.dp)) {
                    buckets.forEach { b ->
                        BarColumn(b, metric, maxValue, buckets.size, agentOrder, hoveredId) { inside ->
                            if (inside) hoveredId = b.key else if (hoveredId == b.key) hoveredId = null
                        }
                    }
                }
                YAxis(metric, maxValue, Modifier.width(Y_AXIS).fillMaxHeight())
            }
        }

        // the x-axis
        if (buckets.isNotEmpty()) Row(Modifier.fillMaxWidth()) {
            Row(Modifier.weight(1f)) {
                buckets.forEachIndexed { idx, b ->
                    val last = idx == buckets.size - 1
                    Text(
                        if (UsageDesk.showsAxisLabel(idx, buckets.size)) b.label else "",
                        style = DeskType.of(10.5f).tabular(),
                        color = if (hoveredId == b.key) c.textPrimary else c.textTertiary,
                        maxLines = 1,
                        softWrap = false,
                        overflow = TextOverflow.Visible,
                        textAlign = if (idx == 0) TextAlign.Start else if (last) TextAlign.End else TextAlign.Center,
                        modifier = Modifier.weight(1f),
                    )
                }
            }
            Spacer(Modifier.width(Y_AXIS))
        }

        if (showAgentLegend && report.byAgent.size > 1) {
            CardRule(color = c.hairline.copy(alpha = c.hairline.alpha * 0.6f))
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
                report.byAgent.forEach { a ->
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Box(Modifier.size(7.5.dp).clip(CircleShape).background(c.agentTint(a.agent)))
                        Text(agentLabels[a.agent] ?: a.label, style = DeskType.of(11.5f, FontWeight.Medium), color = c.textSecondary, maxLines = 1)
                        Text(UsageFormat.usd(a.costUsd), style = DeskType.of(11.5f).tabular(), color = c.textTertiary, maxLines = 1)
                    }
                }
            }
        }
    }
}

/** Dashed lines at the top and the middle, a solid one at zero. */
@Composable
private fun GridLines(modifier: Modifier) {
    val line = Leash.colors.hairline
    Canvas(modifier) {
        val stroke = 0.75.dp.toPx()
        val dash = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 4.dp.toPx()))
        val dashed = line.copy(alpha = line.alpha * 0.65f)
        drawLine(dashed, Offset(0f, 0.5f), Offset(size.width, 0.5f), stroke, pathEffect = dash)
        drawLine(dashed, Offset(0f, size.height / 2f), Offset(size.width, size.height / 2f), stroke, pathEffect = dash)
        drawLine(line.copy(alpha = line.alpha * 0.9f), Offset(0f, size.height - stroke / 2f), Offset(size.width, size.height - stroke / 2f), stroke)
    }
}

@Composable
private fun YAxis(metric: UsageChartMetric, maxValue: Double, modifier: Modifier) {
    val c = Leash.colors
    val style = DeskType.of(10.5f).tabular()
    fun label(v: Double) = if (metric == UsageChartMetric.Cost) UsageFormat.usd(v) else UsageFormat.compactTokens(v.roundToLong())
    Column(modifier.padding(start = 8.dp), verticalArrangement = Arrangement.SpaceBetween) {
        Text(label(maxValue), style = style, color = c.textTertiary, maxLines = 1)
        Text(label(maxValue * 0.5), style = style, color = c.textTertiary, maxLines = 1)
        Text(if (metric == UsageChartMetric.Cost) "$0" else "0", style = style, color = c.textTertiary, maxLines = 1)
    }
}

/** One bar: stacked by agent for cost, a single accent bar for tokens, a hairline when empty; hover dims the others. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun androidx.compose.foundation.layout.RowScope.BarColumn(
    bucket: UsageBucket,
    metric: UsageChartMetric,
    maxValue: Double,
    count: Int,
    agentOrder: List<String>,
    hoveredId: String?,
    onHover: (Boolean) -> Unit,
) {
    val c = Leash.colors
    val isHovered = hoveredId == bucket.key
    val lit = hoveredId == null || isHovered
    val value = UsageDesk.value(bucket, metric)
    val ratio = (value / maxValue).coerceIn(0.0, 1.0)
    val usable = CHART_HEIGHT - 6.dp
    val total: Dp = if (value > 0) maxOf(5.dp, usable * ratio.toFloat()) else 2.dp
    val corner = if (count > 20) 2.5.dp else 4.5.dp
    val keys = UsageDesk.orderedAgents(bucket, agentOrder)
    Column(
        Modifier.weight(1f).fillMaxHeight()
            .then(if (isHovered) Modifier.background(c.textTertiary.copy(alpha = 0.06f), ContinuousShape(6.dp)) else Modifier)
            .onPointerEvent(PointerEventType.Enter) { onHover(true) }
            .onPointerEvent(PointerEventType.Exit) { onHover(false) }
            .padding(horizontal = if (count <= 7) 10.dp else 0.dp),
        verticalArrangement = Arrangement.Bottom,
    ) {
        when {
            value <= 0 -> Box(Modifier.fillMaxWidth().height(2.dp).clip(CircleShape).background(c.hairline.copy(alpha = c.hairline.alpha * if (isHovered) 1f else 0.45f)))
            metric == UsageChartMetric.Cost && bucket.costUsd > 0 && keys.isNotEmpty() -> Column(
                Modifier.fillMaxWidth().clip(ContinuousShape(corner)),
                verticalArrangement = Arrangement.spacedBy(0.75.dp),
            ) {
                keys.reversed().forEach { aid ->
                    val share = (bucket.byAgent[aid] ?: 0.0) / bucket.costUsd
                    Box(Modifier.fillMaxWidth().height(maxOf(2.dp, total * share.toFloat())).background(c.agentTint(aid).copy(alpha = if (lit) 0.92f else 0.38f)))
                }
            }
            else -> Box(Modifier.fillMaxWidth().height(total).clip(ContinuousShape(corner)).background(c.accent.copy(alpha = if (lit) 0.88f else 0.36f)))
        }
    }
}
