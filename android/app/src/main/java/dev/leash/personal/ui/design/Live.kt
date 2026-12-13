package dev.leash.personal.ui.design

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * The live turn's shared optical clock (matches iOS `Shimmer` / `LiveDots`): a 2.4 s cycle driving both the Orbit
 * telemetry dot-matrix choreography and the eased specular glint sweeping across the live status label.
 */
object LiveBand {
    const val Period = 2400L
    private const val SweepStart = 0.16f
    private const val SweepEnd = 0.88f

    /** Smoothstepped sweep progress in [0, 1] inside the active window (calm breathing pause outside). */
    fun sweepProgress(t: Float): Float {
        if (t <= SweepStart) return 0f
        if (t >= SweepEnd) return 1f
        val u = (t - SweepStart) / (SweepEnd - SweepStart)
        return u * u * (3f - 2f * u)
    }

    /** The band at phase [t] (0..1) over a span [span] px wide: its leading edge and its width. */
    fun band(span: Float, t: Float, minWidth: Float): Pair<Float, Float> {
        val p = sweepProgress(t)
        val width = max(span * 0.56f, minWidth)
        return (-width + (span + width * 2) * p) to width
    }

    /** How lit a point at [x] is: the band's own triangle, 0 at its edges, 1 mid-band. */
    fun lit(x: Float, lead: Float, width: Float): Float {
        val u = (x - lead) / width
        return max(0f, 1f - abs(2f * u - 1f))
    }

    /** Evaluates one Orbit matrix cell's normalized energy [0, 1] and cyan-vs-indigo temperature [0, 1]. */
    fun cellState(row: Int, col: Int, phase: Float, reduceMotion: Boolean): Pair<Float, Float> {
        val dx = col - 2.0
        val dy = row - 2.0
        val r = hypot(dx, dy)
        val t = phase.toDouble()

        if (reduceMotion) {
            val breath = 0.5 + 0.5 * sin(2 * PI * t - PI / 2)
            val radial = exp(-(r / 1.85).pow(2))
            val energy = min(1.0, (0.28 + 0.62 * radial) * (0.68 + 0.32 * breath))
            return energy.toFloat() to (0.35 + 0.45 * radial).toFloat()
        }

        val angle = atan2(dy, dx)

        // 1. Outer orbital comet (clockwise, hits 3 o'clock at t = 0.25 to launch the text shimmer)
        val alpha1 = 2 * PI * t - PI / 2
        val signed1 = atan2(sin(alpha1 - angle), cos(alpha1 - angle))
        val comet1 = if (signed1 >= 0) exp(-signed1 / 1.05) else exp(-(signed1 / 0.28).pow(2))
        val outerMask = exp(-((r - 2.08) / 0.52).pow(2))
        val outerEnergy = outerMask * comet1 * 0.94

        // 2. Inner counter-rotating harmonic
        val alpha2 = -2 * PI * t + PI / 4
        val signed2 = atan2(sin(alpha2 - angle), cos(alpha2 - angle))
        val comet2 = if (signed2 >= 0) exp(-signed2 / 1.15) else exp(-(signed2 / 0.35).pow(2))
        val innerMask = exp(-((r - 1.18) / 0.50).pow(2))
        val innerEnergy = innerMask * comet2 * 0.72

        // 3. Center nucleus pulse & outward radial ping (t = 0.05..0.49)
        val coreGather = if (r < 0.1) 0.42 + 0.54 * (0.5 + 0.5 * cos(2 * PI * (t - 0.14))) else 0.0
        val ping = if (t in 0.05..0.49) {
            val u = (t - 0.05) / 0.44
            val waveR = u * 2.75
            0.80 * sin(PI * u) * exp(-((r - waveR) / 0.52).pow(2))
        } else 0.0

        val energy = min(1.0, max(outerEnergy, max(innerEnergy, max(ping, coreGather))))
        val cyanSignal = max(outerEnergy, ping)
        val indigoSignal = max(innerEnergy, coreGather * 0.5)
        val temp = if (cyanSignal + indigoSignal > 0.001) {
            (cyanSignal / (cyanSignal + indigoSignal * 0.85)).coerceIn(0.0, 1.0)
        } else 0.5
        return energy.toFloat() to temp.toFloat()
    }
}

