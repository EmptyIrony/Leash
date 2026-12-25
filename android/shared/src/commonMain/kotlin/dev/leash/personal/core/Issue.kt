package dev.leash.personal.core

import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.ProtocolError

/**
 * What went wrong when Leash itself found the problem, for the UI to word in the device language (core has no resources, so it
 * stays JVM-testable). The English message next to it is for logs and tests only. The bridge's own failures are kinds too
 * ([CallProblem]); text that comes from an agent, the network stack or Tailscale is not: it is shown as it is.
 */
enum class Issue {
    SetAddressAndToken, InvalidAddress, InvalidToken, TokenRejected, NoReply, Closed, ClosedByBridge, NotConnected, TimedOut,
    EmptyResponse, UnsupportedImage, ImageTooLarge, FileTooLarge, UploadFailed, NoFileData, Unreadable, NoSessionId, NoAnswer, Unanswered,
    TailnetUnreadable, TailnetUnexpected, TailnetNoRoute, TailnetLogoutFailed, TailnetNotStarted, TailnetNotConnected,
    TailnetStatusFailed, TailnetNeedsKey, TailnetStopped,
    /** The bridge sent one of its own messages in a shape this build cannot read (core/protocol's ProtocolError). */
    ProtocolMismatch,
}

/** The [Issue] to show when [message] is Leash's own fallback (the system gave none), else null: its own text is shown. */
internal fun fallbackIssue(message: String?, issue: Issue): Issue? = if (message == null) issue else null

/**
 * An error to show: [message] is an agent's, the system's or Leash's English words; [issue] and [detail] let the UI word Leash's
 * own in the device language, [call] (with [agentName]) the bridge's.
 */
data class Problem(val message: String, val issue: Issue? = null, val detail: String? = null, val call: CallProblem? = null, val agentName: String? = null)

fun Throwable.toProblem(): Problem = when (this) {
    is BridgeError -> Problem(message, issue, detail, problem, agentName)
    is TunnelError -> Problem(message, issue)
    is ProtocolError -> Problem(message ?: toString(), Issue.ProtocolMismatch)
    else -> Problem(message ?: toString())
}
