package dev.leash.personal.desktop.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.shell_close
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.MotionCurve
import dev.leash.personal.ui.design.pressable
import org.jetbrains.compose.resources.stringResource

// The Mac's modal sheets share one grammar (ios App/MacSheetChrome.swift): a flat surface, a title with a line under it and a
// round close button, raised cards and sunken wells drawn with a hairline, and a footer of buttons under a divider. Sheets are
// drawn in the window ([DesktopSheet]), as the Mac attaches them to it.

/**
 * A sheet over the window: the dimmed window behind, the sheet centred near the top. Esc and a click outside call [onDismiss].
 */
@Composable
fun DesktopSheet(visible: Boolean, onDismiss: () -> Unit, modifier: Modifier = Modifier, maxWidth: Dp = 640.dp, content: @Composable ColumnScope.() -> Unit) {
    val reduced = LocalReduceMotion.current
    val c = Leash.colors
    AnimatedVisibility(visible, enter = fadeIn(MotionCurve.Quick.spec(reduced)), exit = fadeOut(MotionCurve.Quick.spec(reduced))) {
        val focus = remember { FocusRequester() }
        LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
        Box(
            Modifier.fillMaxSize()
                .background(c.scrim)
                .clickable(remember { MutableInteractionSource() }, indication = null, onClick = onDismiss)
                .onPreviewKeyEvent { e ->
                    if (e.type == KeyEventType.KeyDown && e.key == Key.Escape) { onDismiss(); true } else false
                }
                .focusRequester(focus)
                .focusable(),
            contentAlignment = Alignment.TopCenter,
        ) {
            val shape = ContinuousShape(DeskRadius.tray)
            Column(
                modifier
                    .padding(top = 48.dp, bottom = 32.dp, start = 24.dp, end = 24.dp)
                    .widthIn(max = maxWidth)
                    .deskShadow(shape, Color.Black.copy(alpha = 0.25f), 30.dp)
                    .background(c.bgBase, shape)
                    .border(1.dp, Desk.colors.cardBorder, shape)
                    // clicks inside the sheet stay there
                    .clickable(remember { MutableInteractionSource() }, indication = null, onClick = {}),
                content = content,
            )
        }
    }
}

/** A sheet's title, a quieter line under it, an optional accessory and the round close button. */
@Composable
fun SheetHeader(
    title: String,
    close: () -> Unit,
    subtitle: String? = null,
    accessory: @Composable RowScope.() -> Unit = {},
) {
    Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = 18.dp, bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = DeskType.title3, color = Leash.colors.textPrimary)
            if (subtitle != null) Text(subtitle, style = DeskType.of(12f), color = Leash.colors.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        accessory()
        SheetCloseButton(close)
    }
}

/** The 26 dp round close button at a sheet's top trailing corner. */
@Composable
fun SheetCloseButton(action: () -> Unit) {
    val label = stringResource(Res.string.shell_close)
    Box(
        Modifier.size(26.dp).pressable(onClickLabel = label, onClick = action).background(Leash.colors.bgSunken, CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Icon(LeashIcons.close, label, Modifier.size(13.dp), tint = Leash.colors.textSecondary)
    }
}

/** A divider, then a hint or status on the leading side and the sheet's buttons on the trailing side. */
@Composable
fun SheetFooter(leading: @Composable RowScope.() -> Unit = {}, actions: @Composable RowScope.() -> Unit) {
    Column {
        Box(Modifier.fillMaxWidth().height(1.dp).background(Leash.colors.hairline))
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 14.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            leading()
            Spacer(Modifier.weight(1f))
            actions()
        }
    }
}

/** A section's small semibold label. */
@Composable
fun SheetSectionLabel(text: String, modifier: Modifier = Modifier) {
    Text(text, style = DeskType.sidebarSection, color = Leash.colors.textSecondary, modifier = modifier)
}

/** A one-line notice inside a sheet: amber for an agent that is not running, red for an error. */
@Composable
fun SheetBanner(text: String, icon: ImageVector, tint: Color, modifier: Modifier = Modifier, bordered: Boolean = true) {
    val shape = ContinuousShape(DeskRadius.inset)
    Row(
        modifier.fillMaxWidth()
            .background(tint.copy(alpha = 0.09f), shape)
            .then(if (bordered) Modifier.border(1.dp, tint.copy(alpha = 0.35f), shape) else Modifier)
            .padding(horizontal = 10.dp, vertical = 7.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, Modifier.size(13.dp), tint = tint)
        Text(text, style = DeskType.of(12f), color = tint)
    }
}

/** An error, as New Thread shows one. */
@Composable
fun SheetErrorBanner(message: String, modifier: Modifier = Modifier) =
    SheetBanner(message, LeashIcons.warning, Leash.colors.danger, modifier, bordered = false)

/** The sheets' sunken surface: inputs, list wells, quota cells. */
@Composable
fun Modifier.sheetSunken(cornerRadius: Dp = DeskRadius.inset, stroke: Color = Leash.colors.hairline): Modifier {
    val shape = ContinuousShape(cornerRadius)
    return background(Leash.colors.bgSunken, shape).border(1.dp, stroke, shape)
}

/** The sheets' raised card. */
@Composable
fun Modifier.sheetRaised(cornerRadius: Dp = DeskRadius.card): Modifier {
    val shape = ContinuousShape(cornerRadius)
    return background(Leash.colors.bgRaised, shape).border(1.dp, Leash.colors.hairline, shape)
}
