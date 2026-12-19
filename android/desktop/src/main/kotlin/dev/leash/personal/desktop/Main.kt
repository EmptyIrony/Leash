package dev.leash.personal.desktop

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Tray
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.application
import androidx.compose.ui.window.isTraySupported
import androidx.compose.ui.window.rememberWindowState
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.app_name
import dev.leash.personal.desktop.res.tray_quit
import dev.leash.personal.desktop.res.tray_show
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.desktop.ui.PlaceholderScreen
import dev.leash.personal.ui.design.LeashPalette
import java.awt.Dimension
import org.jetbrains.compose.resources.stringResource

/** `--demo`: run on the scripted demo bridge (settings in memory, the real settings.json untouched). */
fun main(args: Array<String>) {
    // for scripts that start the app and must stop exactly this process
    System.err.println("Leash desktop pid=" + ProcessHandle.current().pid())
    val app = DesktopApp(demo = "--demo" in args)
    app.start()
    application {
        val windowState = rememberWindowState(size = DpSize(1100.dp, 860.dp))
        if (isTraySupported) {
            Tray(
                icon = TrayIcon,
                state = app.hooks.tray,
                tooltip = stringResource(Res.string.app_name),
                onAction = { windowState.isMinimized = false },
                menu = {
                    Item(stringResource(Res.string.tray_show), onClick = { windowState.isMinimized = false })
                    Item(stringResource(Res.string.tray_quit), onClick = ::exitApplication)
                },
            )
        }
        Window(onCloseRequest = ::exitApplication, state = windowState, title = stringResource(Res.string.app_name)) {
            LaunchedEffect(Unit) { window.minimumSize = Dimension(520, 560) }
            // the model's "scene active": the window is in front, so alerts stay quiet and open conversations count as seen
            val focused = LocalWindowInfo.current.isWindowFocused
            LaunchedEffect(focused, windowState.isMinimized) { app.model.sceneChanged(focused && !windowState.isMinimized) }
            DesktopTheme(dark = isSystemInDarkTheme()) { PlaceholderScreen(app.model) }
        }
    }
}

/** The tray mark: a dot in Leash's accent. */
private object TrayIcon : Painter() {
    override val intrinsicSize = Size(256f, 256f)
    override fun DrawScope.onDraw() {
        drawCircle(Color(0xFF000000 or LeashPalette.accent.light), radius = size.minDimension * 0.4f, center = Offset(size.width / 2, size.height / 2))
    }
}
