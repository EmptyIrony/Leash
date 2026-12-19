package dev.leash.personal.desktop.welcome

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable

// Small controls the Welcome screens share: a plain one-line field in a sunken well and a flat accent link button.

/** A one-line text field with its placeholder; [leading] / [trailing] sit inside the well the caller draws. */
@Composable
fun RowScope.DeskTextField(
    value: String,
    onValueChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
    style: TextStyle = DeskType.of(13f),
    secret: Boolean = false,
    enabled: Boolean = true,
) {
    val c = Leash.colors
    BasicTextField(
        value = value,
        onValueChange = onValueChange,
        singleLine = true,
        enabled = enabled,
        textStyle = style.copy(color = c.textPrimary),
        cursorBrush = SolidColor(c.accent),
        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
        keyboardOptions = KeyboardOptions.Default,
        modifier = modifier.weight(1f),
        decorationBox = { inner ->
            Box(contentAlignment = Alignment.CenterStart) {
                if (value.isEmpty()) Text(placeholder, style = style, color = c.textTertiary, maxLines = 1)
                inner()
            }
        },
    )
}

/** The round clear glyph at the end of a field. */
@Composable
fun FieldClearButton(label: String, size: Dp = 13.dp, onClick: () -> Unit) {
    Icon(Icons.Rounded.Cancel, label, Modifier.size(size).pressable(onClickLabel = label, onClick = onClick), tint = Leash.colors.textTertiary)
}

/** A flat accent link with its glyph (ios `Label` in a plain button with `macHover`). */
@Composable
fun AccentLinkButton(text: String, icon: ImageVector?, enabled: Boolean = true, onClick: () -> Unit) {
    val c = Leash.colors
    Row(
        Modifier.height(24.dp)
            .pressable(enabled, PressScale.Compact, onClickLabel = text, onClick = onClick)
            .deskHover(cornerRadius = 6.dp)
            .padding(horizontal = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        val tint = if (enabled) c.accent else c.accent.copy(alpha = 0.45f)
        if (icon != null) Icon(icon, null, Modifier.size(13.dp), tint = tint)
        Text(text, style = DeskType.of(12f, FontWeight.Medium), color = tint, maxLines = 1)
    }
}
