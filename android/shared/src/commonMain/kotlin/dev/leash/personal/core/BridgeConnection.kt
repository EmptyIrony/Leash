package dev.leash.personal.core

import dev.leash.personal.core.platform.PlatformAtomicInt
import dev.leash.personal.core.platform.PlatformLock
import dev.leash.personal.core.platform.withPlatformLock
import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.PresenceFrame
import dev.leash.personal.core.protocol.ProtocolError
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.core.protocol.withField
import kotlin.concurrent.Volatile
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive

/**
 * Link to the bridge running on the bridge host: auth header, `/ws`, reconnect with backoff, call/result correlation with
 * timeouts, presence. Port of ios Core/BridgeConnection.swift. `scope` should run on one thread (Main): socket
 * callbacks hop onto it, so state is only touched there.
 */
class BridgeConnection(
    private val scope: CoroutineScope,
    private val transport: FrameTransport,
) : BridgeLink {
    override var onMessage: ((JsonElement) -> Unit)? = null
    override var onState: ((LinkState) -> Unit)? = null

    @Volatile override var state: LinkState = LinkState.Idle
        private set(value) {
            if (field != value) { field = value; onState?.invoke(value) }
        }

    override var visible: Boolean = false
        set(value) { if (field != value) { field = value; sendPresence() } }
    override var desk: Boolean? = null
        set(value) { if (field != value) { field = value; sendPresence() } }
    override var deskWhy: String? = null
        set(value) { if (field != value) { field = value; sendPresence() } }

    private var socket: FrameSocket? = null
    private val pendingLock = PlatformLock()
    private val pending = LinkedHashMap<Int, CompletableDeferred<JsonElement>>()
    private val nextId = PlatformAtomicInt(1)
    private var generation = 0
    private var retryDelayMs = INITIAL_RETRY_MS
    private var retryJob: Job? = null
    private var watchdogJob: Job? = null
    private var endpoint: Endpoint? = null
    private var targetHost = ""
    private var targetPort = 0
    private var routeJob: Job? = null
    override var route: TunnelRoute? = null
    override var agentLabel: (String) -> String = { it }

    override fun configure(host: String, port: Int, token: String) {
        val h = host.trim()
        val t = token.trim()
        if (h.isEmpty() || t.isEmpty()) {
            endpoint = null
            disconnect()
            state = LinkState.Failed("Set the bridge address and token in Settings", Issue.SetAddressAndToken)
            return
        }
        if (!HOST.matches(h) || port !in 1..65535) {
            endpoint = null
            disconnect()
            state = LinkState.Failed("The bridge address or port is not valid", Issue.InvalidAddress)
            return
        }
        if (!TOKEN.matches(t)) {
            endpoint = null
            disconnect()
            state = LinkState.Failed("The token has characters a token cannot have", Issue.InvalidToken)
            return
        }
        val bracketed = if (':' in h && !h.startsWith("[")) "[$h]" else h
        endpoint = Endpoint("ws://$bracketed:$port/ws", t)
        targetHost = h.removeSurrounding("[", "]")
        targetPort = port
    }

    override fun connect() {
        val ep = endpoint ?: run { state = LinkState.Failed("Set the bridge address and token in Settings", Issue.SetAddressAndToken); return }
        retryJob?.cancel(); retryJob = null
        teardown(null)
        val gen = ++generation
        state = LinkState.Connecting
        val route = route
        if (route == null) { openSocket(ep, gen); return }
        // With built-in Tailscale the node may have to start first (seconds); the watchdog runs only once the socket is open.
        routeJob = scope.launch {
            try {
                val tunnel = route(targetHost, targetPort)
                if (gen != generation) return@launch
                openSocket(if (tunnel == null) ep else ep.copy(url = "ws://127.0.0.1:$tunnel/ws"), gen)
            } catch (e: CancellationException) {
                throw e
            } catch (e: TunnelError) {
                if (gen != generation) return@launch
                if (e.retry) scheduleRetry(e.message, e.issue) else state = LinkState.Failed(e.message, e.issue)
            } catch (e: Exception) {
                if (gen == generation) scheduleRetry(e.message ?: e.toString())
            }
        }
    }

    /** Opens the WebSocket to `ep` (the bridge, or its loopback port through the tailnet). The token is the bridge's own either way. */
    private fun openSocket(ep: Endpoint, gen: Int) {
        val s = try {
            transport.open(ep, Listener(gen))
        } catch (e: Exception) {
            fail(e, null)
            return
        }
        socket = s
        // Watchdog: the bridge sends "ready" right after the upgrade.
        watchdogJob = scope.launch {
            delay(READY_TIMEOUT_MS)
            if (gen == generation && state == LinkState.Connecting && socket === s) {
                handleFailure(gen, s, BridgeError(BridgeError.NO_REPLY, "The bridge did not answer (is it running and reachable?)", issue = Issue.NoReply), null)
            }
        }
    }

    override fun ensureConnected() {
        when (state) {
            LinkState.Connected, LinkState.Connecting -> return
            is LinkState.Failed -> if (endpoint == null) return
            else -> {}
        }
        retryDelayMs = INITIAL_RETRY_MS
        connect()
    }

    override fun reconnect() {
        if (endpoint == null) return
        retryDelayMs = INITIAL_RETRY_MS
        connect()
    }

    override fun disconnect() {
        retryJob?.cancel(); retryJob = null
        generation++
        teardown(null)
        state = LinkState.Idle
    }

    private fun teardown(reason: String?) {
        routeJob?.cancel(); routeJob = null
        watchdogJob?.cancel(); watchdogJob = null
        socket?.close()
        socket = null
        val err = BridgeError(BridgeError.CLOSED, reason ?: "Connection closed", issue = if (reason == null) Issue.Closed else null)
        val dropped = withPlatformLock(pendingLock) {
            val list = pending.values.toList()
            pending.clear()
            list
        }
        for (c in dropped) c.completeExceptionally(err)
    }

    private inner class Listener(val gen: Int) : FrameTransport.Listener {
        // the socket this listener belongs to is only known after open() returns; compare by generation
        override fun onOpen() {}
        override fun onText(text: String) {
            // Decode on OkHttp's reader thread so multi-MB attach replays don't stall the main thread.
            val m = runCatching { parseJson(text) }.getOrNull() ?: return
            scope.launch { if (gen == generation) handle(m) }
        }
        override fun onFailure(error: Throwable, httpStatus: Int?) { scope.launch { handleFailure(gen, null, error, httpStatus) } }
        override fun onClosed(reason: String) {
            scope.launch { handleFailure(gen, null, BridgeError(BridgeError.CLOSED, "Connection closed by the bridge" + (if (reason.isBlank()) "" else " ($reason)"), issue = Issue.ClosedByBridge, detail = reason.ifBlank { null }), null) }
        }
    }

    /** A stale generation, or a socket already torn down (a failure and a close can both report), is ignored. */
    private fun handleFailure(gen: Int, expected: FrameSocket?, error: Throwable, httpStatus: Int?) {
        if (gen != generation || socket == null) return
        if (expected != null && expected !== socket) return
        fail(error, httpStatus)
    }

    private fun fail(error: Throwable, httpStatus: Int?) {
        teardown(error.message)
        if (httpStatus == 401) {
            state = LinkState.Failed("Token rejected by the bridge (401). Re-pair in Settings.", Issue.TokenRejected)
            return
        }
        val be = error as? BridgeError
        scheduleRetry(error.message ?: error.toString(), be?.issue, be?.detail)
    }

    private fun scheduleRetry(message: String, issue: Issue? = null, detail: String? = null) {
        val delayMs = retryDelayMs
        retryDelayMs = minOf(retryDelayMs * 2, MAX_RETRY_MS)
        state = LinkState.Waiting(message, issue, detail)
        retryJob = scope.launch {
            delay(delayMs)
            connect()
        }
    }

    private fun handle(m: JsonElement) {
        val op = m["op"].string
        if (op == "ready") {
            state = LinkState.Connected
            watchdogJob?.cancel(); watchdogJob = null
            retryDelayMs = INITIAL_RETRY_MS
            sendPresence()
        }
        if (op == "result") {
            val id = m["id"].int
            val c = if (id != null) withPlatformLock(pendingLock) { pending.remove(id) } else null
            if (c != null) {
                val e = m["error"]
                if (e != null && !e.isJsonNull) {
                    // the bridge's own failures carry a kind (protocol/errors.rs), read strictly; an agent's error is shown as it came
                    val err = try {
                        val problem = decodeProtocol<CallProblem>(e["problem"], "error")
                        BridgeError(e["code"].int ?: -32603, e["message"].string ?: "error", problem = problem, agentName = problem?.agent?.let(agentLabel))
                    } catch (pe: ProtocolError) {
                        pe
                    }
                    c.completeExceptionally(err)
                } else {
                    c.complete(m["result"] ?: kotlinx.serialization.json.JsonNull)
                }
                return
            }
        }
        onMessage?.invoke(m)
    }

    private fun sendPresence() {
        if (state != LinkState.Connected) return
        runCatching { sendRaw(PresenceFrame(visible, desk, deskWhy).toProtocolJson().withField("op", JsonPrimitive("presence"))) }
    }

    private fun sendRaw(obj: JsonElement) {
        val s = socket
        if (s == null || state != LinkState.Connected) throw BridgeError.notConnected()
        if (!s.send(obj.encoded())) throw BridgeError(BridgeError.CLOSED, "Connection closed", issue = Issue.Closed)
    }

    override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
        val id = nextId.getAndIncrement()
        return exchange(jsonObj("op" to "call", "id" to id, "method" to method, "params" to params), id, timeoutMs)
    }

    override suspend fun replyConfirmed(key: String, result: JsonElement, timeoutMs: Long): JsonElement {
        val id = nextId.getAndIncrement()
        return exchange(jsonObj("op" to "reply", "id" to id, "key" to key, "result" to result), id, timeoutMs)
    }

    /** Send `msg` and resume with the bridge's `result` frame for `id`. */
    private suspend fun exchange(msg: JsonElement, id: Int, timeoutMs: Long?): JsonElement {
        val d = CompletableDeferred<JsonElement>()
        withPlatformLock(pendingLock) { pending[id] = d }
        try {
            sendRaw(msg)
            return if (timeoutMs != null) withTimeout(timeoutMs) { d.await() } else d.await()
        } catch (e: TimeoutCancellationException) {
            throw BridgeError.timeout()
        } finally {
            withPlatformLock(pendingLock) { pending.remove(id) }
        }
    }

    override fun reply(key: String, result: JsonElement) = sendRaw(jsonObj("op" to "reply", "key" to key, "result" to result))

    private companion object {
        const val INITIAL_RETRY_MS = 1_000L
        const val MAX_RETRY_MS = 15_000L
        const val READY_TIMEOUT_MS = 10_000L
        val HOST = Regex("""[A-Za-z0-9._:\[\]-]+""")
        val TOKEN = Regex("""[\x21-\x7E]+""")
    }
}
