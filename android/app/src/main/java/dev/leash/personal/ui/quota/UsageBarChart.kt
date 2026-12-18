package dev.leash.personal.ui.quota

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGesturesAfterLongPress
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.R
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.protocol.UsageBucket
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.RaisedCard
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular
import kotlin.math.max

@Composable
internal fun UsageAgentChip(
    label: String,
    selected: Boolean,
    tint: Color,
    onClick: () -> Unit,
    leading: (@Composable () -> Unit)? = null,
) {
    val c = Leash.colors
    Row(
        Modifier
            .pressable(scale = PressScale.Compact, onClick = onClick)
            .heightIn(min = 32.dp)
            .clip(LeashShapes.capsule)
            .background(if (selected) tint.copy(alpha = 0.16f) else c.bgRaised)
            .border(1.dp, if (selected) tint.copy(alpha = 0.50f) else c.hairline, LeashShapes.capsule)
            .padding(horizontal = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        leading?.invoke()
        Text(label, style = if (selected) Leash.type.footnote.medium() else Leash.type.footnote, color = if (selected) c.textPrimary else c.textSecondary)
    }
}

@Composable
internal fun TokenStatColumn(label: String, value: String, modifier: Modifier = Modifier) {
    val c = Leash.colors
    Column(modifier, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(label, style = Leash.type.caption2, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(value, style = Leash.type.footnote.semibold().tabular(), color = c.textPrimary, maxLines = 1)
    }
}

/**
 * Interactive stacked per-agent bar chart mirroring iOS `UsageBarChart`:
 * Tap toggles selection; long-press + drag scrubs smoothly across columns without fighting vertical scrolling.
 */
@Composable
internal fun UsageBarChartCard(
    buckets: List<UsageBucket>,
    agentOrder: List<String>,
    agentLabels: Map<String, String>,
    showLegend: Boolean,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    var selectedIdx by remember(buckets) { mutableIntStateOf(-1) }
    val peak = remember(buckets) { buckets.maxOfOrNull { it.costUsd } ?: 0.0 }
    val active = buckets.getOrNull(selectedIdx)
    val order = remember(agentOrder, buckets) {
        val base = agentOrder.ifEmpty { buckets.flatMap { it.byAgent.keys }.distinct() }
        base.ifEmpty { listOf("agy") }
    }
    val tintMap = order.associateWith { c.agentTint(it) }

    RaisedCard {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            if (active != null) {
                Text(
                    "${active.label}  ${UsageFormat.usd(active.costUsd)} · ${UsageFormat.compactTokens(active.totalTokens)} tok · ${active.turns}t",
                    style = Leash.type.caption.medium().tabular(),
                    color = c.accent,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
            } else {
                Text(
                    stringResource(R.string.usage_chart_title),
                    style = Leash.type.footnote.semibold(),
                    color = c.textPrimary,
                    modifier = Modifier.weight(1f),
                )
                Text(
                    stringResource(R.string.usage_chart_peak, UsageFormat.usd(peak)),
                    style = Leash.type.caption2.tabular(),
                    color = c.textTertiary,
                )
            }
        }

        Canvas(
            Modifier
                .fillMaxWidth()
                .height(110.dp)
                .pointerInput(buckets) {
                    detectTapGestures { offset ->
                        if (buckets.isEmpty()) return@detectTapGestures
                        val idx = ((offset.x / size.width.toFloat()) * buckets.size).toInt().coerceIn(0, buckets.lastIndex)
                        selectedIdx = if (selectedIdx == idx) -1 else idx
                        haptics.touch(Haptic.Selection)
                    }
                }
                .pointerInput(buckets) {
                    detectDragGesturesAfterLongPress(
                        onDragStart = { offset ->
                            if (buckets.isEmpty()) return@detectDragGesturesAfterLongPress
                            val idx = ((offset.x / size.width.toFloat()) * buckets.size).toInt().coerceIn(0, buckets.lastIndex)
                            selectedIdx = idx
                            haptics.touch(Haptic.Selection)
                        },
                        onDrag = { change, _ ->
                            if (buckets.isEmpty()) return@detectDragGesturesAfterLongPress
                            val idx = ((change.position.x / size.width.toFloat()) * buckets.size).toInt().coerceIn(0, buckets.lastIndex)
                            if (idx != selectedIdx) {
                                selectedIdx = idx
                                haptics.touch(Haptic.Selection)
                            }
                        },
                        onDragEnd = {},
                        onDragCancel = {},
                    )
                }
        ) {
            val n = buckets.size
            if (n == 0) return@Canvas
            val gap = (if (n > 20) 2.dp else 5.dp).toPx()
            val barW = ((size.width - gap * (n - 1)) / n).coerceAtLeast(2f)
            val safePeak = max(peak, 0.0001)
            val rad = CornerRadius(minOf(barW / 2f, 3.dp.toPx()), minOf(barW / 2f, 3.dp.toPx()))

            // Baseline
            drawLine(c.hairline, Offset(0f, size.height - 1f), Offset(size.width, size.height - 1f), strokeWidth = 1f)

            buckets.forEachIndexed { idx, bucket ->
                val x = idx * (barW + gap)
                val dimmed = selectedIdx >= 0 && selectedIdx != idx
                val alphaMul = if (dimmed) 0.35f else 1f
                if (bucket.costUsd <= 0.0) {
                    drawRoundRect(c.hairline, Offset(x, size.height - 2.dp.toPx()), Size(barW, 2.dp.toPx()), rad)
                    return@forEachIndexed
                }
                var bottomY = size.height
                val totalH = ((bucket.costUsd / safePeak).toFloat() * (size.height - 4.dp.toPx())).coerceAtLeast(3.dp.toPx())
                val agentSum = bucket.byAgent.values.sum()
                if (agentSum > 0.0) {
                    for (aid in order) {
                        val v = bucket.byAgent[aid] ?: 0.0
                        if (v <= 0.0) continue
                        val segH = (v / agentSum).toFloat() * totalH
                        val topY = bottomY - segH
                        val color = (tintMap[aid] ?: c.accent).copy(alpha = alphaMul)
                        drawRoundRect(color, Offset(x, topY), Size(barW, segH.coerceAtLeast(1.5f)), rad)
                        bottomY = topY
                    }
                } else {
                    drawRoundRect(c.accent.copy(alpha = alphaMul), Offset(x, size.height - totalH), Size(barW, totalH), rad)
                }
            }
        }

        // Sparse X-axis labels (up to 5 ticks)
        val tickIndices = remember(buckets.size) {
            val n = buckets.size
            when {
                n <= 5 -> (0 until n).toList()
                else -> {
                    val stride = max(1, (n - 1) / 4)
                    val list = mutableListOf<Int>()
                    var i = 0
                    while (i < n - 1) { list += i; i += stride }
                    if (list.lastOrNull() != n - 1) list += n - 1
                    list
                }
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            tickIndices.forEach { idx ->
                Text(buckets[idx].label, style = Leash.type.caption2.tabular(), color = c.textTertiary, maxLines = 1)
            }
        }

        // Legend row
        if (showLegend) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                order.forEach { aid ->
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Box(Modifier.size(7.dp).clip(CircleShape).background(tintMap[aid] ?: c.accent))
                        Text(agentLabels[aid] ?: aid, style = Leash.type.caption2, color = c.textSecondary)
                    }
                }
            }
        }
    }
}
