package dev.leash.personal.desktop

import dev.leash.personal.core.AppHooks
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeConnection
import dev.leash.personal.core.DemoBridge
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.OkHttpTransport
import dev.leash.personal.core.Settings
import dev.leash.personal.core.SettingsStore
import dev.leash.personal.core.ThoughtTranslator
import dev.leash.personal.core.UnsupportedThoughtTranslationBackend
import dev.leash.personal.desktop.app.DesktopPrefs
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.settings.FileSettingsStore
import dev.leash.personal.desktop.settings.desktopSecretBox
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

/**
 * The desktop's [AppModel] wiring (the Android app's LeashApplication): the real link speaks to the bridge as the Windows client,
 * the demo bridge is always there (Settings toggle, `--demo`, screenshots), no embedded Tailscale (the user runs the Tailscale
 * Windows client) and no on-device thought translation. [scope] must be confined to one thread.
 */
fun desktopModel(scope: CoroutineScope, settings: SettingsStore, hooks: AppHooks = object : AppHooks {}): AppModel = AppModel(
    scope = scope,
    settings = settings,
    realLink = BridgeConnection(scope, OkHttpTransport(clientName = OkHttpTransport.CLIENT_WINDOWS)),
    demoLink = { DemoBridge(scope) },
    hooks = hooks,
    tailnet = null,
    thoughtTranslator = ThoughtTranslator(scope, UnsupportedThoughtTranslationBackend),
)

/**
 * Owns the one app-scoped model and the window's [shell], on the Swing thread. [demo] (`--demo`) runs on the demo bridge with
 * settings and window preferences kept in memory, so a demo session never touches the real settings.json or desktop.json.
 */
class DesktopApp(demo: Boolean) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val hooks = DesktopHooks(scope)
    val model: AppModel = desktopModel(
        scope,
        if (demo) InMemorySettingsStore(Settings(useDemo = true)) else FileSettingsStore(FileSettingsStore.settingsFile(), desktopSecretBox()),
        hooks,
    )
    val prefs = DesktopPrefs(if (demo) null else DesktopPrefs.beside(FileSettingsStore.settingsFile()))
    val shell = DesktopShell(model, scope, prefs)
    private val network = NetworkWatcher(scope, onChange = { model.networkChanged() })

    fun start() {
        model.start()
        network.start()
    }
}
