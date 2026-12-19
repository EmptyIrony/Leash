package dev.leash.personal.desktop.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.hoverable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.tabular

/**
 * The Mac app's own surfaces (ios Theme.swift, `#if os(macOS)`): a plain canvas behind the chat, sunken wells, hover and
 * selection fills, hairlines. The rest of the colours are the shared [dev.leash.personal.ui.design.Leash] tokens.
 */
@Immutable
data class DeskColors(
    /** The chat's canvas: plain white / deep neutral, no gradient behind the text. */
    val canvas: Color,
    /** A sent prompt's card in the transcript. */
    val promptBg: Color,
    val promptBorder: Color,
    /** The composer and the trays docked above it. */
    val cardBg: Color,
    val cardBorder: Color,
    /** Code blocks, diffs, shell output, the changes row; the sidebar's column. */
    val sunkenBg: Color,
    val sunkenBorder: Color,
    /** Pointer hover on rows and flat controls. */
    val hoverBg: Color,
    /** A selected sidebar row: a calm tint instead of the solid accent. */
    val selectedBg: Color,
    /** Title bar separator, composer and table rules. */
    val hairline: Color,
) {
    companion object {
        private fun c(rgb: Long, alpha: Float = 1f) = Color(0xFF000000 or rgb).copy(alpha = alpha)

        fun of(dark: Boolean): DeskColors = if (dark) {
            DeskColors(
                canvas = c(0x13151B), promptBg = c(0x1C1F29), promptBorder = c(0xFFFFFF, 0.08f),
                cardBg = c(0x1A1D26), cardBorder = c(0xFFFFFF, 0.12f),
                sunkenBg = c(0x161820), sunkenBorder = c(0xFFFFFF, 0.08f),
                hoverBg = c(0xFFFFFF, 0.07f), selectedBg = c(0x8088FF, 0.16f), hairline = c(0xFFFFFF, 0.09f),
            )
        } else {
            DeskColors(
                canvas = c(0xFFFFFF), promptBg = c(0xF4F5F8), promptBorder = c(0xE6E8F0),
                cardBg = c(0xFFFFFF), cardBorder = c(0xD5D9E4),
                sunkenBg = c(0xF7F8FA), sunkenBorder = c(0xE4E6EE),
                hoverBg = c(0x0F172A, 0.05f), selectedBg = c(0x4B50E6, 0.11f), hairline = c(0xE6E8EF),
            )
        }
    }
}

val LocalDeskColors = staticCompositionLocalOf { DeskColors.of(dark = false) }

/** The Mac's corner radii (ios Theme.Radius on macOS): tighter than the phone's. */
object DeskRadius {
    val composer: Dp = 16.dp
    val tray: Dp = 14.dp
    val bubble: Dp = 10.dp
    val card: Dp = 10.dp
    val row: Dp = 8.dp
    val inset: Dp = 8.dp
}

/** Window chrome sizes (ios Theme.MacFont): the sidebar, toolbars and meta lines stay put; reading text follows [DesktopTextScale]. */
object DeskType {
    private fun s(size: Float, weight: FontWeight = FontWeight.Normal, family: FontFamily = FontFamily.Default, line: Float = size * 1.3f) =
        TextStyle(fontSize = size.sp, lineHeight = line.sp, fontWeight = weight, fontFamily = family)

    /** Any one-off size the Mac names in points (sidebar rows, badges): the same number, as sp. */
    fun of(size: Float, weight: FontWeight = FontWeight.Normal, mono: Boolean = false): TextStyle =
        s(size, weight, if (mono) FontFamily.Monospace else FontFamily.Default)

    val meta = s(11.5f)
    val stats = s(11.5f, family = FontFamily.Monospace)
    val sidebarSection = s(12f, FontWeight.SemiBold)
    val sidebarTitle = s(13.5f, FontWeight.Medium)
    val sidebarMeta = s(11.5f)
    val sidebarFooter = s(11.5f).tabular()
    val trayTitle = s(13.5f, FontWeight.SemiBold)
    val trayBody = s(13f)
    val trayDetail = s(12f)
    val composerControl = s(12f, FontWeight.Medium)
    val title3 = s(15f, FontWeight.SemiBold)

    /** Reading text: 15 sp plus the View menu's zoom. */
    fun readingSize(zoom: Int): TextUnit = (15 + zoom).sp
}

/** Shorthand for the desktop's surfaces inside [DesktopTheme]. */
object Desk {
    val colors: DeskColors
        @Composable @ReadOnlyComposable get() = LocalDeskColors.current
}

/** A flat control's pointer hover (ios `macHover`): the hover fill comes and goes quickly; [active] holds the selected fill. */
@Composable
fun Modifier.deskHover(cornerRadius: Dp = 7.dp, active: Boolean = false, source: MutableInteractionSource? = null): Modifier {
    val interaction = source ?: remember { MutableInteractionSource() }
    val hovered by interaction.collectIsHoveredAsState()
    val target = when {
        active -> Desk.colors.selectedBg
        hovered -> Desk.colors.hoverBg
        else -> Color.Transparent
    }
    val fill by animateColorAsState(target, Motion.quick())
    return this.hoverable(interaction).background(fill, ContinuousShape(cornerRadius))
}