/**
 * The band phase 0..1 on the shared frame clock, or [fixed] (screenshots, previews). Stops when [active] is false.
 */
@Composable
fun rememberLivePhase(active: Boolean = true, fixed: Float? = null): State<Float> {
    val phase = remember { mutableFloatStateOf(fixed ?: 0f) }
    val inspection = LocalInspectionMode.current
    LaunchedEffect(active, fixed, inspection) {
        if (fixed != null || !active || inspection) {
            phase.floatValue = fixed ?: 0f
            return@LaunchedEffect
        }
        while (true) {
            androidx.compose.runtime.withFrameMillis { ms -> phase.floatValue = (ms % LiveBand.Period).toFloat() / LiveBand.Period }
        }
    }
    return phase
}

/**
 * Paints the 5-stop specular optical glint onto this content's own pixels (source-atop), as iOS's `Shimmer`.
 */
@Composable
fun Modifier.shimmer(active: Boolean, phase: State<Float>, leadingInset: Dp = 0.dp): Modifier {
    if (!active || LocalReduceMotion.current) return this
    val c = Leash.colors
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val stops = if (c.dark) {
        arrayOf(
            0.00f to Color.Transparent,
            0.26f to c.accent.copy(alpha = 0.42f),
            0.50f to Color(0xFFF0FBFF).copy(alpha = 0.98f),
            0.74f to c.running.copy(alpha = 0.62f),
            1.00f to Color.Transparent,
        )
    } else {
        arrayOf(
            0.00f to Color.Transparent,
            0.24f to c.accent.copy(alpha = 0.45f),
            0.50f to Color(0xFF0EA5C6).copy(alpha = 0.96f),
            0.76f to c.accent.copy(alpha = 0.50f),
            1.00f to Color.Transparent,
        )
    }
    return this
        .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
        .drawWithContent {
            drawContent()
            val inset = leadingInset.toPx()
            val (lead, w) = LiveBand.band(inset + size.width, phase.value, 76.dp.toPx())
            val x0 = lead - inset
            val left = if (rtl) size.width - x0 - w else x0
            drawRect(
                Brush.horizontalGradient(*stops, startX = left, endX = left + w),
                topLeft = Offset(left, 0f),
                size = Size(w, size.height),
                blendMode = BlendMode.SrcAtop,
            )
        }
}

/**
 * Leash's Orbit telemetry micro-matrix: 21 micro-squircle LED cells (5x5 minus corners) running a clockwise outer
 * orbital comet, a counter-rotating inner harmonic, and a periodic core-to-rim ping synced to `LiveBand.Period`.
 */
