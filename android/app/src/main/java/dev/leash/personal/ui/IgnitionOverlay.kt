package dev.leash.personal.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.SpringParams
import dev.leash.personal.ui.design.rememberHaptics
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

private data class IgnitionNode(val id: String, val callsign: String, val ready: Boolean)

/**
 * Cold-boot & Settings-replay Orbit avionics ignition overlay mirroring iOS `IOSIgnitionOverlay.swift`
 * (including Light Mode contrast fixes from commit `742fa91`).
 */
@Composable
fun IgnitionOverlay(
    agents: List<AgentInfo>,
    onComplete: () -> Unit,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val haptics = rememberHaptics()
    val dark = c.dark

    val nodes = remember(agents) {
        val canonical = listOf("agy" to "AGY", "claude" to "CLAUDE", "codex" to "CODEX")
        val byId = agents.associateBy { it.id }
        val present = canonical.mapNotNull { (id, callsign) ->
            byId[id]?.let { IgnitionNode(id, callsign, it.isReady) }
        }
        if (present.isNotEmpty()) present
        else canonical.map { (id, callsign) -> IgnitionNode(id, callsign, false) }
    }
    val anyReady = nodes.any { it.ready }

    val dialScale = remember { Animatable(if (reduced) 1f else 0.86f) }
    val dialAlpha = remember { Animatable(if (reduced) 1f else 0f) }
    val arcTrim = remember { Animatable(if (reduced) 1f else 0f) }
    val emblemScale = remember { Animatable(if (reduced) 1f else 0.74f) }
    val statusAlpha = remember { Animatable(if (reduced) 1f else 0f) }
    val stageScale = remember { Animatable(1f) }
    val stageAlpha = remember { Animatable(1f) }
    var ignitedCount by remember { mutableIntStateOf(if (reduced) nodes.size else 0) }
    var dismissed by remember { mutableIntStateOf(0) }
    val scope = androidx.compose.runtime.rememberCoroutineScope()

    fun finishNow() {
        if (dismissed > 0) return
        dismissed = 2
        onComplete()
    }

    fun dismissSmoothly() {
        if (dismissed > 0) return
        dismissed = 1
        scope.launch {
            stageAlpha.animateTo(0f, tween(180))
            onComplete()
        }
    }

    LaunchedEffect(Unit) {
        if (reduced) {
            delay(50L)
            stageAlpha.animateTo(0f, tween(250))
            finishNow()
            return@LaunchedEffect
        }
        val dialSpring = SpringParams.swiftUI(0.42, 0.16)
        val emblemSpring = SpringParams.swiftUI(0.38, 0.28)
        launch { dialAlpha.animateTo(1f, tween(180)) }
        launch { dialScale.animateTo(1f, spring(dialSpring.dampingRatio, dialSpring.stiffness)) }
        launch {
            delay(35L)
            arcTrim.animateTo(1f, tween(250, easing = FastOutSlowInEasing))
        }
        launch {
            delay(65L)
            emblemScale.animateTo(1f, spring(emblemSpring.dampingRatio, emblemSpring.stiffness))
        }
        launch {
            delay(200L)
            statusAlpha.animateTo(1f, tween(180))
            val intensities = floatArrayOf(0.45f, 0.65f, 0.85f)
            for (i in nodes.indices) {
                ignitedCount = i + 1
                haptics.impact(intensities.getOrElse(i) { 0.85f })
                if (i < nodes.lastIndex) delay(85L)
            }
        }
        delay(650L)
        val exitEase = CubicBezierEasing(0.40f, 0.0f, 0.20f, 1.0f)
        launch { stageScale.animateTo(1.045f, tween(300, easing = exitEase)) }
        stageAlpha.animateTo(0f, tween(300, easing = exitEase))
        finishNow()
    }

    val ringInk = if (dark) Color.White.copy(alpha = 0.14f) else Color(0xFF0F172A).copy(alpha = 0.12f)
    val cardinalInk = if (dark) Color.White.copy(alpha = 0.28f) else Color(0xFF0F172A).copy(alpha = 0.24f)
    val minorInk = if (dark) Color.White.copy(alpha = 0.12f) else Color(0xFF0F172A).copy(alpha = 0.10f)

    Box(
        Modifier
            .fillMaxSize()
            .zIndex(40f)
            .graphicsLayer {
                alpha = stageAlpha.value
                scaleX = stageScale.value
                scaleY = stageScale.value
            }
            .background(c.bgBase)
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
                onClick = { dismissSmoothly() },
            ),
        contentAlignment = Alignment.Center,
    ) {
        // Ambient blooms (Light Mode safe contrast)
        Canvas(Modifier.fillMaxSize()) {
            val center = Offset(size.width / 2f, size.height / 2f)
            val veilCenter = if (dark) Color(0xFF111526).copy(alpha = 0.78f) else Color(0xFFE6EAF8).copy(alpha = 0.82f)
            drawRect(Brush.radialGradient(listOf(veilCenter, Color.Transparent), center, 380.dp.toPx()))
            drawCircle(
                Brush.radialGradient(
                    listOf(c.agentAgy.copy(alpha = if (dark) 0.16f else 0.09f), c.agentCodex.copy(alpha = if (dark) 0.06f else 0.03f), Color.Transparent),
                    center,
                    230.dp.toPx(),
                ),
                radius = 230.dp.toPx(),
                center = center,
            )
            val claudeCenter = Offset(size.width * 0.56f, size.height * 0.44f)
            drawCircle(
                Brush.radialGradient(listOf(c.agentClaude.copy(alpha = if (dark) 0.12f else 0.06f), Color.Transparent), claudeCenter, 165.dp.toPx()),
                radius = 165.dp.toPx(),
                center = claudeCenter,
            )
        }

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(28.dp),
            modifier = Modifier.padding(horizontal = 24.dp),
        ) {
            // Orbital dial
            Box(
                Modifier
                    .size(196.dp)
                    .graphicsLayer {
                        alpha = dialAlpha.value
                        scaleX = dialScale.value
                        scaleY = dialScale.value
                    },
                contentAlignment = Alignment.Center,
            ) {
                Canvas(Modifier.fillMaxSize()) {
                    val center = Offset(size.width / 2f, size.height / 2f)
                    val outerR = size.minDimension / 2f - 1.dp.toPx()
                    // Outer hairline circle
                    drawCircle(ringInk, radius = outerR, center = center, style = Stroke(0.75.dp.toPx()))

                    // 36-tick dial (168dp diameter)
                    val tickOuterR = 84.dp.toPx()
                    for (i in 0 until 36) {
                        val rad = (i * 10.0) * PI / 180.0
                        val cardinal = i % 9 == 0
                        val len = (if (cardinal) 6.5.dp else 3.2.dp).toPx()
                        val stroke = (if (cardinal) 1.15.dp else 0.7.dp).toPx()
                        val start = Offset(center.x + ((tickOuterR - len) * cos(rad)).toFloat(), center.y + ((tickOuterR - len) * sin(rad)).toFloat())
                        val end = Offset(center.x + (tickOuterR * cos(rad)).toFloat(), center.y + (tickOuterR * sin(rad)).toFloat())
                        drawLine(if (cardinal) cardinalInk else minorInk, start, end, strokeWidth = stroke, cap = StrokeCap.Round)
                    }

                    // Sweeping tri-agent gradient arc
                    val sweep = 360f * arcTrim.value
                    if (sweep > 0.5f) {
                        val arcBrush = Brush.sweepGradient(
                            0.00f to c.agentAgy.copy(alpha = 0.16f),
                            0.34f to c.agentAgy.copy(alpha = 0.90f),
                            0.66f to c.agentClaude.copy(alpha = 0.80f),
                            0.96f to c.agentCodex.copy(alpha = 0.94f),
                            1.00f to c.agentAgy.copy(alpha = 0.16f),
                            center = center,
                        )
                        val inset = 1.dp.toPx()
                        drawArc(
                            brush = arcBrush,
                            startAngle = -90f,
                            sweepAngle = sweep,
                            useCenter = false,
                            topLeft = Offset(inset, inset),
                            size = Size(size.width - inset * 2f, size.height - inset * 2f),
                            style = Stroke(width = 1.5.dp.toPx(), cap = StrokeCap.Round),
                        )
                    }
                }

                // Center emblem + status line
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    Canvas(
                        Modifier
                            .size(46.dp)
                            .graphicsLayer {
                                scaleX = emblemScale.value
                                scaleY = emblemScale.value
                            }
                    ) {
                        val center = Offset(size.width / 2f, size.height / 2f)
                        drawCircle(
                            brush = Brush.linearGradient(listOf(c.agentAgy, c.running)),
                            radius = 21.dp.toPx(),
                            center = center,
                            style = Stroke(1.4.dp.toPx()),
                        )
                        drawCircle(
                            color = if (dark) Color.White.copy(alpha = 0.24f) else Color(0xFF0F172A).copy(alpha = 0.20f),
                            radius = 14.dp.toPx(),
                            center = center,
                            style = Stroke(1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(2.5.dp.toPx(), 3.5.dp.toPx()))),
                        )
                        drawCircle(
                            brush = Brush.radialGradient(listOf(c.running, c.accent), center, 4.dp.toPx()),
                            radius = 4.dp.toPx(),
                            center = center,
                        )
                        drawCircle(
                            color = c.agentCodex,
                            radius = 2.25.dp.toPx(),
                            center = Offset(center.x + 15.dp.toPx(), center.y - 15.dp.toPx()),
                        )
                    }
                    Spacer(Modifier.height(12.dp))
                    Row(
                        Modifier.graphicsLayer {
                            alpha = statusAlpha.value
                            translationY = (1f - statusAlpha.value) * 4.dp.toPx()
                        },
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                    ) {
                        Box(
                            Modifier
                                .size(5.dp)
                                .clip(CircleShape)
                                .background(if (anyReady) c.success else c.accent)
                        )
                        Text(
                            text = if (anyReady) "ORBIT ONLINE" else "ORBIT SYNC",
                            fontFamily = FontFamily.Monospace,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.SemiBold,
                            letterSpacing = 2.6.sp,
                            color = c.textSecondary,
                        )
                    }
                }
            }

            // Avionics Deck: up to 3 agent pills
            Row(
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                nodes.forEachIndexed { index, node ->
                    val lit = index < ignitedCount
                    val tint = c.agentTint(node.id)
                    val pillScale = remember { Animatable(if (reduced) 1f else 0.88f) }
                    val pillAlpha = remember { Animatable(if (reduced) 1f else 0f) }
                    LaunchedEffect(lit) {
                        if (lit && !reduced) {
                            val sp = SpringParams.swiftUI(0.34, 0.32)
                            launch { pillAlpha.animateTo(1f, tween(160)) }
                            pillScale.animateTo(1f, spring(sp.dampingRatio, sp.stiffness))
                        }
                    }
                    val fill = if (dark) Color.White.copy(alpha = 0.045f) else c.bgRaised
                    val stroke = if (dark) tint.copy(alpha = 0.34f) else tint.copy(alpha = 0.28f)
                    Row(
                        Modifier
                            .graphicsLayer {
                                alpha = pillAlpha.value
                                scaleX = pillScale.value
                                scaleY = pillScale.value
                                translationY = (1f - pillAlpha.value) * 7.dp.toPx()
                            }
                            .clip(CircleShape)
                            .background(fill)
                            .border(0.9.dp, stroke, CircleShape)
                            .padding(start = 5.dp, end = 9.dp, top = 5.5.dp, bottom = 5.5.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(
                            Modifier
                                .size(24.dp)
                                .clip(CircleShape)
                                .background(tint.copy(alpha = if (dark) 0.16f else 0.12f)),
                            contentAlignment = Alignment.Center,
                        ) {
                            AgentIcon(node.id, 13.dp)
                        }
                        Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
                            Text(
                                text = node.callsign,
                                fontFamily = FontFamily.Monospace,
                                fontSize = 9.5.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = c.textPrimary,
                                lineHeight = 11.sp,
                            )
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(3.dp),
                            ) {
                                Box(
                                    Modifier
                                        .size(4.dp)
                                        .clip(CircleShape)
                                        .background(if (node.ready) tint else c.attention)
                                )
                                Text(
                                    text = if (node.ready) "RDY" else "SYNC",
                                    fontFamily = FontFamily.Monospace,
                                    fontSize = 8.sp,
                                    color = c.textTertiary,
                                    lineHeight = 9.sp,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}
