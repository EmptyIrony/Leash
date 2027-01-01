package dev.leash.personal.desktop.ui

import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.StartOffset
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.asSkiaPath
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.addOutline
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import org.jetbrains.skia.FilterBlurMode
import org.jetbrains.skia.MaskFilter
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.SpringParams
import dev.leash.personal.ui.design.tabular

// The Mac's motion and polish primitives (ios App/MacMotionEffects.swift), shared by the desktop screens.

/** Three pulsing bars: a conversation or folder at work. Still (at 65%) with reduced motion. */
@Composable
fun LiveEqualizer(tint: Color = Leash.colors.running, height: Dp = 12.dp, modifier: Modifier = Modifier) {
    val reduced = LocalReduceMotion.current
    val bars = listOf(Triple(0.35f, 0.90f, 720 to 0), Triple(0.45f, 1.00f, 640 to 160), Triple(0.30f, 0.82f, 780 to 300))
    val transition = rememberInfiniteTransition()
    Row(modifier.height(height), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.Bottom) {
        for ((min, max, timing) in bars) {
            // read only while drawing: the bars move all the time a conversation works
            val scale = if (reduced) {
                null
            } else {
                transition.animateFloat(
                    min, max,
                    infiniteRepeatable(tween(timing.first, easing = FastOutSlowInEasing), RepeatMode.Reverse, StartOffset(timing.second)),
                )
            }
            Box(
                Modifier.width(2.2.dp).fillMaxHeight()
                    .graphicsLayer { scaleY = scale?.value ?: 0.65f; transformOrigin = TransformOrigin(0.5f, 1f) }
                    .clip(CircleShape).background(tint),
            )
        }
    }
}

/** A light beam sweeping along an active header or a focused composer's edge. */
@Composable
fun AuroraBeam(primary: Color, secondary: Color, modifier: Modifier = Modifier, height: Dp = 2.dp) {
    val reduced = LocalReduceMotion.current
    BoxWithConstraints(modifier.fillMaxWidth().height(height).clip(androidx.compose.ui.graphics.RectangleShape)) {
        Box(Modifier.fillMaxSize().background(primary.copy(alpha = 0.14f)))
        if (reduced) {
            Box(Modifier.fillMaxSize().background(Brush.horizontalGradient(listOf(primary, secondary))).graphicsLayer { alpha = 0.75f })
        } else {
            val phase = rememberInfiniteTransition().animateFloat(-0.55f, 1.15f, infiniteRepeatable(tween(1800, easing = FastOutSlowInEasing)))
            val w = maxOf(maxWidth * 0.48f, 120.dp)
            Box(
                Modifier.width(w).fillMaxHeight().graphicsLayer { translationX = maxWidth.toPx() * phase.value }
                    .background(Brush.horizontalGradient(listOf(Color.Transparent, primary.copy(alpha = 0.85f), secondary, primary.copy(alpha = 0.85f), Color.Transparent))),
            )
        }
    }
}

/** An agent's emblem with a restrained halo that breathes only while it works. */
@Composable
fun AgentOrb(agent: String, size: Dp = 48.dp, pulsing: Boolean = false, modifier: Modifier = Modifier) {
    val c = Leash.colors
    val primary = c.agentTint(agent)
    val reduced = LocalReduceMotion.current
    val breathe = if (pulsing && !reduced) {
        rememberInfiniteTransition().animateFloat(0.98f, 1.05f, infiniteRepeatable(tween(2600, easing = FastOutSlowInEasing), RepeatMode.Reverse))
    } else {
        null
    }
    Box(modifier.size(size * 1.45f), contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxSize().graphicsLayer {
            val s = breathe?.value ?: 0.98f
            scaleX = s
            scaleY = s
        }) {
            val r = size.toPx() * 0.78f
            drawCircle(Brush.radialGradient(listOf(primary.copy(alpha = if (pulsing) 0.22f else 0.12f), Color.Transparent), center, r), r)
        }
        Box(
            Modifier.size(size)
                .shadow(8.dp, CircleShape, ambientColor = primary.copy(alpha = 0.10f), spotColor = primary.copy(alpha = 0.10f))
                .background(c.bgRaised, CircleShape)
                .border(1.25.dp, Brush.linearGradient(listOf(primary.copy(alpha = 0.45f), primary.copy(alpha = 0.22f))), CircleShape),
            contentAlignment = Alignment.Center,
        ) { AgentIcon(agent, size * 0.5f) }
    }
}

/** A springy ring for context-window and quota telemetry. */
@Composable
fun TelemetryRing(
    fraction: Double,
    tint: Color,
    label: String,
    modifier: Modifier = Modifier,
    size: Dp = 56.dp,
    lineWidth: Dp = 5.5.dp,
    sublabel: String? = null,
) {
    val spring = SpringParams.swiftUI(0.55, 0.15)
    val clamped by animateFloatAsState(fraction.coerceIn(0.0, 1.0).toFloat(), spring(spring.dampingRatio, spring.stiffness))
    val track = Desk.colors.hairline
    Box(modifier.size(size), contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxSize()) {
            val w = lineWidth.toPx()
            val inset = w / 2
            val arc = androidx.compose.ui.geometry.Size(this.size.width - w, this.size.height - w)
            drawCircle(track, radius = (this.size.minDimension - w) / 2, style = Stroke(w))
            rotate(-90f) {
                drawArc(
                    Brush.sweepGradient(listOf(tint.copy(alpha = 0.7f), tint)), 0f, 360f * clamped, false,
                    topLeft = Offset(inset, inset), size = arc, style = Stroke(w, cap = StrokeCap.Round),
                )
            }
        }
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(label, style = DeskType.of(size.value * 0.24f, FontWeight.Bold).tabular(), color = Leash.colors.textPrimary)
            if (sublabel != null) Text(sublabel, style = DeskType.of(9f, FontWeight.Medium), color = Leash.colors.textTertiary)
        }
    }
}

/** A keycap that teaches a shortcut ("Ctrl+K"). */
@Composable
fun Keycap(text: String, modifier: Modifier = Modifier) {
    val shape = ContinuousShape(5.dp)
    Text(
        text,
        style = DeskType.of(10.5f, FontWeight.SemiBold, mono = true),
        color = Leash.colors.textSecondary,
        modifier = modifier
            .background(Leash.colors.bgRaised.copy(alpha = 0.75f), shape)
            .border(0.75.dp, Desk.colors.hairline, shape)
            .padding(horizontal = 5.5.dp, vertical = 2.dp),
    )
}

/**
 * A soft drop shadow under a floating card (ios macGlassShadow): the card's shape blurred by [radius] (SwiftUI's shadow
 * radius, about two sigma) in [color], moved down by [y], and only outside the card, so a see-through card stays clean.
 */
fun Modifier.deskShadow(shape: Shape, color: Color = Color.Black.copy(alpha = 0.22f), radius: Dp = 36.dp, y: Dp = 0.dp): Modifier =
    drawBehind {
        val card = Path().apply { addOutline(shape.createOutline(size, layoutDirection, this@drawBehind)) }
        val paint = org.jetbrains.skia.Paint().apply {
            this.color = color.toArgb()
            maskFilter = MaskFilter.makeBlur(FilterBlurMode.NORMAL, radius.toPx() / 2f)
        }
        val dy = y.toPx()
        clipPath(card, ClipOp.Difference) {
            drawIntoCanvas { canvas ->
                val skia = canvas.nativeCanvas
                skia.save()
                skia.translate(0f, dy)
                skia.drawPath(card.asSkiaPath(), paint)
                skia.restore()
            }
        }
    }
