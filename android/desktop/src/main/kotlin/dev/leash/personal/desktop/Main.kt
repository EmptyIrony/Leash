package dev.leash.personal.desktop

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.awt.ComposeWindow
import androidx.compose.ui.window.Tray
import androidx.compose.ui.window.Window
import androidx.compose.ui.window.WindowPosition
import androidx.compose.ui.window.WindowState
import androidx.compose.ui.window.application
import androidx.compose.ui.window.isTraySupported
import androidx.compose.ui.window.rememberWindowState
import dev.leash.personal.desktop.ambient.DeskPresence
import dev.leash.personal.desktop.ambient.DesktopAmbientPill
import dev.leash.personal.desktop.ambient.DesktopAmbientPillWindow
import dev.leash.personal.desktop.app.DesktopMenuBar
import dev.leash.personal.desktop.app.DesktopPrefs
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopSettingsRoot
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.app_name
import dev.leash.personal.desktop.res.cmd_settings
import dev.leash.personal.desktop.res.tray_quit
import dev.leash.personal.desktop.res.tray_show
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.design.LeashPalette
import java.awt.Dimension
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import org.jetbrains.compose.resources.stringResource

/** `--demo`: run on the scripted demo bridge (settings in memory, the real settings.json untouched). */
@OptIn(FlowPreview::class)
fun main(args: Array<String>) {
    // for scripts that start the app and must stop exactly this process
    System.err.println("Leash desktop pid=" + ProcessHandle.current().pid())
    val app = DesktopApp(demo = "--demo" in args)
    val shell = app.shell
    app.start()
    application {
        val windowState = rememberWindowState(size = savedSize(app.prefs), position = savedPosition(app.prefs))
        // closing the window hides it to the tray (the Mac keeps running with no window); without a tray it quits
        var visible by remember { mutableStateOf(true) }
        var settingsOpen by remember { mutableStateOf(false) }
        val pill = shell.ambientPill as? DesktopAmbientPill
        // someone at this PC (unlocked, this session connected, no screen saver; ios DeskPresence): a locked PC with Leash
        // in front must not count as reading the chat. Nothing announces a lock here, so look every 15 s
        var present by remember { mutableStateOf(DeskPresence.isPresent) }
        LaunchedEffect(Unit) {
            while (true) {
                delay(PRESENCE_CLOCK_MS)
                present = DeskPresence.isPresent
            }
        }
        // the AWT window, for bringing it to the front from the tray or an open request
        val frame = remember { arrayOfNulls<ComposeWindow>(1) }
        val show: () -> Unit = {
            visible = true
            windowState.isMinimized = false
            frame[0]?.let { w ->
                w.toFront()
                w.requestFocus()
            }
        }
        // a notification click or a leash:// link brings the window back even from the tray, where its content does not
        // recompose; DesktopRoot then opens the conversation
        LaunchedEffect(Unit) {
            app.model.state.map { it.openRequest }.distinctUntilChanged().collect { if (it != null) show() }
        }
        LaunchedEffect(Unit) {
            shell.showWindow = show
            shell.openSettings = { settingsOpen = true }
            shell.quit = ::exitApplication
        }
        if (isTraySupported) {
            Tray(
                icon = TrayIcon,
                state = app.hooks.tray,
                tooltip = stringResource(Res.string.app_name),
                onAction = show,
                menu = {
                    Item(stringResource(Res.string.tray_show), onClick = show)
                    Item(stringResource(Res.string.tray_quit), onClick = ::exitApplication)
                },
            )
        }
        Window(
            onCloseRequest = {
                if (isTraySupported) {
                    visible = false
                    // a hidden window may not recompose, so tell the model here that nothing is on screen
                    app.model.sceneChanged(false)
                    pill?.isMainWindowActive = false
                } else {
                    exitApplication()
                }
            },
            state = windowState,
            visible = visible,
            title = stringResource(Res.string.app_name),
        ) {
            LaunchedEffect(Unit) {
                window.minimumSize = Dimension(MIN_WIDTH, MIN_HEIGHT)
                frame[0] = window
            }
            // the model's "scene active": the window is shown and in front, so alerts stay quiet and open conversations count as seen
            val focused = LocalWindowInfo.current.isWindowFocused
            LaunchedEffect(focused, visible, windowState.isMinimized) { present = DeskPresence.isPresent }
            LaunchedEffect(focused, visible, windowState.isMinimized, present) {
                val active = focused && visible && !windowState.isMinimized
                pill?.isMainWindowActive = active
                app.model.sceneChanged(active && present)
                // ios refreshActivity: someone at this PC who sees Leash or its tray alerts, so the phones hold back
                val away = DeskPresence.reasonAway()
                val canAlert = isTraySupported
                app.model.deskChanged(away == null && (active || canAlert), away?.log ?: if (active || canAlert) null else NOTIFICATIONS_OFF)
            }
            LaunchedEffect(windowState) {
                snapshotFlow { windowState.position to windowState.size }.debounce(BOUNDS_SAVE_DELAY_MS).collect { saveBounds(app.prefs, windowState) }
            }
            DesktopMenuBar(shell)
            DesktopTheme(dark = isSystemInDarkTheme()) { DesktopRoot(shell) }
        }
        // the floating status pill (ios MacAmbientPillController): its own always-on-top window
        if (pill != null) DesktopAmbientPillWindow(shell, pill)
        if (settingsOpen) {
            Window(
                onCloseRequest = { settingsOpen = false },
                state = rememberWindowState(size = DpSize(640.dp, 560.dp)),
                title = stringResource(Res.string.cmd_settings).removeSuffix("…"),
                resizable = false,
            ) {
                DesktopTheme(dark = isSystemInDarkTheme()) { DesktopSettingsRoot(shell) }
            }
        }
    }
}

