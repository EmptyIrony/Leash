package dev.leash.personal.desktop.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash

// The Settings window's grouped form (ios Form with .formStyle(.grouped)): a quiet section title, a raised card of rows split
// by hairlines, and a footnote under it.

/** One grouped section: [title] over a raised card holding [content]'s rows, [footer] under it. */
@Composable
internal fun FormSection(title: String?, footer: String? = null, content: @Composable ColumnScope.() -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(10.dp)
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (title != null) Text(title, style = DeskType.of(12f, FontWeight.SemiBold), color = c.textSecondary, modifier = Modifier.padding(start = 4.dp))
        Column(Modifier.fillMaxWidth().clip(shape).background(c.bgRaised).border(1.dp, Desk.colors.cardBorder, shape), content = content)
        if (footer != null) Text(footer, style = DeskType.of(11.5f), color = c.textTertiary, modifier = Modifier.padding(horizontal = 4.dp))
    }
}

/** A hairline between two rows of a section, inset as macOS insets them. */
@Composable
internal fun FormDivider() {
    Box(Modifier.padding(start = 12.dp).fillMaxWidth().height(1.dp).background(Leash.colors.hairline))
}

/** A row: [label] (and a quieter [detail] under it) on the left, [trailing] on the right. */
@Composable
internal fun FormRow(label: String, detail: String? = null, detailColor: Color? = null, trailing: @Composable RowScope.() -> Unit = {}) {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().heightIn(min = 38.dp).padding(horizontal = 12.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
            Text(label, style = DeskType.of(13f), color = c.textPrimary)
            if (detail != null) Text(detail, style = DeskType.of(11.5f), color = detailColor ?: c.textSecondary)
        }
        trailing()
    }
}

/** A free row for anything that is not label + control. */
@Composable
internal fun FormBlock(content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 9.dp), verticalArrangement = Arrangement.spacedBy(6.dp), content = content)
}

/** Runs [action] on Enter (a field's submit). */
internal fun Modifier.onEnter(action: () -> Unit): Modifier = onPreviewKeyEvent { e ->
    if (e.type == KeyEventType.KeyDown && (e.key == Key.Enter || e.key == Key.NumPadEnter)) {
        action()
        true
    } else {
        false
    }
}

/** A status dot. */
@Composable
internal fun FormDot(color: Color, size: Dp = 7.dp) {
    Box(Modifier.size(size).clip(CircleShape).background(color))
}

/** A one-line field in a sunken well; [secret] masks it (the token, the API key). */
@Composable
internal fun FormField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    secret: Boolean = false,
    mono: Boolean = false,
    singleLine: Boolean = true,
    minLines: Int = 1,
    maxLines: Int = 1,
) {
    val c = Leash.colors
    var focused by remember { mutableStateOf(false) }
    val shape = ContinuousShape(DeskRadius.inset)
    val style: TextStyle = DeskType.of(if (mono) 12f else 13f, mono = mono)
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        singleLine = singleLine,
        minLines = minLines,
        maxLines = if (singleLine) 1 else maxLines,
        textStyle = style.copy(color = c.textPrimary),
        cursorBrush = SolidColor(c.accent),
        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
        modifier = modifier.onFocusChanged { focused = it.isFocused },
        decorationBox = { inner ->
            Box(
                Modifier.fillMaxWidth().background(c.bgSunken, shape)
                    .border(1.dp, if (focused) c.accent.copy(alpha = 0.65f) else c.hairline, shape)
                    .padding(horizontal = 9.dp, vertical = 6.dp),
            ) {
                if (value.isEmpty()) Text(placeholder, style = style, color = c.textTertiary, maxLines = if (singleLine) 1 else maxLines, overflow = TextOverflow.Ellipsis)
                inner()
            }
        },
    )
}
