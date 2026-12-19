package dev.leash.personal.desktop.ui

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier

/**
 * The window's theme. [dark] is passed in (the window reads the system setting, the screenshot renderer sets it), so every
 * screen renders in both. Stand-in until :sharedUi has the Leash design system.
 */
@Composable
fun DesktopTheme(dark: Boolean, content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (dark) darkColorScheme() else lightColorScheme()) {
        Surface(Modifier.fillMaxSize()) { content() }
    }
}