private const val MIN_WIDTH = 760
private const val MIN_HEIGHT = 560
private const val BOUNDS_SAVE_DELAY_MS = 500L
private const val PRESENCE_CLOCK_MS = 15_000L
/** For the bridge's log only (ios "notifications off"): no tray, so nothing here can alert. */
private const val NOTIFICATIONS_OFF = "notifications off"

/** The window's last size (1100 x 860 the first time), as the Mac's frame autosave. */
private fun savedSize(prefs: DesktopPrefs): DpSize {
    val w = prefs.double(DesktopPrefs.WINDOW_W) ?: return DpSize(1100.dp, 860.dp)
    val h = prefs.double(DesktopPrefs.WINDOW_H) ?: return DpSize(1100.dp, 860.dp)
    return DpSize(w.coerceAtLeast(MIN_WIDTH.toDouble()).dp, h.coerceAtLeast(MIN_HEIGHT.toDouble()).dp)
}

/** The window's last place, or centred the first time. */
private fun savedPosition(prefs: DesktopPrefs): WindowPosition {
    val x = prefs.double(DesktopPrefs.WINDOW_X) ?: return WindowPosition.PlatformDefault
    val y = prefs.double(DesktopPrefs.WINDOW_Y) ?: return WindowPosition.PlatformDefault
    return WindowPosition(x.dp, y.dp)
}

private fun saveBounds(prefs: DesktopPrefs, state: WindowState) {
    if (state.isMinimized) return
    val p = state.position
    if (p is WindowPosition.Absolute) {
        prefs.set(DesktopPrefs.WINDOW_X, p.x.value)
        prefs.set(DesktopPrefs.WINDOW_Y, p.y.value)
    }
    prefs.set(DesktopPrefs.WINDOW_W, state.size.width.value)
    prefs.set(DesktopPrefs.WINDOW_H, state.size.height.value)
}

/** The tray mark: a dot in Leash's accent. */
private object TrayIcon : Painter() {
    override val intrinsicSize = Size(256f, 256f)
    override fun DrawScope.onDraw() {
        drawCircle(Color(0xFF000000 or LeashPalette.accent.light), radius = size.minDimension * 0.4f, center = Offset(size.width / 2, size.height / 2))
    }
}
