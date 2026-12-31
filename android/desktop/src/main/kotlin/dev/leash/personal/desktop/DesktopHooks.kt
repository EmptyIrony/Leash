package dev.leash.personal.desktop

import androidx.compose.ui.window.Notification
import androidx.compose.ui.window.TrayState
import androidx.compose.ui.window.isTraySupported
import dev.leash.personal.core.AppHooks
import dev.leash.personal.core.Clock
import dev.leash.personal.core.LeashLink
import dev.leash.personal.core.NotificationContent
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.RequestKind
import dev.leash.personal.core.TurnEndKind
import dev.leash.personal.desktop.notify.DesktopNotifier
import dev.leash.personal.desktop.notify.ToastContent
import dev.leash.personal.desktop.notify.ToastGroup
import dev.leash.personal.desktop.notify.ToastIdentity
import dev.leash.personal.desktop.notify.WindowsToasts
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.app_name
import dev.leash.personal.desktop.res.notif_needs_input
import dev.leash.personal.desktop.res.notif_title_approval
import dev.leash.personal.desktop.res.notif_title_error
import dev.leash.personal.desktop.res.notif_title_finished
import dev.leash.personal.desktop.res.notif_title_question
import dev.leash.personal.desktop.res.notif_title_stopped
import java.io.File
import java.util.concurrent.Executors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString

/**
 * The desktop's side of [AppHooks] (ios LocalNotifier): alerts go out as Windows' own notifications, or through the tray icon
 * ([tray]) where those do not work. The words come from the shared [NotificationContent]. Haptics do nothing here; the rest
 * of the hooks have no desktop counterpart yet.
 */
class DesktopHooks(private val scope: CoroutineScope) : AppHooks {
    val tray = TrayState()

    // COM keeps to the thread it was set up on; a daemon, so it never holds the app open
    private val toastThread = Executors.newSingleThreadExecutor { Thread(it, "leash-toasts").apply { isDaemon = true } }.asCoroutineDispatcher()
    private val notifier = DesktopNotifier(scope, toastThread, balloon = ::showInTray)

    /**
     * Sets up the notifications. [folder] keeps the icon Windows shows on them; null (a demo run) leaves no trace on this PC and
     * uses the tray only. [open] gets where a click leads, on [scope].
     */
    fun start(folder: File?, open: (LeashLink) -> Unit) {
        if (folder == null) return notifier.start(null)
        notifier.start {
            val icon = File(folder, "notification-icon.png")
            folder.mkdirs()
            DesktopHooks::class.java.getResourceAsStream("/icons/leash-128.png")!!.use { icon.writeBytes(it.readBytes()) }
            val identity = ToastIdentity(ToastIdentity.LEASH_AUMID, ToastIdentity.LEASH_ACTIVATOR, getString(Res.string.app_name), icon.toPath())
            WindowsToasts(identity) { launch -> scope.launch { open(ToastContent.target(launch)) } }
        }
    }

    override fun alertRequest(request: PendingRequest, agentLabel: String, conversation: String?): Boolean {
        if (!canAlert) return false
        val a = NotificationContent.request(request, agentLabel, conversation)
        notifier.show {
            val title = getString(if (a.kind == RequestKind.Question) Res.string.notif_title_question else Res.string.notif_title_approval, a.agentLabel)
            ToastContent(ToastGroup.Request, ToastContent.tag(request.key), title, a.subtitle, a.body ?: getString(Res.string.notif_needs_input), a.url)
        }
        return true
    }

    override fun alertTurnEnd(sessionId: String, agent: String, agentLabel: String, conversation: String?, stopReason: String?, beganMs: Long?): Boolean {
        if (!canAlert) return false
        val a = NotificationContent.turnEnd(sessionId, agent, agentLabel, conversation, stopReason, beganMs, Clock.now()) ?: return false
        // a project alert about no conversation comes with a made-up id: its click only shows the window
        val launch = if (sessionId.startsWith("project.")) NotificationContent.link(null, null) else a.url
        notifier.show {
            val title = getString(
                when (a.kind) {
                    TurnEndKind.Finished -> Res.string.notif_title_finished
                    TurnEndKind.HitError -> Res.string.notif_title_error
                    TurnEndKind.Stopped -> Res.string.notif_title_stopped
                },
                a.agentLabel,
            )
            ToastContent(ToastGroup.TurnEnd, ToastContent.tag(sessionId), title, a.subtitle, null, launch)
        }
        return true
    }

    override fun requestResolved(key: String) = notifier.remove(ToastGroup.Request, key)
    override fun requestsReconciled(pendingKeys: Set<String>) = notifier.keepOnly(ToastGroup.Request, pendingKeys)
    override fun conversationSeen(sessionId: String) = notifier.remove(ToastGroup.TurnEnd, sessionId)
    override fun reset() = notifier.clear()

    /** A turn began: what it may end with needs to know whether the user still allows notifications. */
    override fun turnChanged(sessionId: String, running: Boolean, stopReason: String?, startedAtMs: Long?) {
        if (running) notifier.refresh()
    }

    /** Windows has no permission prompt for notifications. */
    override fun askNotificationPermission(): Boolean = true

    /** Switched off in Windows, an alert here would reach nobody: saying so leaves it to the phones (ios canAlert). */
    val canAlert: Boolean get() = isTraySupported && !notifier.offByUser.value

    /** What can change [canAlert] while the app runs: the user's own switch in Windows. */
    val offByUser: StateFlow<Boolean> get() = notifier.offByUser

    /** Windows does not say when that switch moves: look again. */
    fun refreshCanAlert() = notifier.refresh()

    private fun showInTray(toast: ToastContent) =
        tray.sendNotification(Notification(toast.title, listOfNotNull(toast.subtitle, toast.body).joinToString("\n"), Notification.Type.Info))
}
