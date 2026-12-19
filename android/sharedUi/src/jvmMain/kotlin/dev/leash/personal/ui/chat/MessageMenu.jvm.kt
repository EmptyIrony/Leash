package dev.leash.personal.ui.chat

import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.Leash

@Composable
internal actual fun SelectableText(text: String, modifier: Modifier) {
    SelectionContainer(modifier.verticalScroll(rememberScrollState())) {
        Text(
            text, Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp, bottom = 32.dp),
            style = Leash.type.body.copy(lineHeight = Leash.type.body.fontSize * 1.15f), color = Leash.colors.textPrimary,
        )
    }
}

// a desktop has no haptics
@Composable
internal actual fun rememberLongPressFeedback(): () -> Unit = {}
