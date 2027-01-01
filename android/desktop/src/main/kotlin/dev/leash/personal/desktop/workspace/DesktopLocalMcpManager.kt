package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceMcpServerInfo
import dev.leash.personal.core.protocol.WorkspaceMcpToolSummary
import java.io.IOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.Proxy
import java.net.ProxySelector
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.nio.channels.UnresolvedAddressException
import java.time.Duration
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import kotlin.concurrent.thread
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

/**
 * Manages locally configured stdio and Streamable HTTP MCP servers on this desktop PC, probing their tool
 * catalogs on reload and executing `tools/list` / `tools/call` when requested by bridge-hosted agents.
 *
 * The servers are asked side by side and each has its own time limit: one that hangs delays none of the others.
 */
class DesktopLocalMcpManager(
    /** Long enough for a first `npx -y` or `uvx`, which downloads the server before it answers. */
    private val probeTimeoutMs: Long = 60_000L,
    private val callTimeoutMs: Long = 115_000L,
    private val proxySelector: ProxySelector? = null,
) {
    private data class LiveServer(
        val config: DesktopLocalMcpServerConfig,
        val info: WorkspaceMcpServerInfo,
        val rawTools: List<JsonObject>,
        @Volatile var sessionId: String? = null,
    )

    private val json = Json { ignoreUnknownKeys = true }
    private val http = HttpClient.newBuilder()
        .connectTimeout(Duration.ofSeconds(10))
        .apply { if (proxySelector != null) proxy(proxySelector) }
        .build()
    private val directHttp by lazy {
        HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(10)).proxy(HttpClient.Builder.NO_PROXY).build()
    }
    private val servers = ConcurrentHashMap<String, LiveServer>()
    private val reloadLock = Any()
    private var current: Reload? = null

    /** One round of asking every server for its tools. A later round takes over: this one stops and changes nothing more. */
    inner class Reload internal constructor(private val wanted: List<DesktopLocalMcpServerConfig>) {
        internal val job = DesktopLocalJobs.Job()
        private lateinit var probes: List<Thread>

        internal fun start() {
            probes = wanted.map { config ->
                thread(isDaemon = true, name = "mcp-probe-${config.id}") {
                    val live = probe(config, job)
                    synchronized(reloadLock) { if (current === this) servers[config.id] = live }
                }
            }
        }

        /**
         * Waits for the answers and returns every server; null when a later round took over. `onPartial` gets the servers
         * known so far when some have still not answered after `partialAfterMs`, and again whenever another one has.
         */
        fun await(partialAfterMs: Long = 2_000L, onPartial: ((List<WorkspaceMcpServerInfo>) -> Unit)? = null): List<WorkspaceMcpServerInfo>? {
            // Each probe keeps to its limit; the margin is for starting a process and ending it again.
            val until = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(probeTimeoutMs + 10_000L)
            if (onPartial != null) {
                join(System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(partialAfterMs))
                var reported = -1
                while (isCurrent() && System.nanoTime() < until) {
                    val asking = probes.filter { it.isAlive }
                    if (asking.isEmpty()) break
                    if (asking.size != reported) onPartial(summaries())
                    reported = asking.size
                    asking.first().join(PARTIAL_EVERY_MS)
                }
            }
            join(until)
            return synchronized(reloadLock) {
                if (current !== this) {
                    null
                } else {
                    wanted.forEachIndexed { i, config ->
                        if (probes[i].isAlive) servers[config.id] = failed(config, "MCP server '${config.name}' did not start in time")
                    }
                    summaries()
                }
            }
        }

        private fun join(until: Long) {
            for (probe in probes) {
                val left = TimeUnit.NANOSECONDS.toMillis(until - System.nanoTime())
                if (left <= 0) return
                probe.join(left)
            }
        }

        private fun isCurrent(): Boolean = synchronized(reloadLock) { current === this }
    }

    /** Starts asking the enabled servers. Until one answers, an unchanged server keeps what is known of it; the others are gone at once. */
    fun begin(configs: List<DesktopLocalMcpServerConfig>): Reload {
        val wanted = configs.filter { it.enabled }
        val next = Reload(wanted)
        takeOver(next, wanted)
        next.start()
        return next
    }

    /** Ends what is running and forgets all servers (Local Workspace was switched off). */
    fun stop() = takeOver(null, emptyList())

    fun reload(configs: List<DesktopLocalMcpServerConfig>): List<WorkspaceMcpServerInfo> = begin(configs).await() ?: summaries()

    private fun takeOver(next: Reload?, wanted: List<DesktopLocalMcpServerConfig>) {
        val byId = wanted.associateBy { it.id }
        val previous = synchronized(reloadLock) {
            val before = current
            current = next
            servers.values.removeIf { it.config != byId[it.config.id] }
            before
        }
        // Listing and ending processes takes a moment, and this runs on the UI thread.
        if (previous != null) thread(isDaemon = true, name = "mcp-stop") { previous.job.cancel() }
    }

    fun summaries(): List<WorkspaceMcpServerInfo> =
        servers.values.map { it.info }.sortedBy { it.name.lowercase() }

    /** Returns `{ "tools": [ { "serverId", "serverName", "tool": { ... } } ] }` for bridge `LocalMcpExtension`. */
    fun listToolsJson(allowedIds: List<String>?): String {
        val allowSet = allowedIds?.toSet()
        val obj = buildJsonObject {
            put(
                "tools",
                buildJsonArray {
                    for ((id, srv) in servers.entries.sortedBy { it.key }) {
                        if (allowSet != null && id !in allowSet) continue
                        for (tool in srv.rawTools) {
                            add(
                                buildJsonObject {
                                    put("serverId", srv.config.id)
                                    put("serverName", srv.config.name)
                                    put("tool", tool)
                                },
                            )
                        }
                    }
                },
            )
        }
        return obj.toString()
    }

    fun callTool(serverId: String, tool: String, arguments: JsonObject, job: DesktopLocalJobs.Job = DesktopLocalJobs.Job()): String {
        val srv = servers[serverId] ?: error("Local MCP server '$serverId' is not enabled or not loaded")
        val params = buildJsonObject {
            put("name", tool)
            put("arguments", arguments)
        }
        val (result, nextSid) = rpc(srv.config, srv.sessionId, "tools/call", params, callTimeoutMs, job)
        if (nextSid != null) srv.sessionId = nextSid
        return result.toString()
    }

    private fun probe(cfg: DesktopLocalMcpServerConfig, job: DesktopLocalJobs.Job): LiveServer {
        return try {
            val (result, sid) = rpc(cfg, null, "tools/list", JsonObject(emptyMap()), probeTimeoutMs, job)
            val rawTools = (result["tools"] as? JsonArray)?.mapNotNull { it as? JsonObject }.orEmpty()
            val summaries = rawTools.mapNotNull { t ->
                val name = (t["name"] as? JsonPrimitive)?.content?.takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                val desc = (t["description"] as? JsonPrimitive)?.content
                val ro = ((t["annotations"] as? JsonObject)?.get("readOnlyHint") as? JsonPrimitive)?.booleanOrNull
                WorkspaceMcpToolSummary(name = name, description = desc, readOnly = ro)
            }
            LiveServer(
                config = cfg,
                info = WorkspaceMcpServerInfo(
                    id = cfg.id,
                    name = cfg.name,
                    transport = cfg.transport,
                    toolCount = summaries.size.toLong(),
                    tools = summaries,
                    error = null,
                ),
                rawTools = rawTools,
                sessionId = sid,
            )
        } catch (e: Exception) {
            failed(cfg, e.message ?: "Failed to load MCP server")
        }
    }

    private fun failed(cfg: DesktopLocalMcpServerConfig, message: String) = LiveServer(
        config = cfg,
        info = WorkspaceMcpServerInfo(
            id = cfg.id,
            name = cfg.name,
            transport = cfg.transport,
            toolCount = 0L,
            tools = null,
            error = message,
        ),
        rawTools = emptyList(),
    )

    private fun rpc(
        config: DesktopLocalMcpServerConfig,
        sessionId: String?,
        method: String,
        params: JsonObject,
        timeoutMs: Long,
        job: DesktopLocalJobs.Job,
    ): Pair<JsonObject, String?> {
        job.check()
        if (config.transport.equals("http", ignoreCase = true)) {
            return httpRpc(config, sessionId, method, params, timeoutMs, job)
        }
        val messages = listOf(initializeMessage(), initializedMessage(), requestMessage(method, params)).map { it.toString() }
        return resultOf(DesktopLocalMcpProcess(config, timeoutMs, job).ask(messages, REQUEST_ID, method)) to null
    }

    private fun resultOf(answer: JsonObject): JsonObject {
        val err = (answer["error"] as? JsonObject)?.get("message")?.jsonPrimitive?.content
        if (err != null) error(err)
        return (answer["result"] as? JsonObject) ?: JsonObject(emptyMap())
    }

    private fun initializeMessage(): JsonObject = buildJsonObject {
        put("jsonrpc", "2.0")
        put("id", 1)
        put("method", "initialize")
        put(
            "params",
            buildJsonObject {
                put("protocolVersion", "2025-06-18")
                put("capabilities", JsonObject(emptyMap()))
                put("clientInfo", buildJsonObject { put("name", "leash-desktop"); put("version", "1.0") })
            },
        )
    }

    private fun initializedMessage(): JsonObject = buildJsonObject {
        put("jsonrpc", "2.0")
        put("method", "notifications/initialized")
        put("params", JsonObject(emptyMap()))
    }

    private fun requestMessage(method: String, params: JsonObject): JsonObject = buildJsonObject {
        put("jsonrpc", "2.0")
        put("id", REQUEST_ID)
        put("method", method)
        put("params", params)
    }

    private fun httpRpc(
        config: DesktopLocalMcpServerConfig,
        sessionId: String?,
        method: String,
        params: JsonObject,
        timeoutMs: Long,
        job: DesktopLocalJobs.Job,
    ): Pair<JsonObject, String?> {
        val uri = URI.create(config.url.trim())
        if (uri.scheme?.lowercase() !in setOf("http", "https")) error("Invalid MCP URL: ${config.url}")
        val until = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        fun left(): Long = TimeUnit.NANOSECONDS.toMillis(until - System.nanoTime()).coerceAtLeast(1L)
        var activeSid = sessionId
        if (activeSid == null) {
            activeSid = postJson(uri, config, null, initializeMessage().toString(), minOf(left(), 15_000L), job).second
        }
        val (parsed, sid) = postJson(uri, config, activeSid, requestMessage(method, params).toString(), left(), job)
        return resultOf(parsed) to (sid ?: activeSid)
    }

    private fun postJson(
        uri: URI,
        config: DesktopLocalMcpServerConfig,
        sessionId: String?,
        body: String,
        timeoutMs: Long,
        job: DesktopLocalJobs.Job,
    ): Pair<JsonObject, String?> {
        val req = HttpRequest.newBuilder(uri)
            .timeout(Duration.ofMillis(timeoutMs))
            .header("Content-Type", "application/json")
            .header("Accept", "application/json, text/event-stream")
            .apply {
                for ((k, v) in config.headers) header(k, v)
                if (sessionId != null) header("Mcp-Session-Id", sessionId)
            }
            .POST(HttpRequest.BodyPublishers.ofString(body, Charsets.UTF_8))
            .build()
        // The request's own timeout ends with the headers; the wait here covers the body too (an event stream may never end).
        // JDK's HttpClient only inspects the first proxy returned by ProxySelector and never retries Proxy.NO_PROXY, so if an
        // HTTP proxy refuses the connection we report it dead and retry once directly.
        val selector = proxySelector ?: ProxySelector.getDefault()
        val selected = runCatching { selector?.select(uri) }.getOrNull().orEmpty()
        val httpProxy = selected.firstOrNull()?.takeIf { it.type() == Proxy.Type.HTTP }
        val canFallbackDirect = httpProxy != null && selected.any { it.type() == Proxy.Type.DIRECT }
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)

        val resp = try {
            sendOnce(http, req, timeoutMs, job)
        } catch (_: TimeoutException) {
            error("MCP server '${config.name}' did not answer in time")
        } catch (e: ExecutionException) {
            val cause = e.cause ?: e
            if (canFallbackDirect && isProxyConnectFailure(cause)) {
                val ioe = (cause as? IOException) ?: IOException(cause.message ?: cause.javaClass.simpleName, cause)
                runCatching { selector?.connectFailed(uri, httpProxy!!.address(), ioe) }
                val remainingMs = TimeUnit.NANOSECONDS.toMillis(deadline - System.nanoTime()).coerceAtLeast(1L)
                try {
                    sendOnce(directHttp, req, remainingMs, job)
                } catch (_: TimeoutException) {
                    error("MCP server '${config.name}' did not answer in time")
                } catch (retryErr: ExecutionException) {
                    val retryCause = retryErr.cause ?: retryErr
                    error("MCP server '${config.name}' cannot be reached: ${retryCause.message ?: retryCause.javaClass.simpleName}")
                }
            } else {
                error("MCP server '${config.name}' cannot be reached: ${cause.message ?: cause.javaClass.simpleName}")
            }
        }
        if (resp.statusCode() !in 200..299) error("HTTP ${resp.statusCode()} from $uri")
        val nextSid = resp.headers().firstValue("Mcp-Session-Id").orElse(null)
        val payload = extractSseOrJson(resp.body())
        val parsed = json.parseToJsonElement(payload).jsonObject
        return parsed to nextSid
    }

    private fun sendOnce(
        client: HttpClient,
        req: HttpRequest,
        timeoutMs: Long,
        job: DesktopLocalJobs.Job,
    ): HttpResponse<String> {
        val pending = client.sendAsync(req, HttpResponse.BodyHandlers.ofString(Charsets.UTF_8))
        return job.during({ pending.cancel(true) }) {
            try {
                pending.get(timeoutMs, TimeUnit.MILLISECONDS)
            } catch (e: TimeoutException) {
                pending.cancel(true)
                throw e
            }
        }
    }

    private fun isProxyConnectFailure(t: Throwable): Boolean {
        var cur: Throwable? = t
        val seen = HashSet<Throwable>(4)
        while (cur != null && seen.add(cur)) {
            if (cur is ConnectException || cur is NoRouteToHostException || cur is UnresolvedAddressException) return true
            cur = cur.cause
        }
        return false
    }

    private fun extractSseOrJson(text: String): String {
        val trimmed = text.trim()
        if (trimmed.startsWith("{")) return trimmed
        for (line in trimmed.lines().asReversed()) {
            val t = line.trim()
            if (t.startsWith("data:")) {
                val body = t.removePrefix("data:").trim()
                if (body.startsWith("{")) return body
            }
        }
        return trimmed
    }

    private companion object {
        const val REQUEST_ID = 2
        const val PARTIAL_EVERY_MS = 250L
    }
}
