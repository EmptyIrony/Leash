package dev.leash.personal.desktop

import androidx.compose.ui.window.Notification
import androidx.compose.ui.window.TrayState
import androidx.compose.ui.window.isTraySupported
import dev.leash.personal.core.AppHooks
import dev.leash.personal.core.Clock
import dev.leash.personal.core.NotificationContent
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.RequestKind
import dev.leash.personal.core.TurnEndKind
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.notif_needs_input
import dev.leash.personal.desktop.res.notif_title_approval
import dev.leash.personal.desktop.res.notif_title_error
import dev.leash.personal.desktop.res.notif_title_finished
import dev.leash.personal.desktop.res.notif_title_question
import dev.leash.personal.desktop.res.notif_title_stopped
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString

/**
 * The desktop's side of [AppHooks]: alerts go out as Windows notifications through the tray icon ([tray]). The words come from
 * the shared [NotificationContent]. Haptics do nothing here; the rest of the hooks have no desktop counterpart yet.
 */
class DesktopHooks(private val scope: CoroutineScope) : AppHooks {
    val tray = TrayState()

    override fun alertRequest(request: PendingRequest, agentLabel: String, conversation: String?): Boolean {
        if (!isTraySupported) return false
        val a = NotificationContent.request(request, agentLabel, conversation)
        scope.launch {
            val title = getString(if (a.kind == RequestKind.Question) Res.string.notif_title_question else Res.string.notif_title_approval, a.agentLabel)
            val body = a.body ?: getString(Res.string.notif_needs_input)
            notify(title, listOfNotNull(a.subtitle, body).joinToString("\n"))
        }
        return true
    }

    override fun alertTurnEnd(sessionId: String, agent: String, agentLabel: String, conversation: String?, stopReason: String?, beganMs: Long?): Boolean {
        if (!isTraySupported) return false
        val a = NotificationContent.turnEnd(sessionId, agent, agentLabel, conversation, stopReason, beganMs, Clock.now()) ?: return false
        scope.launch {
            val title = getString(
                when (a.kind) {
                    TurnEndKind.Finished -> Res.string.notif_title_finished
                    TurnEndKind.HitError -> Res.string.notif_title_error
                    TurnEndKind.Stopped -> Res.string.notif_title_stopped
                },
                a.agentLabel,
            )
            notify(title, a.subtitle.orEmpty())
        }
        return true
    }

    /** Windows has no permission prompt for notifications. */
    override fun askNotificationPermission(): Boolean = true

    private fun notify(title: String, message: String) = tray.sendNotification(Notification(title, message, Notification.Type.Info))
}
