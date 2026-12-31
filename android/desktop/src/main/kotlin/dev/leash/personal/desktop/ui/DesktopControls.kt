package dev.leash.personal.desktop.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.TooltipArea
import androidx.compose.foundation.TooltipPlacement
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular

/** A pointer tooltip after a short hover (the Mac's `.help`). */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun DeskTooltip(text: String, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    TooltipArea(
        tooltip = {
            val shape = ContinuousShape(6.dp)
            Text(
                text,
                style = DeskType.of(11.5f),
                color = Leash.colors.textPrimary,
                modifier = Modifier.background(Leash.colors.panel, shape).border(1.dp, Leash.colors.hairline, shape).padding(horizontal = 8.dp, vertical = 4.dp),
            )
        },
        modifier = modifier,
        delayMillis = 600,
        tooltipPlacement = TooltipPlacement.CursorPoint(offset = DpOffset(0.dp, 16.dp)),
        content = content,
    )
}

/** A flat toolbar glyph (28 dp) with a hover fill and its tooltip. */
@Composable
fun ToolbarIconButton(icon: ImageVector, help: String, enabled: Boolean = true, tint: Color = Leash.colors.textSecondary, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    DeskTooltip(help) {
        Box(
            Modifier.size(28.dp)
                .alpha(if (enabled) 1f else 0.35f)
                .pressable(enabled, PressScale.Compact, onClickLabel = help, onClick = onClick)
                .deskHover(cornerRadius = 6.dp, source = source),
            contentAlignment = Alignment.Center,
        ) {
            Icon(icon, help, Modifier.size(17.dp), tint = tint)
        }
    }
}

/** Desktop-density button hierarchy (Mac `.glassProminent`, `.glass`, plain, destructive). */
enum class DeskButtonStyle { Prominent, Secondary, Plain, Destructive }

/**
 * Compact desktop push button (26 dp tall, 12 sp medium/semibold) whose variants all share one vertical centre line
 * and hover feedback. Never replaces the phone-sized shared [dev.leash.personal.ui.design.components.LeashButton].
 */
@Composable
fun DeskButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    style: DeskButtonStyle = DeskButtonStyle.Secondary,
    enabled: Boolean = true,
    busy: Boolean = false,
    icon: ImageVector? = null,
    minHeight: Dp = 26.dp,
    tint: Color? = null,
) {
    val c = Leash.colors
    val shape = ContinuousShape(7.dp)
    val source = remember { MutableInteractionSource() }
    val active = enabled && !busy
    val (fill, ink, stroke) = when (style) {
        DeskButtonStyle.Prominent -> Triple(
            if (active || busy) c.accentControl else c.hairline,
            if (active || busy) c.onAccent else c.textTertiary,
            Color.Transparent,
        )
        DeskButtonStyle.Secondary -> Triple(c.bgRaised, tint ?: c.textPrimary, c.hairline)
        DeskButtonStyle.Destructive -> Triple(c.danger.copy(alpha = 0.11f), c.danger, c.danger.copy(alpha = 0.30f))
        DeskButtonStyle.Plain -> Triple(Color.Transparent, tint ?: c.accent, Color.Transparent)
    }
    val horizontalPad = if (style == DeskButtonStyle.Plain) 6.dp else 10.dp
    val weight = if (style == DeskButtonStyle.Prominent) FontWeight.SemiBold else FontWeight.Medium
    Row(
        modifier
            .alpha(if (active || busy || style == DeskButtonStyle.Prominent) 1f else 0.42f)
            .pressable(active, PressScale.Compact, onClickLabel = text, onClick = onClick)
            .heightIn(min = minHeight)
            .background(fill, shape)
            .then(if (stroke != Color.Transparent) Modifier.border(1.dp, stroke, shape) else Modifier)
            .deskHover(cornerRadius = 7.dp, source = source)
            .padding(horizontal = horizontalPad),
        horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (busy) {
            Spinner(size = 12.dp, color = if (style == DeskButtonStyle.Prominent) c.onAccent else c.textSecondary)
        } else if (icon != null) {
            Icon(icon, null, Modifier.size(13.dp), tint = ink)
        }
        Text(text, style = DeskType.of(12f, weight), color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/**
 * A rolling integer count (SwiftUI `.contentTransition(.numericText())`): slides vertically up/down when [value]
 * changes, or cross-fades cleanly when Reduce Motion is active.
 */
@Composable
fun RollingCount(
    value: Int,
    style: TextStyle,
    color: Color,
    modifier: Modifier = Modifier,
    format: (Int) -> String = { it.toString() },
) {
    val reduced = LocalReduceMotion.current
    val quickFade = Motion.quick<Float>()
    val quickSlide = Motion.quick<androidx.compose.ui.unit.IntOffset>()
    AnimatedContent(
        targetState = value,
        modifier = modifier,
        transitionSpec = {
            if (reduced) {
                fadeIn(quickFade) togetherWith fadeOut(quickFade)
            } else {
                val up = targetState > initialState
                (slideInVertically(quickSlide) { h -> if (up) h / 2 else -h / 2 } + fadeIn(quickFade)) togetherWith
                    (slideOutVertically(quickSlide) { h -> if (up) -h / 2 else h / 2 } + fadeOut(quickFade))
            }
        },
        label = "rollingCount",
    ) { n ->
        Text(format(n), style = style.tabular(), color = color, maxLines = 1)
    }
}
