package dev.leash.personal.desktop.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.TooltipArea
import androidx.compose.foundation.TooltipPlacement
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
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
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable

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
