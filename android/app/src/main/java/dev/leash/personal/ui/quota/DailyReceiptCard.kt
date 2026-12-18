package dev.leash.personal.ui.quota

import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.R
import dev.leash.personal.core.Clock
import dev.leash.personal.core.UsageFormat
import dev.leash.personal.core.cacheHitRate
import dev.leash.personal.core.id
import dev.leash.personal.core.protocol.UsagePeriod
import dev.leash.personal.core.protocol.UsageReport
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.tabular
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

/**
 * Always-dark Holographic Obsidian Orbit Debrief Card (mirrors iOS `IOSDailyReceiptCard.swift`).
 */
@Composable
fun OrbitDebriefCard(
    report: UsageReport?,
    period: UsagePeriod,
    pointerX: Float = 0.22f,
    pointerY: Float = 0.14f,
    showSheen: Boolean = true,
) {
    val reduced = LocalReduceMotion.current
    val shape = ContinuousShape(24.dp)

    // Forced dark obsidian collector palette (boosted contrast inks from commit 742fa91)
    val inkPrimary = Color.White.copy(alpha = 0.96f)
    val inkSecondary = Color.White.copy(alpha = 0.70f)
    val inkMuted = Color.White.copy(alpha = 0.54f)
    val tzInk = Color.White.copy(alpha = 0.48f)
    val emerald = Color(0xFF3DDC84)
    val amber = Color(0xFFFFB340)

    val mvp = report?.byAgent?.maxByOrNull { it.costUsd }
    val mvpAccent = agentDarkAccent(mvp?.id ?: "agy")
    val mvpSecondary = agentDarkSecondary(mvp?.id ?: "agy")

    val now = Clock.now()
    val missionDate = SimpleDateFormat("yyMMdd", Locale.US).format(Date(now))
    val missionCode = "ORB-$missionDate·${if (period == UsagePeriod.Today) "D1" else "7D"}"
    val dateWindow = remember(period, now) {
        val fmt = SimpleDateFormat("MMM d, yyyy", Locale.US)
        if (period == UsagePeriod.Today) "${fmt.format(Date(now)).uppercase(Locale.US)} · 24H"
        else {
            val start = SimpleDateFormat("MMM d", Locale.US).format(Date(now - 6L * 86_400_000L))
            "${start.uppercase(Locale.US)} – ${fmt.format(Date(now)).uppercase(Locale.US)} · 7D"
        }
    }

    val breathe = if (!reduced) {
        val inf = rememberInfiniteTransition(label = "orbBreathe")
        val v by inf.animateFloat(0.75f, 1.0f, infiniteRepeatable(tween(2600), RepeatMode.Reverse), label = "orbAlpha")
        v
    } else 0.9f

    Box(
        Modifier
            .fillMaxWidth()
            .clip(shape)
            .background(
                Brush.linearGradient(
                    listOf(Color(0xFF0A0D18), Color(0xFF0E1224), Color(0xFF070912))
                )
            )
            .border(
                width = 1.2.dp,
                brush = Brush.linearGradient(
                    colors = listOf(
                        mvpAccent.copy(alpha = 0.62f),
                        Color.White.copy(alpha = 0.34f),
                        mvpSecondary.copy(alpha = 0.52f),
                        mvpAccent.copy(alpha = 0.32f),
                    ),
                    start = Offset(pointerX * 600f, pointerY * 400f),
                    end = Offset((1f - pointerX) * 600f, (1f - pointerY) * 800f),
                ),
                shape = shape,
            )
    ) {
        // Ambient glows + 14dp dot-matrix + directional iridescent sheen
        Canvas(Modifier.matchParentSize()) {
            // Dual ambient glows
            drawCircle(
                Brush.radialGradient(listOf(mvpAccent.copy(alpha = 0.22f), Color.Transparent), Offset(size.width * 0.2f, size.height * 0.16f), size.width * 0.72f),
                radius = size.width * 0.72f,
                center = Offset(size.width * 0.2f, size.height * 0.16f),
            )
            drawCircle(
                Brush.radialGradient(listOf(mvpSecondary.copy(alpha = 0.16f), Color.Transparent), Offset(size.width * 0.85f, size.height * 0.75f), size.width * 0.65f),
                radius = size.width * 0.65f,
                center = Offset(size.width * 0.85f, size.height * 0.75f),
            )
            // Dot matrix
            val step = 14.dp.toPx()
            val dotR = 0.6.dp.toPx()
            var y = step
            while (y < size.height) {
                var x = step
                while (x < size.width) {
                    drawCircle(Color.White.copy(alpha = 0.032f), dotR, Offset(x, y))
                    x += step
                }
                y += step
            }
            // Directional specular sheen + diagonal holographic streak
            if (showSheen) {
                val sx = size.width * pointerX
                val sy = size.height * pointerY
                drawCircle(
                    Brush.radialGradient(
                        listOf(Color.White.copy(alpha = 0.14f), mvpAccent.copy(alpha = 0.08f), Color.Transparent),
                        Offset(sx, sy),
                        size.width * 0.75f,
                    ),
                    radius = size.width * 0.75f,
                    center = Offset(sx, sy),
                    blendMode = BlendMode.Plus,
                )
                val bandOffset = (pointerX - 0.5f) * size.width * 0.9f
                drawRect(
                    brush = Brush.linearGradient(
                        0.0f to Color.Transparent,
                        0.38f to Color.Transparent,
                        0.48f to mvpAccent.copy(alpha = 0.09f),
                        0.50f to Color.White.copy(alpha = 0.13f),
                        0.52f to mvpSecondary.copy(alpha = 0.08f),
                        0.62f to Color.Transparent,
                        1.0f to Color.Transparent,
                        start = Offset(bandOffset - size.width * 0.35f, 0f),
                        end = Offset(bandOffset + size.width * 1.15f, size.height),
                    ),
                    blendMode = BlendMode.Plus,
                )
            }
        }

        Column(
            Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(11.dp),
        ) {
            // 1. Telemetry Header
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box(Modifier.size(6.5.dp).clip(CircleShape).background(mvpAccent))
                    Text(
                        "LEASH // ORBIT DEBRIEF",
                        fontFamily = FontFamily.Monospace,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = 1.4.sp,
                        color = inkSecondary,
                        modifier = Modifier.weight(1f),
                    )
                    Box(
                        Modifier
                            .clip(LeashShapes.capsule)
                            .background(Color.White.copy(alpha = 0.08f))
                            .padding(horizontal = 7.dp, vertical = 2.dp),
                    ) {
                        Text(missionCode, fontFamily = FontFamily.Monospace, fontSize = 9.sp, fontWeight = FontWeight.SemiBold, color = inkPrimary)
                    }
                }
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(dateWindow, fontFamily = FontFamily.Monospace, fontSize = 9.5.sp, color = inkMuted, modifier = Modifier.weight(1f))
                    val tz = report?.timezone?.takeIf { it.isNotEmpty() } ?: ""
                    if (tz.isNotEmpty()) Text(tz, fontFamily = FontFamily.Monospace, fontSize = 9.5.sp, color = tzInk)
                }
            }

            // 2. Hero Metric Block
            val totals = report?.totals
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        stringResource(R.string.debrief_est_api_value),
                        fontFamily = FontFamily.Monospace,
                        fontSize = 9.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        letterSpacing = 1.2.sp,
                        color = inkMuted,
                    )
                    val delta = totals?.let { UsageFormat.delta(it.costUsd, report.previous?.costUsd) }
                    if (delta != null) {
                        val dtColor = if (delta.second) amber else emerald
                        Box(Modifier.clip(LeashShapes.capsule).background(dtColor.copy(alpha = 0.16f)).padding(horizontal = 6.dp, vertical = 1.dp)) {
                            Text(delta.first, fontFamily = FontFamily.Monospace, fontSize = 9.5.sp, fontWeight = FontWeight.SemiBold, color = dtColor)
                        }
                    }
                }
                Text(
                    text = UsageFormat.usd(totals?.costUsd ?: 0.0),
                    style = Leash.type.largeTitle.tabular().copy(
                        fontSize = 38.sp,
                        lineHeight = 42.sp,
                        fontWeight = FontWeight.Bold,
                        brush = Brush.verticalGradient(listOf(Color.White, Color(0xFFD6DEFF))),
                    ),
                )
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        "${UsageFormat.compactTokens(totals?.totalTokens ?: 0)} TOKENS",
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Medium,
                        color = inkSecondary,
                    )
                    val hit = totals?.cacheHitRate
                    if (hit != null) {
                        val pct = (hit * 100.0).roundToInt()
                        val good = pct >= 50
                        Row(
                            Modifier
                                .clip(LeashShapes.capsule)
                                .background(if (good) emerald.copy(alpha = 0.16f) else Color.White.copy(alpha = 0.09f))
                                .padding(horizontal = 7.dp, vertical = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                        ) {
                            Icon(LeashIcons.turbo, null, Modifier.size(10.dp), tint = if (good) emerald else inkSecondary)
                            Text("Cache $pct%", fontFamily = FontFamily.Monospace, fontSize = 9.5.sp, fontWeight = FontWeight.SemiBold, color = if (good) emerald else inkSecondary)
                        }
                    } else {
                        Box(Modifier.clip(LeashShapes.capsule).background(Color.White.copy(alpha = 0.08f)).padding(horizontal = 7.dp, vertical = 2.dp)) {
                            Text("STANDBY", fontFamily = FontFamily.Monospace, fontSize = 9.sp, color = inkMuted)
                        }
                    }
                }
            }

            // 3. MVP Agent Spotlight
            Row(
                Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(14.dp))
                    .background(Color.White.copy(alpha = 0.045f))
                    .border(0.9.dp, mvpAccent.copy(alpha = 0.36f), RoundedCornerShape(14.dp))
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box(Modifier.size(40.dp), contentAlignment = Alignment.Center) {
                    Canvas(Modifier.matchParentSize()) {
                        drawCircle(
                            Brush.radialGradient(listOf(mvpAccent.copy(alpha = 0.36f * breathe), Color.Transparent)),
                            radius = size.minDimension / 2f,
                        )
                    }
                    Box(
                        Modifier
                            .size(34.dp)
                            .clip(CircleShape)
                            .background(Color(0xFF101423))
                            .border(1.dp, mvpAccent.copy(alpha = 0.55f), CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        AgentIcon(mvp?.id ?: "agy", 18.dp)
                    }
                }
                if (mvp != null) {
                    val totalCost = (totals?.costUsd ?: 0.0).coerceAtLeast(0.0001)
                    val share = ((mvp.costUsd / totalCost) * 100.0).roundToInt().coerceIn(0, 100)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                        Text("MVP AGENT", fontFamily = FontFamily.Monospace, fontSize = 8.5.sp, letterSpacing = 1.sp, color = inkMuted)
                        Text(mvp.label, style = Leash.type.subheadline.semibold(), color = inkPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Box(Modifier.clip(LeashShapes.capsule).background(mvpAccent.copy(alpha = 0.20f)).padding(horizontal = 6.dp, vertical = 1.dp)) {
                            Text("$share% SHARE", fontFamily = FontFamily.Monospace, fontSize = 9.sp, fontWeight = FontWeight.Bold, color = mvpAccent)
                        }
                        Text("${UsageFormat.compactTokens(mvp.totalTokens)} tok", fontFamily = FontFamily.Monospace, fontSize = 9.5.sp, color = inkSecondary)
                    }
                } else {
                    Text(stringResource(R.string.debrief_awaiting), style = Leash.type.footnote, color = inkMuted, modifier = Modifier.weight(1f))
                }
            }

            // 4. Agent Energy Mix
            val topAgents = (report?.byAgent ?: emptyList()).filter { it.turns > 0 || it.costUsd > 0.0 }.take(4)
            if (topAgents.isNotEmpty()) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text("AGENT ENERGY MIX", fontFamily = FontFamily.Monospace, fontSize = 9.sp, letterSpacing = 1.sp, color = inkMuted, modifier = Modifier.weight(1f))
                        Text("${topAgents.size} ACTIVE", fontFamily = FontFamily.Monospace, fontSize = 9.sp, color = inkSecondary)
                    }
                    val mixTotal = topAgents.sumOf { if (it.costUsd > 0) it.costUsd else it.totalTokens.toDouble() }.coerceAtLeast(0.0001)
                    Canvas(Modifier.fillMaxWidth().height(7.dp).clip(LeashShapes.capsule).background(Color.White.copy(alpha = 0.08f))) {
                        var x = 0f
                        val gap = 2.dp.toPx()
                        topAgents.forEachIndexed { idx, row ->
                            val v = if (row.costUsd > 0) row.costUsd else row.totalTokens.toDouble()
                            val segW = ((v / mixTotal).toFloat() * size.width - if (idx < topAgents.lastIndex) gap else 0f).coerceAtLeast(3.dp.toPx())
                            drawRoundRect(
                                agentDarkAccent(row.id),
                                Offset(x, 0f),
                                Size(segW, size.height),
                                CornerRadius(size.height / 2f, size.height / 2f),
                            )
                            x += segW + gap
                        }
                    }
                    topAgents.forEach { row ->
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            Box(Modifier.size(6.dp).clip(CircleShape).background(agentDarkAccent(row.id)))
                            Text(row.label, style = Leash.type.caption.medium(), color = inkSecondary, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(UsageFormat.compactTokens(row.totalTokens), fontFamily = FontFamily.Monospace, fontSize = 10.sp, color = inkMuted)
                            Text(UsageFormat.usd(row.costUsd), fontFamily = FontFamily.Monospace, fontSize = 10.sp, fontWeight = FontWeight.SemiBold, color = inkPrimary)
                        }
                    }
                }
            }

            // 5. 2x2 Telemetry Grid
            val topModel = report?.byModel?.maxByOrNull { it.costUsd }?.model ?: "—"
            val gridShape = RoundedCornerShape(12.dp)
            Column(
                Modifier
                    .fillMaxWidth()
                    .clip(gridShape)
                    .background(Color.White.copy(alpha = 0.035f))
                    .border(0.75.dp, Color.White.copy(alpha = 0.10f), gridShape),
            ) {
                Row(Modifier.fillMaxWidth()) {
                    GridCell("TURNS", (totals?.turns ?: 0).toString(), inkPrimary, inkMuted, Modifier.weight(1f))
                    Box(Modifier.width(0.75.dp).height(46.dp).background(Color.White.copy(alpha = 0.10f)))
                    GridCell(
                        "INPUT / OUTPUT",
                        "↑${UsageFormat.compactTokens(totals?.inputTokens ?: 0)} ↓${UsageFormat.compactTokens(totals?.outputTokens ?: 0)}",
                        inkPrimary,
                        inkMuted,
                        Modifier.weight(1f),
                    )
                }
                Box(Modifier.fillMaxWidth().height(0.75.dp).background(Color.White.copy(alpha = 0.10f)))
                Row(Modifier.fillMaxWidth()) {
                    GridCell("TOP MODEL", topModel, inkPrimary, inkMuted, Modifier.weight(1f), middleEllipsis = true)
                    Box(Modifier.width(0.75.dp).height(46.dp).background(Color.White.copy(alpha = 0.10f)))
                    val saved = totals?.cachedReadTokens ?: 0
                    GridCell(
                        "CACHE SAVED",
                        "${UsageFormat.compactTokens(saved)} tok",
                        if (saved > 0) emerald else inkSecondary,
                        inkMuted,
                        Modifier.weight(1f),
                    )
                }
            }

            // 6. Perforation Rule
            Canvas(Modifier.fillMaxWidth().height(1.dp)) {
                drawLine(
                    color = Color.White.copy(alpha = 0.16f),
                    start = Offset(0f, 0.5f),
                    end = Offset(size.width, 0.5f),
                    strokeWidth = 1.dp.toPx(),
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.5.dp.toPx(), 4.dp.toPx())),
                )
            }

            // 7. Debrief Footer + 8-bar decorative barcode
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("ORBIT TELEMETRY · LEASH", fontFamily = FontFamily.Monospace, fontSize = 8.5.sp, letterSpacing = 1.1.sp, color = inkMuted, modifier = Modifier.weight(1f))
                Text(if (period == UsagePeriod.Today) "24H LOG" else "7D LOG", fontFamily = FontFamily.Monospace, fontSize = 8.5.sp, color = inkSecondary)
                Spacer(Modifier.width(8.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(1.5.dp), verticalAlignment = Alignment.CenterVertically) {
                    val weights = floatArrayOf(1.5f, 0.9f, 2.0f, 1.0f, 1.6f, 0.8f, 1.8f, 1.1f)
                    weights.forEach { bw ->
                        Box(Modifier.width(bw.dp).height(11.dp).background(Color.White.copy(alpha = 0.42f)))
                    }
                }
            }
        }
    }
}

