package dev.leash.personal

import android.app.Application
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.net.Network
import android.util.Log
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeConnection
import dev.leash.personal.core.DataStoreSettings
import dev.leash.personal.core.DataStoreTailnetPrefs
import dev.leash.personal.core.DemoTailnet
import dev.leash.personal.core.DemoTransport
import dev.leash.personal.core.FileOutboxStore
import dev.leash.personal.core.KeystoreSecretBox
import dev.leash.personal.core.MlKitTranslationBackend
import dev.leash.personal.core.NativeTailnet
import dev.leash.personal.core.TailnetController
import dev.leash.personal.core.ThoughtTranslator
import dev.leash.personal.core.NetworkChange
import dev.leash.personal.core.OkHttpTransport
import dev.leash.personal.notify.BackgroundController
import dev.leash.personal.notify.LeashNotifier
import dev.leash.personal.ui.chat.TranscriptPlaces
import dev.leash.personal.ui.chat.UnsentAttachments
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Owns the app-scoped model, so the UI, the foreground service and the notification actions share one bridge connection. A
 * notification action can start this process with no activity: everything it needs is created here, not in MainActivity.
 */
class LeashApplication : Application() {
    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    lateinit var model: AppModel
        private set

    /** Where the conversations left last were scrolled to. */
    val transcriptPlaces = TranscriptPlaces()
    val unsentAttachments by lazy { UnsentAttachments(appScope, model.state) { it == model.visibleSessionId } }

    val hooks = AndroidHooks(this)
    val notifier by lazy { LeashNotifier(this) }
    val background by lazy { BackgroundController(this, appScope, model, notifier) }

    override fun onCreate() {
        super.onCreate()
        notifier.createChannels()
        // the node's identity must not move to another device: no-backup storage
        val tailnet = TailnetController(
            scope = appScope,
            node = NativeTailnet.create() ?: DemoTailnet.create(),
            prefs = DataStoreTailnetPrefs(this, KeystoreSecretBox()),
            stateDir = File(noBackupFilesDir, "tailnet").absolutePath,
            defaultHostname = TailnetController.ANDROID_DEFAULT_HOSTNAME,
        )
        model = AppModel(
            scope = appScope,
            settings = DataStoreSettings(this),
            realLink = BridgeConnection(
                appScope, OkHttpTransport(clientName = OkHttpTransport.CLIENT_ANDROID, device = OkHttpTransport.deviceId(File(noBackupFilesDir, "device-id"))),
            ),
            demoLink = DemoTransport.factory(appScope),
            tailnet = tailnet,
            thoughtTranslator = ThoughtTranslator(appScope, MlKitTranslationBackend()),
            outboxStore = FileOutboxStore(File(filesDir, "outbox")),
        )
        model.hooks = hooks
        model.start()
        background.start()
        watchNetwork()
    }

    /** Notification channel names and descriptions are stored text: write them again when the language changes (a re-created channel keeps its importance and the user's settings). */
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        notifier.createChannels()
    }

    /** The bridge is reached over Wi-Fi, mobile data or Tailscale: when the default network changes the old socket is probably dead. */
    private fun watchNetwork() {
        val change = NetworkChange()
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                appScope.launch {
                    if (change.available(network)) {
                        Log.i("LeashNetwork", "the default network changed: checking the connection to the bridge")
                        model.networkChanged()
                    }
                }
            }
            override fun onLost(network: Network) { appScope.launch { change.lost(network) } }
        })
    }
}