@Composable
fun LiveDots(
    phase: State<Float>,
    textWidth: Dp = 0.dp,
    modifier: Modifier = Modifier,
    size: Dp = 16.dp,
    textInset: Dp = 26.dp,
    columnWidth: Dp = 18.dp,
    highContrast: Boolean = false,
) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val dark = c.dark
    Canvas(modifier.size(size)) {
        val pitch = min(this.size.width, this.size.height) / 5f
        val ox = (this.size.width - pitch * 5f) / 2f
        val oy = (this.size.height - pitch * 5f) / 2f
        val substrateAlpha = (if (dark) 0.15f else 0.14f) + if (highContrast) 0.08f else 0f
        val t = phase.value
        val indigo = if (dark) Color(0xFF8088FF) else Color(0xFF4B50E6)
        val cyan = if (dark) Color(0xFF4FD8EE) else Color(0xFF0A9CB8)
        val core = if (dark) Color(0xFFEFFAFF) else Color(0xFF22C1DC)

        for (row in 0 until 5) for (col in 0 until 5) {
            if ((row == 0 || row == 4) && (col == 0 || col == 4)) continue
            val cx = ox + (col + 0.5f) * pitch
            val cy = oy + (row + 0.5f) * pitch
            val (energy, temp) = LiveBand.cellState(row, col, t, reduced)

            val baseColor = lerp(indigo, cyan, temp)
            val hot = if (dark) ((energy - 0.62f) / 0.38f).coerceAtLeast(0f) * 0.88f else ((energy - 0.66f) / 0.34f).coerceAtLeast(0f) * 0.65f
            val color = lerp(baseColor, core, hot)

            if (energy > 0.28f) {
                val h = (energy - 0.28f) / 0.72f
                val haloAlpha = (if (dark) 0.30f else 0.18f) * h * h
                val haloRadius = pitch * (0.80f + 0.55f * energy)
                drawCircle(
                    brush = Brush.radialGradient(listOf(color.copy(alpha = haloAlpha), Color.Transparent), Offset(cx, cy), haloRadius),
                    radius = haloRadius,
                    center = Offset(cx, cy),
                )
            }

            val d = pitch * (0.48f + 0.29f * energy)
            val corner = CornerRadius(d * 0.34f, d * 0.34f)
            val topLeft = Offset(cx - d / 2f, cy - d / 2f)
            val cellSize = Size(d, d)

            drawRoundRect(c.accent.copy(alpha = substrateAlpha), topLeft, cellSize, corner)
            if (energy > 0.02f) {
                val activeAlpha = (if (dark) 0.20f else 0.24f) + (if (dark) 0.80f else 0.76f) * energy.pow(0.84f)
                drawRoundRect(color.copy(alpha = activeAlpha.coerceIn(0f, 1f)), topLeft, cellSize, corner)
            }
        }
    }
}

/**
 * Sculpted Orbit telemetry capsule for live thinking/working states (matches iOS `OrbitLivePill`):
 * continuous stadium capsule, concentric recessed circular optical aperture well, directional hairline rim,
 * and synchronized traveling top-edge specular glint.
 */
