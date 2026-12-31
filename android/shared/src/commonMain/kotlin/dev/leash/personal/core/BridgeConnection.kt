package dev.leash.personal.core

import dev.leash.personal.core.platform.PlatformAtomicInt
import dev.leash.personal.core.platform.PlatformLock
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.platform.withPlatformLock
import dev.leash.personal.core.protocol.BulkPush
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
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive

/**
 * Link to the bridge running on the bridge host: auth header, `/ws`, reconnect with backoff, a link that no longer answers
 * replaced ([LinkTiming]), call/result correlation with timeouts, presence. Port of ios Core/BridgeConnection.swift. `scope` should run on one thread (Main): socket
 * callbacks hop onto it, so state is only touched there.
 */
class BridgeConnection(
    private val scope: CoroutineScope,
    private val transport: FrameTransport,
    private val now: () -> Long = { Clock.now() },
) : BridgeLink {
    override var onMessage: ((JsonElement) -> Unit)? = null
    override var onState: ((LinkState) -> Unit)? = null
    override var onLatency: ((Int?) -> Unit)? = null

    @Volatile override var state: LinkState = LinkState.Idle
        private set(value) {
            if (field != value) { field = value; onState?.invoke(value); linkMoved.value++ }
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

    private var timing = LinkTiming()
    /** When the WebSocket opened (the bridge's `ready` is still to come), and when the last frame came in. */
    private var openedAt: Long? = null
    private var heardAt = 0L
    private var pingJob: Job? = null
    private var pongJob: Job? = null
    private var pingNumber = 0
    /** What [LinkTiming.sent] was at each ping still unanswered. */
    private val pingMarks = LinkedHashMap<Int, Long>()
    /** When each unanswered ping was sent (for smoothed round-trip latency). */
    private val pingSentAt = LinkedHashMap<Int, Long>()
    private val latency = LinkLatency()
    /** The ping whose answer is due first: later ones do not move that. */
    private var pongDue: PongDue? = null
    private class PongDue(val pingedAt: Long, val patienceMs: Long, val mostExtraMs: Long)

    private var networkJob: Job? = null
    private var networkConnectAt: Long? = null
    /** This connection goes through built-in Tailscale. */
    private var tunnelled = false

    override var boot: String? = null
    /** Moves with every state and every `ready` handled, for the calls waiting for the link to come back. */
    private val linkMoved = MutableStateFlow(0)
    private var readies = 0
    /** Calls whose answer got lost, by what was asked: asking the same again uses the same key. */
    private val unanswered = LinkedHashMap<Pair<String, JsonElement>, Unanswered>()
    private class Unanswered(val key: String, val at: Long, val boot: String?)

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
        tunnelled = false
        if (route == null) { openSocket(ep, gen); return }
        // With built-in Tailscale the node may have to start first (seconds); the watchdog runs only once the socket is being opened.
        routeJob = scope.launch {
            try {
                val tunnel = route(targetHost, targetPort)
                if (gen != generation) return@launch
                tunnelled = tunnel != null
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
        timing = LinkTiming()
        openedAt = null
        val s = try {
            transport.open(ep, Listener(gen))
        } catch (e: Exception) {
            fail(e, null)
            return
        }
        socket = s
        // Watchdog: a slow link that gets on has more time than an address where nothing answers.
        val startedAt = now()
        watchdogJob = scope.launch {
            while (gen == generation && state == LinkState.Connecting && socket === s) {
                val left = timing.openingDeadline(startedAt, openedAt) - now()
                if (left > 0) delay(left)
                else handleFailure(gen, s, BridgeError(BridgeError.NO_REPLY, "The bridge did not answer (is it running and reachable?)", issue = Issue.NoReply), null)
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

    override fun check() {
        if (state != LinkState.Connected) ensureConnected()
        else ping(if (tunnelled) LinkTiming.CHECK_THROUGH_TAILNET_MS else LinkTiming.CHECK_MS, LinkTiming.MOST_EXTRA_FOR_CHECK_MS)
    }

    /** A path that flaps reports many changes: they are taken together, and the back-off goes on as always. */
    override fun networkChanged() {
        if (endpoint == null || state == LinkState.Idle || state is LinkState.Failed) return
        networkJob?.cancel()
        networkJob = scope.launch {
            delay(LinkTiming.NETWORK_SETTLE_MS)
            if (state == LinkState.Connected) { check(); return@launch }
            networkConnectAt?.let { delay(it + LinkTiming.NETWORK_SPACING_MS - now()) }
            // what was being opened started on the network that is gone; one that is open only waits for `ready` and gets its time
            if (state !is LinkState.Waiting && !(state == LinkState.Connecting && openedAt == null)) return@launch
            networkConnectAt = now()
            retryDelayMs = INITIAL_RETRY_MS
            connect()
        }
    }

    override fun disconnect() {
        networkJob?.cancel(); networkJob = null
        retryJob?.cancel(); retryJob = null
        generation++
        teardown(null)
        state = LinkState.Idle
    }

    private fun teardown(reason: String?) {
        routeJob?.cancel(); routeJob = null
        watchdogJob?.cancel(); watchdogJob = null
        pingJob?.cancel(); pingJob = null
        pongAnswered()
        pingMarks.clear()
        pingSentAt.clear()
        latency.reset()
        onLatency?.invoke(null)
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
        override fun onOpen() { scope.launch { if (gen == generation) openedAt = now() } }
        override fun onText(text: String) {
            // Decode on OkHttp's reader thread so multi-MB attach replays don't stall the main thread.
            val m = runCatching { parseJson(text) }.getOrNull()
            val size = utf8Size(text)
            scope.launch {
                if (gen != generation) return@launch
                heardAt = now()
                timing.arrived(size)
                if (m != null) handle(m)
                if (size >= LinkTiming.BULK_FRAME && gen == generation) watchPong()
            }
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

    /** Pings, and replaces the link when nothing comes back in time. */
    private fun ping(patienceMs: Long, mostExtraMs: Long = LinkTiming.MOST_EXTRA_MS) {
        val number = ++pingNumber
        pingMarks[number] = timing.sent
        val at = now()
        pingSentAt[number] = at
        try { sendRaw(jsonObj("op" to "ping", "t" to number)) } catch (e: BridgeError) { replace(); return }
        pongDue?.let { if (it.mostExtraMs <= mostExtraMs && it.pingedAt + it.patienceMs <= at + patienceMs) return }
        pongDue = PongDue(at, patienceMs, mostExtraMs)
        watchPong()
    }

    /** Waits for the pong that is due (anew when the time it has got shorter). */
    private fun watchPong() {
        pongJob?.cancel(); pongJob = null
        val due = pongDue ?: return
        val gen = generation
        pongJob = scope.launch {
            while (gen == generation) {
                val late = now() - timing.deadline(due.pingedAt, heardAt, due.patienceMs, due.mostExtraMs)
                when {
                    late < 0 -> delay(-late)
                    // the device slept through the deadline: the answer may just not have been read yet
                    late > SLEPT_MS -> { pongDue = null; pongJob = null; ping(LinkTiming.CHECK_MS, LinkTiming.MOST_EXTRA_FOR_CHECK_MS); return@launch }
                    else -> { replace(); return@launch }
                }
            }
        }
    }

    private fun pongAnswered() {
        pongJob?.cancel(); pongJob = null
        pongDue = null
    }

    /** The link was up and is dead: a new one at once; the back-off starts if that fails too. */
    private fun replace() {
        retryDelayMs = INITIAL_RETRY_MS
        connect()
    }

    private fun startPinging() {
        val gen = generation
        pingJob?.cancel()
        pingJob = scope.launch {
            if (visible) {
                delay(INITIAL_PING_MS)
                if (gen == generation && visible) ping(LinkTiming.PONG_MS)
            }
            while (gen == generation) {
                delay(LinkTiming.PING_EVERY_MS)
                ping(LinkTiming.PONG_MS)
            }
        }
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
        if (op == "bulk") {
            // a large frame follows
            try { decodeProtocol<BulkPush>(m, "bulk push")?.let { timing.bulk(it.bytes) } } catch (_: ProtocolError) { /* it only buys the frame time */ }
            return
        }
        if (op == "pong") {
            val number = m["t"].int ?: return
            pingMarks.remove(number)?.let(timing::confirmedUpTo)
            pingMarks.keys.removeAll { it < number }
            pingSentAt.remove(number)?.let { sent -> latency.record((now() - sent).toDouble())?.let { onLatency?.invoke(it) } }
            pingSentAt.keys.removeAll { it < number }
            if (number == pingNumber) pongAnswered()
            return
        }
        if (op == "ready") {
            state = LinkState.Connected
            watchdogJob?.cancel(); watchdogJob = null
            retryDelayMs = INITIAL_RETRY_MS
            startPinging()
            sendPresence()
            onMessage?.invoke(m)
            readies++
            linkMoved.value++
            return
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

    override fun send(frame: JsonElement) = sendRaw(frame)

    private fun sendRaw(obj: JsonElement) {
        val s = socket
        if (s == null || state != LinkState.Connected) throw BridgeError.notConnected()
        val text = obj.encoded()
        timing.sending(utf8Size(text))
        if (!s.send(text)) throw BridgeError(BridgeError.CLOSED, "Connection closed", issue = Issue.Closed)
    }

    override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
        val id = nextId.getAndIncrement()
        return exchange(jsonObj("op" to "call", "id" to id, "method" to method, "params" to params), id, timeoutMs)
    }

    override suspend fun callOnce(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
        if (state != LinkState.Connected) throw BridgeError.notConnected()
        val asked = method to params
        val at = now()
        unanswered.entries.removeAll { at - it.value.at >= ONCE_MEMORY_MS }
        val firstBoot = boot
        val earlier = unanswered[asked]?.takeIf { it.boot != null && it.boot == firstBoot }
        val key = earlier?.key ?: randomUuid().toString()
        val lost = Unanswered(key, earlier?.at ?: at, firstBoot)
        while (true) {
            val seen = readies
            val id = nextId.getAndIncrement()
            try {
                val r = exchange(jsonObj("op" to "call", "id" to id, "method" to method, "params" to params, "once" to key), id, timeoutMs)
                unanswered.remove(asked)
                return r
            } catch (e: BridgeError) {
                // a timeout says nothing about what the bridge did; any other error is its answer
                if (e.code != BridgeError.CLOSED && e.code != BridgeError.TIMEOUT) { unanswered.remove(asked); throw e }
                unanswered[asked] = lost
                if (e.code == BridgeError.TIMEOUT) throw e
                withTimeoutOrNull(ONCE_WAIT_MS) { linkMoved.first { readies > seen || state is LinkState.Failed } }
                if (readies == seen || state != LinkState.Connected || firstBoot == null || boot != firstBoot) throw BridgeError.unanswered()
            }
        }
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
        const val INITIAL_PING_MS = 500L
        const val MAX_RETRY_MS = 15_000L
        /** Later than this past a deadline, the device was asleep. */
        const val SLEPT_MS = 3_000L
        /** How long [callOnce] waits for the connection to come back, and how long the bridge remembers a key (bridge-rs server.rs). */
        const val ONCE_WAIT_MS = 2 * 60_000L
        const val ONCE_MEMORY_MS = 15 * 60_000L
        val HOST = Regex("""[A-Za-z0-9._:\[\]-]+""")
        val TOKEN = Regex("""[\x21-\x7E]+""")
    }
}
