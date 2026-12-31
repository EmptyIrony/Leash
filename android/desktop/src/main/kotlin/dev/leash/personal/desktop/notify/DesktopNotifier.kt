package dev.leash.personal.desktop.notify

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/** Whether Windows shows the app's toasts. */
internal enum class ToastSetting {
    Enabled,
    /** the user switched off Leash's notifications, or all of them */
    OffByUser,
    /** a policy (or a broken registration) keeps toasts away: nothing the user chose */
    Unavailable,
}

/** Windows' own notifications, called from one thread; every call may throw. */
internal interface NativeToasts {
    fun setting(): ToastSetting
    fun show(toast: ToastContent)
    fun remove(group: ToastGroup, tag: String)
    /** The tags of [group] still in Action Center, those of an earlier run included. */
    fun tags(group: ToastGroup): List<String>
    fun clear()
}

/**
 * Shows and removes Leash's notifications, in the order asked for (a request answered at once must not leave its toast
 * behind) and off the window's thread. Where native toasts do not work, [balloon] (the tray's, on [scope]) stands in.
 */
internal class DesktopNotifier(
    private val scope: CoroutineScope,
    private val dispatcher: CoroutineDispatcher,
    private val balloon: (ToastContent) -> Unit,
    private val log: (String) -> Unit = System.err::println,
) {
    private val work = Channel<suspend () -> Unit>(Channel.UNLIMITED)
    private var native: NativeToasts? = null
    private var logged = false

    private val off = MutableStateFlow(false)

    /** The user switched Leash's notifications off in Windows (as last looked: at the start, each alert and each [refresh]). */
    val offByUser: StateFlow<Boolean> = off.asStateFlow()

    /** Begins to work off what was asked for; [connect] sets up native toasts (null: only the balloon). */
    fun start(connect: (suspend () -> NativeToasts)?) {
        scope.launch(dispatcher) {
            if (connect != null) attempt { native = connect() }
            look()
            for (step in work) attempt { step() }
        }
    }

    /** [content] is worded in turn, after everything asked for before. */
    fun show(content: suspend () -> ToastContent) = enqueue {
        val toast = content()
        val shown = when (look()) {
            ToastSetting.Enabled -> attempt { native?.show(toast) }
            ToastSetting.OffByUser -> true
            ToastSetting.Unavailable -> false
        }
        if (!shown) scope.launch { balloon(toast) }
    }

    fun remove(group: ToastGroup, id: String) = enqueue { attempt { native?.remove(group, ToastContent.tag(id)) } }

    /** Removes the toasts of [group] that are about none of [ids]. */
    fun keepOnly(group: ToastGroup, ids: Set<String>) = enqueue {
        val keep = ids.mapTo(HashSet(), ToastContent::tag)
        attempt { native?.let { n -> n.tags(group).filter { it !in keep }.forEach { n.remove(group, it) } } }
    }

    fun clear() = enqueue { attempt { native?.clear() } }

    /** Looks again whether the user allows notifications. */
    fun refresh() = enqueue { look() }

    private fun enqueue(step: suspend () -> Unit) {
        work.trySend(step)
    }

    private fun look(): ToastSetting {
        var setting = ToastSetting.Unavailable
        attempt { native?.let { setting = it.setting() } }
        off.value = setting == ToastSetting.OffByUser
        return setting
    }

    /** False when Windows (or JNA) refused; said once, not for every notification. */
    private inline fun attempt(block: () -> Unit): Boolean = try {
        block()
        true
    } catch (e: CancellationException) {
        throw e
    } catch (e: Throwable) {
        if (!logged) log("Leash: native notifications failed, using the tray where needed: $e")
        logged = true
        false
    }
}
