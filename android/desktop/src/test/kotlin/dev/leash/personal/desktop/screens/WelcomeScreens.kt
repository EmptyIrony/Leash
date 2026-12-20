package dev.leash.personal.desktop.screens

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.welcome.DesktopFolderBrowserSheet
import dev.leash.personal.desktop.welcome.LocalWelcomeEnvironment
import dev.leash.personal.desktop.welcome.WelcomeEnvironment
import dev.leash.personal.ui.welcome.BatteryState
import java.time.LocalDateTime

/** The Welcome screens' outside world, fixed: no clipboard, a set name, battery and time (not the worker's). */
private val fixedWelcome = WelcomeEnvironment(
    clipboardText = { null },
    battery = { BatteryState(76, charging = false) },
    userName = { "Alex" },
    now = { LocalDateTime.of(2026, 12, 16, 10, 30) },
)

/** [DesktopRoot] (or [content]) with the fixed Welcome environment. */
@Composable
fun WelcomeRoot(shell: DesktopShell, content: @Composable () -> Unit = { DesktopRoot(shell) }) {
    CompositionLocalProvider(LocalWelcomeEnvironment provides fixedWelcome) { content() }
}

/** The bridge's folder browser over the welcome screen, at the demo home. */
@Composable
fun FolderBrowserScreen(shell: DesktopShell) = WelcomeRoot(shell) {
    Box {
        DesktopRoot(shell)
        // DesktopRoot provides the shell only inside itself; the sheet sits beside it here
        CompositionLocalProvider(LocalDesktopShell provides shell) {
            DesktopFolderBrowserSheet(visible = true, initialPath = null, agent = "agy", onPick = {}, onDismiss = {})
        }
    }
}
