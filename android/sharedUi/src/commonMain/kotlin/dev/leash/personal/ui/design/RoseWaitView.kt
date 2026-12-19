package dev.leash.personal.ui.design

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * Polar-rose waiting indicator matching iOS `RoseWaitView.swift`:
 * Draws the 3-petal polar rose `r = cos(3θ)` guide curve with an animated 28-segment tapered comet trail
 * beside a shimmering status label, with a 300ms fast-chunk grace delay so instant turns never flash.
 */
@Composable
fun RoseWaitView(
    label: String,
    modifier: Modifier = Modifier,
    size: Dp = 15.dp,
    labelSize: TextUnit = 13.sp,
    color: Color = Leash.colors.textSecondary,
    graceMs: Long = 300L,
    startedAtMs: Long? = null,
) {
    val reduced = LocalReduceMotion.current
    val remainingGrace = remember(graceMs, startedAtMs) {
        if (graceMs <= 0L) 0L
        else if (startedAtMs != null) (graceMs - (dev.leash.personal.core.Clock.now() - startedAtMs).coerceAtLeast(0L)).coerceAtLeast(0L)
        else graceMs
    }
    var visible by remember(remainingGrace) { mutableStateOf(remainingGrace <= 0L) }
    LaunchedEffect(remainingGrace) {
        if (remainingGrace > 0L) {
            delay(remainingGrace)
            visible = true
        }
    }

    val revealAlpha by animateFloatAsState(
        targetValue = if (visible) 1f else 0f,
        animationSpec = tween(durationMillis = if (visible) 280 else 200),
        label = "roseAlpha",
    )
    val revealScale by animateFloatAsState(
        targetValue = if (visible || reduced) 1f else 0.9f,
        animationSpec = tween(durationMillis = 280),
        label = "roseScale",
    )

    val phase = rememberLivePhase(active = visible && !reduced)
    val thetaState = remember { mutableFloatStateOf(0f) }
    LaunchedEffect(visible, reduced) {
        if (!visible || reduced) return@LaunchedEffect
        var startMs = -1L
        while (true) {
            androidx.compose.runtime.withFrameMillis { ms ->
                if (startMs < 0L) startMs = ms
                val elapsedSec = (ms - startMs) / 1000.0
                // 2.0 rad/s along r = cos(3θ)
                thetaState.floatValue = (elapsedSec * 2.0).toFloat()
            }
        }
    }

    Row(
        modifier = modifier.graphicsLayer {
            alpha = revealAlpha
            scaleX = revealScale
            scaleY = revealScale
            transformOrigin = TransformOrigin(0f, 0.5f)
        },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Canvas(Modifier.size(size)) {
            val cx = this.size.width / 2f
            val cy = this.size.height / 2f
            val radius = min(cx, cy) * 0.86f
            val baseStroke = (this.size.minDimension * 0.095f).coerceAtLeast(1.1f)

            // Guide rose curve: r = cos(3θ), θ in [0, π]
            val guidePath = Path()
            val guideSamples = 96
            for (i in 0..guideSamples) {
                val a = (i.toDouble() / guideSamples) * PI
                val r = cos(3.0 * a) * radius
                val x = cx + (r * cos(a)).toFloat()
                val y = cy + (r * sin(a)).toFloat()
                if (i == 0) guidePath.moveTo(x, y) else guidePath.lineTo(x, y)
            }
            guidePath.close()
            drawPath(
                path = guidePath,
                color = color.copy(alpha = 0.18f),
                style = Stroke(width = baseStroke, cap = StrokeCap.Round, join = StrokeJoin.Round),
            )

            if (reduced) {
                drawCircle(color.copy(alpha = 0.85f), radius = baseStroke * 1.15f, center = Offset(cx, cy))
                return@Canvas
            }

            // Animated 28-segment tapered comet along r = cos(3θ)
            val head = thetaState.floatValue.toDouble()
            val trailSpan = 1.6
            val segments = 28
            var prev: Offset? = null
            for (i in 0..segments) {
                val frac = i.toDouble() / segments // 0 = tail, 1 = head
                val a = head - trailSpan * (1.0 - frac)
                val r = cos(3.0 * a) * radius
                val pt = Offset(cx + (r * cos(a)).toFloat(), cy + (r * sin(a)).toFloat())
                prev?.let { p ->
                    val alpha = (frac.pow(1.7) * 0.92).toFloat().coerceIn(0f, 1f)
                    val w = baseStroke * (0.45f + 1.15f * frac.toFloat())
                    drawLine(color = color.copy(alpha = alpha), start = p, end = pt, strokeWidth = w, cap = StrokeCap.Round)
                }
                prev = pt
            }
        }

        val sheenInk = if (Leash.colors.dark) Color.White.copy(alpha = 0.85f) else color.copy(alpha = 0.95f)
        Text(
            text = label,
            style = Leash.type.footnote.medium().copy(fontSize = labelSize),
            color = color.copy(alpha = 0.78f),
            modifier = if (visible && !reduced) {
                Modifier
                    .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
                    .drawWithContent {
                        drawContent()
                        val w = this.size.width
                        val h = this.size.height
                        val pRaw = phase.value
                        if (w > 0f && h > 0f && pRaw > 0.14f && pRaw < 0.88f) {
                            val u = ((pRaw - 0.14f) / 0.74f).coerceIn(0f, 1f)
                            val p = u * u * (3f - 2f * u)
                            val bandW = maxOf(w * 0.52f, 56.dp.toPx())
                            val x0 = -bandW + (w + bandW * 2f) * p
                            drawRect(
                                brush = Brush.horizontalGradient(
                                    0f to Color.Transparent,
                                    0.5f to sheenInk,
                                    1f to Color.Transparent,
                                    startX = x0,
                                    endX = x0 + bandW,
                                ),
                                topLeft = Offset(x0, 0f),
                                size = Size(bandW, h),
                                blendMode = BlendMode.SrcAtop,
                            )
                        }
                    }
            } else Modifier,
        )
    }
}
