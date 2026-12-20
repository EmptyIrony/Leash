package dev.leash.personal.desktop.usage

import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.QuotaFormat
import dev.leash.personal.desktop.ui.DeskTooltip
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.quota.quotaAgoText
import kotlinx.coroutines.delay

// Pieces the usage workspace, the quota sheet and the debrief share (ios LeashMac Usage/): the raised card with its hairline,
// the tinted section header, the small capsule badge, the 22 dp refresh glyph, and a clock that ticks for "Updated … ago".

/** The Mac's raised card: bgRaised, a 14 dp continuous corner, a hairline drawn over the clipped content. */
@Composable
fun Modifier.usageCard(radius: Dp = 14.dp): Modifier {
    val shape = ContinuousShape(radius)
    return clip(shape).background(Leash.colors.bgRaised).border(1.dp, Leash.colors.hairline, shape)
}

/** The current time, moving on every [everyMs] while on screen (ios TimelineView(.periodic)). */
@Composable
fun rememberTicker(everyMs: Long): Long {
    val now by produceState(Clock.now(), everyMs) {
        while (true) {
            delay(everyMs)
            value = Clock.now()
        }
    }
    return now
}

/** "just now", "5 min ago" for a time before [nowMs]. */
@Composable
fun agoText(atMs: Long, nowMs: Long): String = quotaAgoText(QuotaFormat.ago(atMs, nowMs))

/** A card's header bar: the title in quiet semibold over the faint sunken tint, then whatever [trailing] adds. */
@Composable
fun CardHeaderBar(title: String, horizontal: Dp = 16.dp, trailing: @Composable () -> Unit = {}) {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().background(c.bgSunken.copy(alpha = 0.45f)).padding(horizontal = horizontal, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, style = DeskType.of(12.5f, FontWeight.SemiBold), color = c.textSecondary, modifier = Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        trailing()
    }
}

/** A thin rule across a card. */
@Composable
fun CardRule(modifier: Modifier = Modifier, color: Color = Leash.colors.hairline) {
    Box(modifier.fillMaxWidth().height(1.dp).background(color))
}

/** A small capsule tag on the sunken fill ("Max", "Ledger", "Est.", "CLI $0.80"). */
@Composable
fun MetaBadge(text: String, size: Float = 10.5f, ink: Color = Leash.colors.textSecondary, fill: Color = Leash.colors.bgSunken, vertical: Dp = 1.5.dp, horizontal: Dp = 7.dp) {
    val c = Leash.colors
    Text(
        text,
        style = DeskType.of(size, FontWeight.Medium),
        color = ink,
        maxLines = 1,
        modifier = Modifier.clip(LeashShapes.capsule).background(fill).border(1.dp, c.hairline, LeashShapes.capsule).padding(horizontal = horizontal, vertical = vertical),
    )
}

/** The 22 dp refresh glyph with a hover fill; a spinner while [busy]. */
@Composable
fun RefreshGlyph(busy: Boolean, enabled: Boolean, help: String, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    DeskTooltip(help) {
        Box(
            Modifier.size(22.dp)
                .alpha(if (enabled || busy) 1f else 0.4f)
                .pressable(enabled && !busy, PressScale.Compact, onClickLabel = help, onClick = onClick)
                .deskHover(cornerRadius = 5.dp, source = source),
            contentAlignment = Alignment.Center,
        ) {
            if (busy) Spinner(size = 12.dp) else Icon(LeashIcons.refresh, help, Modifier.size(14.dp), tint = Leash.colors.textSecondary)
        }
    }
}

/**
 * A sheet body's own shortcuts (ios keyboardShortcut on its buttons): takes focus once shown, so its keys reach [onKey] while the
 * sheet's Escape (an ancestor's preview handler) still closes it.
 */
@Composable
fun Modifier.sheetKeys(onKey: (KeyEvent) -> Boolean): Modifier {
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    return focusRequester(focus).onKeyEvent { e -> e.type == KeyEventType.KeyDown && onKey(e) }.focusable()
}

/** The continuous shape of a usage card. */
fun usageCardShape(radius: Dp = 14.dp) = ContinuousShape(radius)
