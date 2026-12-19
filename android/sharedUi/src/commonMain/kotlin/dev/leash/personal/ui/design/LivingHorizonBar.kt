package dev.leash.personal.ui.design

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.LiveTelemetryPhase
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/**
 * 2dp kinetic light vein pinned to the top edge of the composer slab & Parallel Race lane cards,
 * mirroring iOS `LivingHorizonBar.swift`:
 * - Idle: ultra-faint agent-aura hairline (zero timers).
 * - Launch impulse ([launchTick]): ~500ms center-out luminous pulse on send.
 * - Pending attention ([hasPendingAttention]): warm amber double-heartbeat glow.
 * - Running: smooth sweep across Thinking (warm sand), Tools (agent dual-node), and speed-reactive Streaming.
 * - Settle seal ([settleTick]): ~650ms green edge-to-center convergence shimmer.
 */
@Composable
fun LivingHorizonBar(
    agentId: String,
    running: Boolean,
    phase: LiveTelemetryPhase = LiveTelemetryPhase.Thinking,
    tokensPerSecond: Double = 0.0,
    hasPendingAttention: Boolean = false,
    launchTick: Int = 0,
    settleTick: Int = 0,
    height: Dp = 2.dp,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val aura = c.agentTint(agentId)
    val secondaryAura = when (agentId) {
        "claude" -> Color(0xFFF2AB73)
        "codex" -> Color(0xFF6BE0C7)
        else -> Color(0xFFB070FC)
    }
    val currentPhase by rememberUpdatedState(phase)
    val currentTps by rememberUpdatedState(tokensPerSecond)

    val launchProgress = remember { Animatable(1f) }
    LaunchedEffect(launchTick) {
        if (launchTick > 0 && !reduced) {
            launchProgress.snapTo(0f)
            launchProgress.animateTo(1f, tween(500, easing = FastOutSlowInEasing))
        }
    }

    val settleProgress = remember { Animatable(1f) }
    LaunchedEffect(settleTick) {
        if (settleTick > 0 && !reduced) {
            settleProgress.snapTo(0f)
            settleProgress.animateTo(1f, tween(650, easing = FastOutSlowInEasing))
        }
    }

    var clockPhase by remember { mutableFloatStateOf(0f) }
    var heartbeatPhase by remember { mutableFloatStateOf(0f) }
    var thinkingMix by remember { mutableFloatStateOf(if (phase == LiveTelemetryPhase.Thinking) 1f else 0f) }
    var toolsMix by remember { mutableFloatStateOf(if (phase == LiveTelemetryPhase.Tools) 1f else 0f) }
    var streamingMix by remember { mutableFloatStateOf(if (phase == LiveTelemetryPhase.Streaming) 1f else 0f) }

    LaunchedEffect(running, hasPendingAttention, reduced) {
        if ((!running && !hasPendingAttention) || reduced) return@LaunchedEffect
        var prevMs = -1L
        while (true) {
            androidx.compose.runtime.withFrameMillis { ms ->
                if (prevMs < 0L) prevMs = ms
                val dt = ((ms - prevMs) / 1000.0).coerceIn(0.0, 0.1)
                prevMs = ms
                if (running) {
                    val p = currentPhase
                    val blend = (dt * 5.0).toFloat().coerceIn(0f, 1f)
                    thinkingMix += ((if (p == LiveTelemetryPhase.Thinking) 1f else 0f) - thinkingMix) * blend
                    toolsMix += ((if (p == LiveTelemetryPhase.Tools) 1f else 0f) - toolsMix) * blend
                    streamingMix += ((if (p == LiveTelemetryPhase.Streaming) 1f else 0f) - streamingMix) * blend
                    val speedCps = when (p) {
                        LiveTelemetryPhase.Thinking -> 0.28
                        LiveTelemetryPhase.Tools -> 0.42
                        LiveTelemetryPhase.Streaming -> {
                            val clamped = currentTps.coerceIn(0.0, 88.0) / 88.0
                            0.34 + clamped * 0.86
                        }
                    }
                    clockPhase = ((clockPhase + dt * speedCps) % 1.0).toFloat()
                }
                if (hasPendingAttention) {
                    heartbeatPhase = ((heartbeatPhase + dt * 0.55) % 1.0).toFloat()
                }
            }
        }
    }

    Canvas(modifier.fillMaxWidth().height(height)) {
        val w = size.width
        val h = size.height
        if (w <= 0f || h <= 0f) return@Canvas

        // 1. Quiet tapered base hairline
        val idleAlpha = if (c.dark) 0.14f else 0.10f
        drawRect(
            brush = Brush.horizontalGradient(
                0f to Color.Transparent,
                0.18f to aura.copy(alpha = idleAlpha),
                0.5f to secondaryAura.copy(alpha = idleAlpha * 0.85f),
                0.82f to aura.copy(alpha = idleAlpha),
                1f to Color.Transparent,
            ),
        )

        // 2. Attention double-heartbeat
        if (hasPendingAttention) {
            val beat = if (reduced) 0.7f else {
                val p = heartbeatPhase
                when {
                    p < 0.16f -> sin((p / 0.16f) * PI).toFloat()
                    p in 0.24f..0.42f -> 0.72f * sin(((p - 0.24f) / 0.18f) * PI).toFloat()
                    else -> 0.12f
                }
            }
            drawRect(
                brush = Brush.horizontalGradient(
                    0.0f to Color.Transparent,
                    0.20f to c.attention.copy(alpha = 0.42f + 0.48f * beat),
                    0.50f to c.attention.copy(alpha = 0.55f + 0.45f * beat),
                    0.80f to c.attention.copy(alpha = 0.42f + 0.48f * beat),
                    1.0f to Color.Transparent,
                )
            )
        } else if (running) {
            if (reduced) {
                val tint = if (currentPhase == LiveTelemetryPhase.Thinking) c.thoughtInk else aura
                drawRect(tint.copy(alpha = 0.55f))
            } else {
                if (thinkingMix > 0.01f) {
                    val breath = (0.5f + 0.5f * cos(2f * PI.toFloat() * clockPhase)).coerceIn(0f, 1f)
                    val span = w * (0.48f + 0.24f * breath)
                    val start = (w - span) / 2f
                    drawRect(
                        brush = Brush.horizontalGradient(
                            0f to Color.Transparent,
                            0.5f to c.thoughtInk.copy(alpha = (0.45f + 0.40f * breath) * thinkingMix),
                            1f to Color.Transparent,
                            startX = start,
                            endX = start + span,
                        ),
                        topLeft = Offset(start, 0f),
                        size = Size(span, h),
                    )
                }
                if (toolsMix > 0.01f) {
                    val bandW = w * 0.34f
                    val x1 = -bandW + (w + bandW * 2f) * clockPhase
                    val x2 = -bandW + (w + bandW * 2f) * ((clockPhase + 0.5f) % 1f)
                    drawRect(
                        brush = Brush.horizontalGradient(
                            0f to Color.Transparent,
                            0.5f to aura.copy(alpha = 0.85f * toolsMix),
                            1f to Color.Transparent,
                            startX = x1,
                            endX = x1 + bandW,
                        ),
                        topLeft = Offset(x1, 0f),
                        size = Size(bandW, h),
                    )
                    drawRect(
                        brush = Brush.horizontalGradient(
                            0f to Color.Transparent,
                            0.5f to secondaryAura.copy(alpha = 0.80f * toolsMix),
                            1f to Color.Transparent,
                            startX = x2,
                            endX = x2 + bandW,
                        ),
                        topLeft = Offset(x2, 0f),
                        size = Size(bandW, h),
                    )
                }
                if (streamingMix > 0.01f) {
                    val bandW = w * 0.42f
                    val x = -bandW + (w + bandW * 2f) * clockPhase
                    drawRect(
                        brush = Brush.horizontalGradient(
                            0f to Color.Transparent,
                            0.30f to aura.copy(alpha = 0.68f * streamingMix),
                            0.52f to c.running.copy(alpha = 0.96f * streamingMix),
                            0.76f to secondaryAura.copy(alpha = 0.62f * streamingMix),
                            1f to Color.Transparent,
                            startX = x,
                            endX = x + bandW,
                        ),
                        topLeft = Offset(x, 0f),
                        size = Size(bandW, h),
                    )
                    if (currentTps >= 45.0) {
                        val gx = -bandW * 0.6f + (w + bandW * 1.2f) * ((clockPhase * 1.5f + 0.35f) % 1f)
                        val gw = bandW * 0.55f
                        drawRect(
                            brush = Brush.horizontalGradient(
                                0f to Color.Transparent,
                                0.5f to Color.White.copy(alpha = (if (c.dark) 0.82f else 0.55f) * streamingMix),
                                1f to Color.Transparent,
                                startX = gx,
                                endX = gx + gw,
                            ),
                            topLeft = Offset(gx, 0f),
                            size = Size(gw, h),
                        )
                    }
                }
            }
        }

        // 3. Center-out launch impulse
        val lp = launchProgress.value
        if (lp < 0.999f) {
            val fade = (1f - lp).coerceIn(0f, 1f)
            val halfSpan = (w * 0.55f) * lp
            val start = (w / 2f) - halfSpan
            val span = (halfSpan * 2f).coerceAtLeast(1f)
            drawRect(
                brush = Brush.horizontalGradient(
                    0f to Color.Transparent,
                    0.5f to aura.copy(alpha = 0.92f * fade),
                    1f to Color.Transparent,
                    startX = start,
                    endX = start + span,
                ),
                topLeft = Offset(start, 0f),
                size = Size(span, h),
            )
        }

        // 4. Edge-to-center green settle seal
        val sp = settleProgress.value
        if (sp < 0.999f) {
            val fade = sin(sp * PI).toFloat().coerceIn(0f, 1f)
            val span = w * (1f - 0.55f * sp)
            val start = (w - span) / 2f
            drawRect(
                brush = Brush.horizontalGradient(
                    0f to Color.Transparent,
                    0.5f to c.success.copy(alpha = 0.92f * fade),
                    1f to Color.Transparent,
                    startX = start,
                    endX = start + span,
                ),
                topLeft = Offset(start, 0f),
                size = Size(span, h),
            )
        }
    }
}