@Composable
private fun GridCell(
    label: String,
    value: String,
    valueColor: Color,
    labelColor: Color,
    modifier: Modifier = Modifier,
    middleEllipsis: Boolean = false,
) {
    Column(modifier.padding(horizontal = 10.dp, vertical = 7.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(label, fontFamily = FontFamily.Monospace, fontSize = 8.5.sp, letterSpacing = 0.8.sp, color = labelColor, maxLines = 1)
        Text(
            value,
            fontFamily = FontFamily.Monospace,
            fontSize = 11.5.sp,
            fontWeight = FontWeight.SemiBold,
            color = valueColor,
            maxLines = 1,
            overflow = if (middleEllipsis) TextOverflow.MiddleEllipsis else TextOverflow.Ellipsis,
        )
    }
}

private fun agentDarkAccent(id: String): Color = when (id.lowercase()) {
    "claude" -> Color(0xFFDF7D57)
    "codex" -> Color(0xFF31BF97)
    "agy" -> Color(0xFF7594FD)
    else -> Color(0xFF8088FF)
}

private fun agentDarkSecondary(id: String): Color = when (id.lowercase()) {
    "claude" -> Color(0xFFFFB340)
    "codex" -> Color(0xFF4FD8EE)
    else -> Color(0xFF4FD8EE)
}
