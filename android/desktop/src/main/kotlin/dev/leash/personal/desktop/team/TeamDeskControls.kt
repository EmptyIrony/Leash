package dev.leash.personal.desktop.team

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.isSecondaryPressed
import androidx.compose.ui.input.pointer.onPointerEvent
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.team_desk_ok
import dev.leash.personal.desktop.res.team_desk_problem_title
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.deskShadow
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.team.TeamStrings
import org.jetbrains.compose.resources.stringResource

// Small controls the desktop Team screens share: the Mac's small glass / prominent buttons, a rounded text field, count pills,
// right-click and hover hooks, a popover anchored under its owner, and the confirmation / problem dialogs.

/** How a [TeamButton] looks: the Mac's `.glass`, `.glassProminent`, a borderless accent label, or destructive. */
enum class TeamButtonKind { Glass, Prominent, Plain, Destructive }

/** A Mac push button: small (24 dp) by default, large (30 dp) in sheet footers. */
@Composable
fun TeamButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    kind: TeamButtonKind = TeamButtonKind.Glass,
    enabled: Boolean = true,
    large: Boolean = false,
    icon: ImageVector? = null,
) {
    val c = Leash.colors
    val shape = ContinuousShape(if (large) 8.dp else 7.dp)
    val source = remember { MutableInteractionSource() }
    val (fill, ink, stroke) = when (kind) {
        TeamButtonKind.Prominent -> Triple(if (enabled) c.accentControl else c.hairline, if (enabled) c.onAccent else c.textTertiary, Color.Transparent)
        TeamButtonKind.Glass -> Triple(c.bgRaised, c.textPrimary, c.hairline)
        TeamButtonKind.Plain -> Triple(Color.Transparent, c.accent, Color.Transparent)
        TeamButtonKind.Destructive -> Triple(c.danger.copy(alpha = 0.1f), c.danger, c.danger.copy(alpha = 0.3f))
    }
    Row(
        modifier
            .alpha(if (enabled || kind == TeamButtonKind.Prominent) 1f else 0.45f)
            .pressable(enabled, PressScale.Compact, onClickLabel = text, onClick = onClick)
            .heightIn(min = if (large) 30.dp else 24.dp)
            .background(fill, shape)
            .border(1.dp, stroke, shape)
            .deskHover(if (large) 8.dp else 7.dp, source = source)
            .padding(horizontal = if (kind == TeamButtonKind.Plain) 4.dp else if (large) 14.dp else 10.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (icon != null) Icon(icon, null, Modifier.size(if (large) 14.dp else 12.dp), tint = ink)
        Text(text, style = DeskType.of(if (large) 13f else 12f, FontWeight.Medium), color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/**
 * A rounded text field on a sunken well (the Mac's `.roundedBorder`), accent-ringed while focused. With [onSubmit], Enter
 * submits and Shift+Enter starts a new line.
 */
@Composable
fun TeamField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    singleLine: Boolean = true,
    minLines: Int = 1,
    maxLines: Int = if (singleLine) 1 else 6,
    enabled: Boolean = true,
    style: TextStyle = DeskType.of(13f),
    bordered: Boolean = true,
    focus: FocusRequester? = null,
    onSubmit: (() -> Unit)? = null,
) {
    val c = Leash.colors
    var focused by remember { mutableStateOf(false) }
    val shape = ContinuousShape(DeskRadius.inset)
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        enabled = enabled,
        singleLine = singleLine,
        minLines = minLines,
        maxLines = maxLines,
        textStyle = style.copy(color = c.textPrimary),
        cursorBrush = SolidColor(c.accent),
        modifier = modifier
            .then(if (focus != null) Modifier.focusRequester(focus) else Modifier)
            .onFocusChanged { focused = it.isFocused }
            .onPreviewKeyEvent { e ->
                if (onSubmit != null && e.type == KeyEventType.KeyDown && (e.key == Key.Enter || e.key == Key.NumPadEnter) && !e.isShiftPressed) {
                    onSubmit()
                    true
                } else {
                    false
                }
            },
        decorationBox = { inner ->
            Box(
                Modifier.fillMaxWidth()
                    .then(
                        if (bordered) Modifier.background(c.bgSunken, shape).border(1.dp, if (focused) c.accent.copy(alpha = 0.65f) else c.hairline, shape).padding(horizontal = 9.dp, vertical = 6.dp)
                        else Modifier,
                    ),
            ) {
                if (value.isEmpty()) Text(placeholder, style = style, color = c.textTertiary, maxLines = if (singleLine) 1 else maxLines, overflow = TextOverflow.Ellipsis)
                inner()
            }
        },
    )
}

/** A small count in a capsule (thread counts on headers and nodes). */
@Composable
fun TeamCountPill(n: Int, ink: Color, fill: Color, modifier: Modifier = Modifier) {
    Text(
        n.toString(),
        style = DeskType.of(10.5f, FontWeight.Bold).tabular(),
        color = ink,
        modifier = modifier.background(fill, LeashShapes.capsule).padding(horizontal = 6.dp, vertical = 1.dp),
    )
}

/** A right click calls [onMenu] (the item's context menu). */
@OptIn(ExperimentalComposeUiApi::class)
fun Modifier.onRightClick(onMenu: () -> Unit): Modifier =
    onPointerEvent(PointerEventType.Press) { e -> if (e.buttons.isSecondaryPressed && e.changes.none { it.isConsumed }) onMenu() }

/** Calls [onChange] as the pointer enters (true) and leaves (false). */
@OptIn(ExperimentalComposeUiApi::class)
fun Modifier.onHoverChange(onChange: (Boolean) -> Unit): Modifier =
    onPointerEvent(PointerEventType.Enter) { onChange(true) }.onPointerEvent(PointerEventType.Exit) { onChange(false) }

/** Places a popover centred under its anchor (above it when there is no room below), kept inside the window. */
private object BelowAnchor : PopupPositionProvider {
    override fun calculatePosition(anchorBounds: IntRect, windowSize: IntSize, layoutDirection: LayoutDirection, popupContentSize: IntSize): IntOffset {
        val gap = 6
        val x = (anchorBounds.center.x - popupContentSize.width / 2).coerceIn(8, maxOf(8, windowSize.width - popupContentSize.width - 8))
        val below = anchorBounds.bottom + gap
        val y = if (below + popupContentSize.height <= windowSize.height - 8) below else maxOf(8, anchorBounds.top - gap - popupContentSize.height)
        return IntOffset(x, y)
    }
}

/**
 * A popover under the composable it sits in (the Mac's `.popover(arrowEdge: .bottom)`): a raised panel [width] wide. A click
 * outside or Esc calls [onDismiss].
 */
@Composable
fun TeamPopover(visible: Boolean, onDismiss: () -> Unit, width: Dp = 380.dp, content: @Composable ColumnScope.() -> Unit) {
    if (!visible) return
    val c = Leash.colors
    val shape = ContinuousShape(DeskRadius.tray)
    Popup(popupPositionProvider = BelowAnchor, onDismissRequest = onDismiss, properties = PopupProperties(focusable = true)) {
        Column(
            Modifier.width(width)
                .deskShadow(shape, Color.Black.copy(alpha = 0.22f), 24.dp)
                .background(c.panel, shape)
                .border(1.dp, Desk.colors.cardBorder, shape)
                .onPreviewKeyEvent { e -> if (e.type == KeyEventType.KeyDown && e.key == Key.Escape) { onDismiss(); true } else false }
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
            content = content,
        )
    }
}

/** A confirmation (ios confirmationDialog): a title, what happens, Cancel and the action. */
@Composable
fun TeamConfirmDialog(
    visible: Boolean,
    title: String,
    message: String,
    confirm: String,
    destructive: Boolean,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    DesktopSheet(visible, onDismiss, maxWidth = 440.dp) {
        Column(Modifier.padding(start = 20.dp, end = 20.dp, top = 18.dp, bottom = 14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(title, style = DeskType.title3, color = Leash.colors.textPrimary)
            Text(message, style = DeskType.of(12.5f), color = Leash.colors.textSecondary)
        }
        SheetFooter {
            TeamButton(TeamStrings.cancel, onDismiss, large = true)
            TeamButton(confirm, { onDismiss(); onConfirm() }, kind = if (destructive) TeamButtonKind.Destructive else TeamButtonKind.Prominent, large = true)
        }
    }
}

/** An action the bridge refused (ios "Couldn’t Do That" alert). */
@Composable
fun TeamProblemDialog(problem: String?, onDismiss: () -> Unit) {
    val shown = remember { mutableStateOf("") }
    if (problem != null) shown.value = problem
    DesktopSheet(problem != null, onDismiss, maxWidth = 420.dp) {
        Column(Modifier.padding(start = 20.dp, end = 20.dp, top = 18.dp, bottom = 14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(stringResource(Res.string.team_desk_problem_title), style = DeskType.title3, color = Leash.colors.textPrimary)
            Text(shown.value, style = DeskType.of(12.5f), color = Leash.colors.textSecondary)
        }
        SheetFooter {
            Spacer(Modifier.width(0.dp))
            TeamButton(stringResource(Res.string.team_desk_ok), onDismiss, kind = TeamButtonKind.Prominent, large = true)
        }
    }
}
