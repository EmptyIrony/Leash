package dev.leash.personal.core

import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.LockHolder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

typealias TunnelRoute = suspend (host: String, port: Int) -> Int?

/** The state of the link to the bridge. */
sealed interface LinkState {
    data object Idle : LinkState
    data object Connecting : LinkState
    data object Connected : LinkState
    /** Will retry. */
    data class Waiting(val reason: String, val issue: Issue? = null, val detail: String? = null) : LinkState
    /** Will not retry (bad token, nothing configured). */
    data class Failed(val reason: String, val issue: Issue? = null, val detail: String? = null) : LinkState
}

/**
 * [message] is for logs (and an agent's own words for an error it sent); [issue] with its [detail] is what the UI words in the
 * device language when Leash found the problem itself, [problem] (with [agentName]) when the bridge did.
 */
class BridgeError(
    val code: Int,
    override val message: String,
    val issue: Issue? = null,
    val detail: String? = null,
    /** A call the bridge failed itself, as a kind (bridge-rs protocol/errors.rs); [message] is then English for logs. */
    val problem: CallProblem? = null,
    /** The name this app shows for [problem]'s agent. */
    val agentName: String? = null,
) : Exception(message) {
    /** -32020: who holds the conversation ("cli", "claude-desktop", …) */
    val holder: String? get() = problem?.holder?.entrypoint

    companion object {
        /** the conversation is open in another client (Claude Code terminal / desktop app) */
        const val LOCKED_ELSEWHERE = -32020
        /** the conversation moved on elsewhere since it was loaded here */
        const val CHANGED_ELSEWHERE = -32021
        /** bridge/unqueue: the queued message already went out */
        const val ALREADY_SENT = -32024
        /** reply: the request was already answered */
        const val ALREADY_RESOLVED = -32002
        /** the bridge has no such conversation loaded for this client: attach first */
        const val NOT_ATTACHED = -32004
        const val CLOSED = -1
        const val TIMEOUT = -2
        const val NO_REPLY = -4
        const val UNANSWERED = -5

        fun notConnected() = BridgeError(CLOSED, "Not connected to the bridge", issue = Issue.NotConnected)
        /** -32020 as the bridge sends it (the demo bridge and tests). */
        fun lockedElsewhere(by: String, message: String = "conversation is busy in $by") =
            BridgeError(LOCKED_ELSEWHERE, message, problem = CallProblem(CallFailure.LockedElsewhere, holder = LockHolder(entrypoint = by)))
        fun timeout() = BridgeError(TIMEOUT, "Request timed out", issue = Issue.TimedOut)
        /** [BridgeLink.callOnce]: the connection went before the answer came, and the bridge can no longer say what became of the call. */
        fun unanswered() = BridgeError(UNANSWERED, "The connection dropped before the answer came. Check whether it went through.", issue = Issue.Unanswered)
    }
}

/** What the app needs from the bridge connection; the demo bridge (debug builds) implements it too. */
interface BridgeLink {
    val state: LinkState
    var onMessage: ((JsonElement) -> Unit)?
    var onState: ((LinkState) -> Unit)?
    /** Smoothed WebSocket ping-to-pong latency in ms (null when disconnected or before the first pong). */
    var onLatency: ((Int?) -> Unit)?
        get() = null
        set(_) {}

    /** Leash is on screen. The bridge holds Bark pushes back only for a client on screen, so it has to hear when it is not. */
    var visible: Boolean

    /**
     * A desktop app with someone at it that can show alerts (ios link.desk): the bridge alerts there and the phones hold
     * back. Null from a phone. [deskWhy] says why it does not count (locked, notifications off…), for the bridge's log.
     */
    var desk: Boolean?
        get() = null
        set(_) {}
    var deskWhy: String?
        get() = null
        set(_) {}

    /**
     * Built-in Tailscale: the loopback port that reaches host:port through the tailnet, or null to connect to the bridge
     * directly. Asked on every attempt, because the port changes whenever the node restarts. May throw [TunnelError].
     */
    var route: TunnelRoute?
        get() = null
        set(_) {}

    /** The name this app shows for an agent id, for the bridge's errors that name an agent ([BridgeError.agentName]). */
    var agentLabel: (String) -> String
        get() = { it }
        set(_) {}

    fun configure(host: String, port: Int, token: String)
    fun connect()

    /** Reconnect right away if not connected. */
    fun ensureConnected()
    fun disconnect()

    /**
     * There is a reason to doubt the link (the app came to the front): connect if it is down, and if it looks up, have it
     * prove that soon. One that answers stays.
     */
    fun check()

    /** The device is on another network, or back on one: a link that is up is checked, one that is down tries again soon. */
    fun networkChanged()

    /** The bridge process this link leads to (`ready.bridge.boot`), set by the app: its memory of [callOnce] calls ends with it. */
    var boot: String?
        get() = null
        set(_) {}

    /** Call a bridge / ACP method. `timeoutMs` null = wait forever (session/prompt). */
    suspend fun call(method: String, params: JsonElement = JsonObject(emptyMap()), timeoutMs: Long? = 30_000): JsonElement

    /**
     * [call] for a method that changes something. When the connection goes before the answer, the call is made again on the
     * next one under the same key, and the bridge gives the first one's answer instead of doing it twice. Where the bridge has
     * forgotten it (it was restarted) or does not come back in time, this throws [BridgeError.unanswered].
     */
    suspend fun callOnce(method: String, params: JsonElement, timeoutMs: Long? = 30_000): JsonElement = call(method, params, timeoutMs)

    /** Answer a permission / elicitation and wait for the bridge to confirm it (-32002: already resolved). */
    suspend fun replyConfirmed(key: String, result: JsonElement, timeoutMs: Long = 10_000): JsonElement

    /** Answer an agent -> client request (permission, elicitation), fire and forget; throws BridgeError when not connected. */
    fun reply(key: String, result: JsonElement)

    /** Send an arbitrary control frame (such as workspace_announce or workspace_response), fire and forget. */
    fun send(frame: JsonElement) {}
}
