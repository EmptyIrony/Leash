package dev.leash.personal.desktop

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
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
import dev.leash.personal.desktop.app.AppIcon
import dev.leash.personal.desktop.app.DesktopPrefs
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopSettingsRoot
import dev.leash.personal.desktop.app.KeepFieldWhileHidden
import dev.leash.personal.desktop.app.LocalTitleBar
import dev.leash.personal.desktop.app.RestWhileMinimized
import dev.leash.personal.desktop.app.SurviveLostGpu
import dev.leash.personal.desktop.app.TitleBar
import dev.leash.personal.desktop.app.WindowChrome
import dev.leash.personal.desktop.app.runShortcut
import dev.leash.personal.desktop.notify.bringToFront
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.app_name
import dev.leash.personal.desktop.res.cmd_settings
import dev.leash.personal.desktop.res.tray_quit
import dev.leash.personal.desktop.res.tray_show
import dev.leash.personal.desktop.ui.DesktopTheme
import java.awt.Dimension
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withTimeoutOrNull
import org.jetbrains.compose.resources.stringResource

/**
 * `--demo`: run on the scripted demo bridge (settings in memory, the real settings.json untouched). With it, `--dark` or
 * `--light` instead of the system's theme, to look at both without changing Windows' settings.
 */
@OptIn(FlowPreview::class)
fun main(args: Array<String>) {
    // Install the system-aware ProxySelector before any OkHttpClient or java.net.http.HttpClient is created.
    DesktopProxySelector.install()
    // for scripts that start the app and must stop exactly this process
    System.err.println("Leash desktop pid=" + ProcessHandle.current().pid())
    val demo = "--demo" in args
    val forcedDark = if (!demo) null else if ("--dark" in args) true else if ("--light" in args) false else null
    val app = DesktopApp(demo = demo)
    val shell = app.shell
    // Seed desktop presence before connecting so alertsHere knows this is a desktop from the first frame.
    val initialAway = DeskPresence.reasonAway()
    val canAlertAtStart = app.hooks.canAlert
    val initialDesk = (initialAway == null && canAlertAtStart) to (initialAway?.log ?: if (canAlertAtStart) null else NOTIFICATIONS_OFF)
    app.model.deskChanged(initialDesk.first, initialDesk.second)
    app.start()
    application {
        val windowState = rememberWindowState(size = savedSize(app.prefs), position = savedPosition(app.prefs))
        // closing the window hides it to the tray (the Mac keeps running with no window); without a tray it quits
        var visible by remember { mutableStateOf(true) }
        var settingsOpen by remember { mutableStateOf(false) }
        // someone at this PC (unlocked, this session connected, display on, no screen saver, keyboard/mouse input within
        // IDLE_TIMEOUT_MS): a locked or idle PC with Leash in front must not count as reading the chat. Display changes wake
        // immediately; otherwise sleep until the idle edge (capped at 15 s) and poll every 1 s only while idle.
        val presenceWake = remember { Channel<Unit>(Channel.CONFLATED) }
        var away by remember { mutableStateOf(initialAway) }
        LaunchedEffect(Unit) {
            DeskPresence.start { presenceWake.trySend(Unit) }
            while (true) {
                val snap = DeskPresence.sample()
                away = snap.away
                // with someone here, whether Windows would show them an alert: they may have just switched it off or on
                if (snap.away == null) app.hooks.refreshCanAlert()
                withTimeoutOrNull(snap.nextCheckDelayMs) { presenceWake.receive() }
            }
        }
        // which Leash window has the keyboard: together, the Mac's "the app is active"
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
                    away = DeskPresence.reasonAway()
                    presenceWake.trySend(Unit)
                }
        }
        val presenceDispatcher = remember {
            PresenceDispatcher(
                initialDesk = initialDesk,
                // only the app coming forward reconnects; someone back at an unlocked PC only makes the open chat count as seen
                onActivity = { appActive, inView -> app.model.activityChanged(appActive, inView = inView) },
                // ios refreshActivity: someone at this PC who sees Leash or its tray alerts, so the phones hold back
                onDesk = { attended, why -> app.model.deskChanged(attended, why) },
            )
        }
        val offByUser by app.hooks.offByUser.collectAsState()
        LaunchedEffect(activity, away, offByUser) {
            presenceDispatcher.update(activity.appActive, activity.mainShown, away, app.hooks.canAlert, NOTIFICATIONS_OFF)
        }
        // the AWT window, for bringing it to the front from the tray or an open request
        val frame = remember { arrayOfNulls<ComposeWindow>(1) }
        val show: () -> Unit = {
            visible = true
            windowState.isMinimized = false
            frame[0]?.let(::bringToFront)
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
            val dark = forcedDark ?: isSystemInDarkTheme()
            val titleBar = remember { TitleBar() }
            DesktopTheme(dark = dark) {
                WindowChrome(window, titleBar, Desk.colors.sunkenBg, Leash.colors.textPrimary, dark)
                RestWhileMinimized(window)
                SurviveLostGpu(window)
                KeepFieldWhileHidden(window)
                CompositionLocalProvider(LocalTitleBar provides titleBar) { DesktopRoot(shell) }
            }
        }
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
                val dark = forcedDark ?: isSystemInDarkTheme()
                val titleBar = remember { TitleBar() }
                DesktopTheme(dark = dark) {
                    WindowChrome(window, titleBar, Desk.colors.canvas, Leash.colors.textPrimary, dark)
                    RestWhileMinimized(window)
                    SurviveLostGpu(window)
                    CompositionLocalProvider(LocalTitleBar provides titleBar) {
                        Box(Modifier.size(SettingsWindowSize)) { DesktopSettingsRoot(shell) }
                    }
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
private const val FOCUS_SETTLE_MS = 150L
/** For the bridge's log only (ios "notifications off"): no tray, or switched off in Windows, so nothing here can alert. */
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