@Composable
fun OrbitLivePill(
    phase: State<Float>,
    modifier: Modifier = Modifier,
    blocked: Boolean = false,
    compact: Boolean = false,
    glyph: @Composable () -> Unit,
    content: @Composable RowScope.() -> Unit,
) {
    val c = Leash.colors
    val dark = c.dark
    val reduced = LocalReduceMotion.current
    val pillShape = RoundedCornerShape(percent = 50)
    val wellSize = if (compact) 23.dp else 25.dp
    val edgePad = if (compact) 3.5.dp else 4.dp

    val fillBrush = when {
        blocked && dark -> Brush.verticalGradient(listOf(Color(0xFF221A10), Color(0xFF17120C)))
        blocked -> Brush.verticalGradient(listOf(Color(0xFFFFFBF3), Color(0xFFFFF5E6)))
        dark -> Brush.verticalGradient(listOf(Color(0xFF171B2A), Color(0xFF0F121D)))
        else -> Brush.verticalGradient(listOf(Color(0xFFFFFFFF), Color(0xFFF7F8FD)))
    }
    val rimBrush = when {
        blocked -> Brush.linearGradient(listOf(c.attention.copy(alpha = if (dark) 0.48f else 0.42f), c.attention.copy(alpha = 0.18f)))
        dark -> Brush.linearGradient(listOf(c.running.copy(alpha = 0.32f), c.accent.copy(alpha = 0.24f), Color.White.copy(alpha = 0.08f)))
        else -> Brush.linearGradient(listOf(c.accent.copy(alpha = 0.24f), c.running.copy(alpha = 0.18f), Color(0xFF0B1020).copy(alpha = 0.09f)))
    }
    val wellFill = when {
        blocked -> c.attention.copy(alpha = if (dark) 0.16f else 0.13f)
        dark -> Color(0xFF080A12).copy(alpha = 0.80f)
        else -> Color(0xFFE9ECF7).copy(alpha = 0.88f)
    }
    val wellStroke = if (blocked) c.attention.copy(alpha = if (dark) 0.34f else 0.28f) else c.accent.copy(alpha = if (dark) 0.22f else 0.16f)
    val glintColor = (if (dark) Color(0xFFB8F3FF) else c.running).copy(alpha = if (dark) 0.52f else 0.38f)

    Row(
        modifier = modifier
            .shadow(
                elevation = if (dark) 4.dp else 3.dp,
                shape = pillShape,
                ambientColor = if (blocked) c.attention else if (dark) c.running else c.accent,
                spotColor = if (dark) Color.Black else Color(0xFF0B1020),
            )
            .clip(pillShape)
            .background(fillBrush, pillShape)
            .border(0.85.dp, rimBrush, pillShape)
            .drawWithContent {
                drawContent()
                if (!blocked && !reduced) {
                    val (lead, w) = LiveBand.band(size.width, phase.value, 76.dp.toPx())
                    val strokePx = 1.dp.toPx()
                    val radius = size.height / 2f
                    drawRoundRect(
                        brush = Brush.horizontalGradient(listOf(Color.Transparent, glintColor, Color.Transparent), startX = lead, endX = lead + w),
                        topLeft = Offset(strokePx / 2f, strokePx / 2f),
                        size = Size(size.width - strokePx, size.height - strokePx),
                        cornerRadius = CornerRadius(radius, radius),
                        style = Stroke(strokePx),
                    )
                }
            }
            .padding(start = edgePad, end = if (compact) 10.dp else 12.dp, top = edgePad, bottom = edgePad),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(if (compact) 7.dp else 8.dp),
    ) {
        Box(
            Modifier.size(wellSize).clip(CircleShape).background(wellFill).border(0.6.dp, wellStroke, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            glyph()
        }
        content()
    }
}

/** Delicate breathing cyan-indigo beacon dot for active mid-turn segment rows underneath the main telemetry pill. */
@Composable
fun OrbitLiveBeacon(phase: State<Float>, modifier: Modifier = Modifier, size: Dp = 5.5.dp) {
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    Canvas(modifier.size(size * 2.4f)) {
        val r = size.toPx() / 2f
        val center = Offset(this.size.width / 2f, this.size.height / 2f)
        if (reduced) {
            drawCircle(c.running.copy(alpha = 0.85f), r, center)
        } else {
            val wave = (0.5f + 0.5f * sin(2f * PI.toFloat() * phase.value - PI.toFloat() / 2f))
            val haloAlpha = (if (c.dark) 0.34f else 0.22f) * wave
            drawCircle(c.running.copy(alpha = haloAlpha), r * (1.7f + 0.6f * wave), center)
            drawCircle(lerp(c.accent, c.running, 0.35f + 0.55f * wave), r, center)
        }
    }
}

/** Small progress ring (quota, context, checklist). [fraction] null = unknown (dashed). */
@Composable
fun RingGauge(
    fraction: Float?,
    modifier: Modifier = Modifier,
    size: Dp = 14.dp,
    stroke: Dp = 2.dp,
    tint: Color = Leash.colors.accent,
) {
    val track = Leash.colors.textTertiary.copy(alpha = 0.35f)
    Canvas(modifier.size(size)) {
        val w = stroke.toPx()
        val inset = w / 2
        val arcSize = Size(this.size.width - w, this.size.height - w)
        drawArc(
            track, 0f, 360f, false, Offset(inset, inset), arcSize,
            style = Stroke(w, pathEffect = if (fraction == null) PathEffect.dashPathEffect(floatArrayOf(2.dp.toPx(), 2.dp.toPx())) else null),
        )
        if (fraction != null) {
            drawArc(tint, -90f, 360f * fraction.coerceIn(0.02f, 1f), false, Offset(inset, inset), arcSize, style = Stroke(w, cap = StrokeCap.Round))
        }
    }
}

/** The platform's indeterminate spinner, thin and quiet, sized for the line it sits in. For "busy", not a live turn. */
@Composable
fun Spinner(modifier: Modifier = Modifier, size: Dp = 16.dp, color: Color = Leash.colors.textSecondary, label: String? = null) {
    val density = LocalDensity.current
    CircularProgressIndicator(
        modifier = modifier.size(size).semantics { if (label != null) contentDescription = label },
        color = color,
        strokeWidth = with(density) { max(1.5f, size.toPx() / 8f).toDp() },
        trackColor = Color.Transparent,
        strokeCap = StrokeCap.Round,
    )
}
