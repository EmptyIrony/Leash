package dev.leash.personal.desktop

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Modifier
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
import dev.leash.personal.desktop.app.AppIcon
import dev.leash.personal.desktop.app.DesktopPrefs
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopSettingsRoot
import dev.leash.personal.desktop.app.WindowChrome
import dev.leash.personal.desktop.app.runShortcut
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.app_name
import dev.leash.personal.desktop.res.cmd_settings
import dev.leash.personal.desktop.res.tray_quit
import dev.leash.personal.desktop.res.tray_show
import dev.leash.personal.desktop.ui.DesktopTheme
import java.awt.Dimension
import java.awt.EventQueue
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
        // someone at this PC (unlocked, this session connected, display on, no screen saver; ios DeskPresence): a locked PC
        // with Leash in front must not count as reading the chat. Only the display announces itself, so look every 15 s too
        var present by remember { mutableStateOf(DeskPresence.isPresent) }
        LaunchedEffect(Unit) {
            DeskPresence.start { EventQueue.invokeLater { present = DeskPresence.isPresent } }
            while (true) {
                delay(PRESENCE_CLOCK_MS)
                present = DeskPresence.isPresent
            }
        }
        // which Leash window has the keyboard (the pill never takes it): together, the Mac's "the app is active"
        var mainFocused by remember { mutableStateOf(false) }
        var settingsFocused by remember { mutableStateOf(false) }
        var activity by remember { mutableStateOf(WindowActivity(appActive = false, mainShown = true)) }
        LaunchedEffect(Unit) {
            snapshotFlow {
                val mainShown = visible && !windowState.isMinimized
                WindowActivity(appActive = (mainFocused && mainShown) || settingsFocused, mainShown = mainShown)
            }
                // focus moving between the main window and Settings passes through a moment with neither: let it settle first
                .debounce { if (it.appActive) 0L else FOCUS_SETTLE_MS }
                .distinctUntilChanged()
                .collect {
                    activity = it
                    present = DeskPresence.isPresent
                }
        }
        LaunchedEffect(activity, present) {
            // the main window shown with Leash in front (ios refreshActivity: the app active with a main window on screen)
            val inFront = activity.appActive && activity.mainShown
            // the pill steps aside while any Leash window has the keyboard, Settings too (ios MacAmbientPillController)
            pill?.isAppActive = activity.appActive
            // only the app coming forward reconnects; someone back at an unlocked PC only makes the open chat count as seen
            app.model.activityChanged(activity.appActive, inView = inFront && present)
            // ios refreshActivity: someone at this PC who sees Leash or its tray alerts, so the phones hold back
            val away = DeskPresence.reasonAway()
            val canAlert = isTraySupported
            app.model.deskChanged(away == null && (inFront || canAlert), away?.log ?: if (inFront || canAlert) null else NOTIFICATIONS_OFF)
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
                icon = AppIcon.tray,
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
                // hidden, the window's content may not recompose; the activity above lives outside it and follows [visible]
                if (isTraySupported) {
                    visible = false
                } else {
                    exitApplication()
                }
            },
            state = windowState,
            visible = visible,
            title = stringResource(Res.string.app_name),
            // after the focused view: a field or list that takes the key keeps it
            onKeyEvent = { shell.runShortcut(it) },
        ) {
            LaunchedEffect(Unit) {
                window.minimumSize = Dimension(MIN_WIDTH, MIN_HEIGHT)
                frame[0] = window
            }
            val focused = LocalWindowInfo.current.isWindowFocused
            LaunchedEffect(focused) { mainFocused = focused }
            LaunchedEffect(windowState) {
                snapshotFlow { windowState.position to windowState.size }.debounce(BOUNDS_SAVE_DELAY_MS).collect { saveBounds(app.prefs, windowState) }
            }
            val dark = isSystemInDarkTheme()
            DesktopTheme(dark = dark) {
                // the title bar in the sidebar's colour, so the frame and the sidebar read as one column
                WindowChrome(window, Desk.colors.sunkenBg, Leash.colors.textPrimary, dark)
                DesktopRoot(shell)
            }
        }
        // the floating status pill (ios MacAmbientPillController): its own always-on-top window
        if (pill != null) DesktopAmbientPillWindow(shell, pill)
        if (settingsOpen) {
            // ios MacSettingsView: a fixed 560 x 600 content area; the window fits its frame around it
            Window(
                onCloseRequest = { settingsOpen = false },
                state = rememberWindowState(size = DpSize.Unspecified),
                title = stringResource(Res.string.cmd_settings).removeSuffix("…"),
                resizable = false,
            ) {
                val focused = LocalWindowInfo.current.isWindowFocused
                LaunchedEffect(focused) { settingsFocused = focused }
                // a window closed while it has the keyboard never says it lost it
                DisposableEffect(Unit) { onDispose { settingsFocused = false } }
                val dark = isSystemInDarkTheme()
                DesktopTheme(dark = dark) {
                    WindowChrome(window, Desk.colors.canvas, Leash.colors.textPrimary, dark)
                    Box(Modifier.size(SettingsWindowSize)) { DesktopSettingsRoot(shell) }
                }
            }
        }
    }
}

/** The Settings window's content size (ios MacSettingsView), not resizable. */
internal val SettingsWindowSize = DpSize(560.dp, 600.dp)

/** Which Leash windows are up: one of them has the keyboard ([appActive]), the main one is shown and not minimized. */
private data class WindowActivity(val appActive: Boolean, val mainShown: Boolean)

private const val MIN_WIDTH = 760
private const val MIN_HEIGHT = 560
private const val BOUNDS_SAVE_DELAY_MS = 500L
private const val PRESENCE_CLOCK_MS = 15_000L
private const val FOCUS_SETTLE_MS = 150L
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
