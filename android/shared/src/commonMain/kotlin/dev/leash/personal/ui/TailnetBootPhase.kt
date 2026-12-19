package dev.leash.personal.ui

import dev.leash.personal.core.Issue
import dev.leash.personal.core.TailnetStatus

const val TAILNET_BOOT_TIMEOUT_MS = 15_000L

sealed interface TailnetBootPhase {
    data object Connecting : TailnetBootPhase
    data class Connected(val name: String, val address: String) : TailnetBootPhase
    data class NeedsKey(val reason: String?) : TailnetBootPhase
    data class Failed(val message: String, val issue: Issue?) : TailnetBootPhase
    data object TimedOut : TailnetBootPhase
}

fun resolveTailnetBootPhase(status: TailnetStatus, timedOut: Boolean): TailnetBootPhase = when (status) {
    is TailnetStatus.Connected -> TailnetBootPhase.Connected(status.name, status.address)
    is TailnetStatus.NeedsKey -> TailnetBootPhase.NeedsKey(status.reason)
    is TailnetStatus.Failed -> TailnetBootPhase.Failed(status.message, status.issue)
    TailnetStatus.Off, TailnetStatus.Stopped, TailnetStatus.Connecting ->
        if (timedOut) TailnetBootPhase.TimedOut else TailnetBootPhase.Connecting
}
