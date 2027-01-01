package dev.leash.personal.desktop.app

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import dev.leash.personal.desktop.settings.DesktopSettingsView
import dev.leash.personal.desktop.settings.SettingsTab
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.LocalTextScale
import dev.leash.personal.desktop.ui.LocalToolbarHost
import dev.leash.personal.desktop.ui.ToolbarHost
import dev.leash.personal.ui.components.LocalAppModel

/**
 * The Settings window's content (Ctrl+,; ios Settings scene): the same shell and model as the main window, with a toolbar host
 * of its own so nothing in Settings touches the main window's toolbar.
 */
@Composable
fun DesktopSettingsRoot(shell: DesktopShell) = DesktopSettingsRoot(shell, null)

/** On a given tab, for the rendered screens. */
@Composable
internal fun DesktopSettingsRoot(shell: DesktopShell, tab: SettingsTab?, scrolledToEnd: Boolean = false) {
    val toolbar = remember { ToolbarHost() }
    CompositionLocalProvider(
        LocalDesktopShell provides shell,
        LocalAppModel provides shell.model,
        LocalTextScale provides shell.textScale,
        LocalToolbarHost provides toolbar,
    ) {
        Box(Modifier.fillMaxSize().background(Desk.colors.canvas)) {
            DesktopSettingsView(tab, scrolledToEnd)
            // like the Mac's Settings, where only the close button does something
            LocalTitleBar.current?.let { WindowButtons(it, Modifier.align(Alignment.TopEnd), buttons = listOf(WindowButton.Close)) }
        }
    }
}
