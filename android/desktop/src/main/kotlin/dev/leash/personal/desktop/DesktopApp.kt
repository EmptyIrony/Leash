package dev.leash.personal.desktop

import dev.leash.personal.core.AppHooks
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeConnection
import dev.leash.personal.core.DemoBridge
import dev.leash.personal.core.FileOutboxStore
import dev.leash.personal.core.InMemoryOutboxStore
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.LeashLink
import dev.leash.personal.core.OkHttpTransport
import dev.leash.personal.core.Settings
import dev.leash.personal.core.SettingsStore
import dev.leash.personal.core.ThoughtTranslationBackend
import dev.leash.personal.core.ThoughtTranslator
import dev.leash.personal.core.UnsupportedThoughtTranslationBackend
import dev.leash.personal.desktop.app.DesktopPrefs
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.settings.FileSettingsStore
import dev.leash.personal.desktop.settings.desktopSecretBox
import dev.leash.personal.desktop.translation.MozillaTranslationBackend
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob

/**
 * The desktop's [AppModel] wiring (the Android app's LeashApplication): the real link speaks to the bridge as the Windows client,
 * the demo bridge is always there (Settings toggle, `--demo`, screenshots), no embedded Tailscale (the user runs the Tailscale
 * Windows client). [folder] keeps this installation's id, the unsent messages and the translation models (null: nothing is kept,
 * and no thought is translated). [scope] must be confined to one thread.
 */
fun desktopModel(
    scope: CoroutineScope,
    settings: SettingsStore,
    hooks: AppHooks = object : AppHooks {},
    folder: File? = null,
    translation: ThoughtTranslationBackend = folder?.let { MozillaTranslationBackend(it.toPath().resolve("Models").resolve("translation")) }
        ?: UnsupportedThoughtTranslationBackend,
): AppModel = AppModel(
    scope = scope,
    settings = settings,
    realLink = BridgeConnection(scope, OkHttpTransport(
        clientName = OkHttpTransport.CLIENT_WINDOWS,
        device = folder?.let { OkHttpTransport.deviceId(File(it, "device-id")) } ?: UUID.randomUUID().toString(),
    )),
    demoLink = { DemoBridge(scope) },
    hooks = hooks,
    tailnet = null,
    thoughtTranslator = ThoughtTranslator(scope, translation),
    outboxStore = folder?.let { FileOutboxStore(File(it, "outbox")) } ?: InMemoryOutboxStore(),
)

/**
 * Owns the one app-scoped model and the window's [shell], on the Swing thread. [demo] (`--demo`) runs on the demo bridge with
 * settings and window preferences kept in memory, so a demo session never touches the real settings.json or desktop.json.
 */
class DesktopApp(private val demo: Boolean) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val hooks = DesktopHooks(scope)
    val model: AppModel = desktopModel(
        scope,
        if (demo) InMemorySettingsStore(Settings(useDemo = true)) else FileSettingsStore(FileSettingsStore.settingsFile(), desktopSecretBox()),
        hooks,
        folder = if (demo) null else FileSettingsStore.settingsFile().toFile().parentFile,
    )
    val prefs = DesktopPrefs(if (demo) null else DesktopPrefs.beside(FileSettingsStore.settingsFile()))
    val shell = DesktopShell(model, scope, prefs).apply {
        notificationsOff = hooks.offByUser
        lookAtNotifications = hooks::refreshCanAlert
    }
    private val network = NetworkWatcher(scope, onChange = { model.networkChanged() })

    fun start() {
        hooks.start(if (demo) null else FileSettingsStore.settingsFile().toFile().parentFile) { link ->
            if (link is LeashLink.Open) shell.showWindow() else model.open(link)
        }
        model.start()
        network.start()
    }
}
