package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceMcpServerInfo
import dev.leash.personal.core.protocol.WorkspaceMcpToolSummary
import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import java.io.BufferedReader
import java.io.BufferedWriter
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse
import java.time.Duration
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

/**
 * Manages locally configured stdio and Streamable HTTP MCP servers on this desktop PC, probing their tool
 * catalogs on reload and executing `tools/list` / `tools/call` when requested by bridge-hosted agents.
 */
class DesktopLocalMcpManager {
    private data class LiveServer(
        val config: DesktopLocalMcpServerConfig,
        val info: WorkspaceMcpServerInfo,
        val rawTools: List<JsonObject>,
        @Volatile var sessionId: String? = null,
    )

    private val json = Json { ignoreUnknownKeys = true }
    private val http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(10)).build()
    private val servers = ConcurrentHashMap<String, LiveServer>()

    fun reload(configs: List<DesktopLocalMcpServerConfig>): List<WorkspaceMcpServerInfo> {
        servers.clear()
        val out = mutableListOf<WorkspaceMcpServerInfo>()
        for (cfg in configs) {
            if (!cfg.enabled) continue
            val live = probe(cfg)
            servers[cfg.id] = live
            out += live.info
        }
        return out.sortedBy { it.name.lowercase() }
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

    fun callTool(serverId: String, tool: String, arguments: JsonObject): String {
        val srv = servers[serverId] ?: error("Local MCP server '$serverId' is not enabled or not loaded")
        val params = buildJsonObject {
            put("name", tool)
            put("arguments", arguments)
        }
        val (result, nextSid) = rpc(srv.config, srv.sessionId, "tools/call", params, timeoutSec = 115)
        if (nextSid != null) srv.sessionId = nextSid
        return result.toString()
    }

    private fun probe(cfg: DesktopLocalMcpServerConfig): LiveServer {
        return try {
            val (result, sid) = rpc(cfg, null, "tools/list", JsonObject(emptyMap()), timeoutSec = 15)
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
            LiveServer(
                config = cfg,
                info = WorkspaceMcpServerInfo(
                    id = cfg.id,
                    name = cfg.name,
                    transport = cfg.transport,
                    toolCount = 0L,
                    tools = null,
                    error = e.message ?: "Failed to load MCP server",
                ),
                rawTools = emptyList(),
            )
        }
    }

    private fun rpc(
        config: DesktopLocalMcpServerConfig,
        sessionId: String?,
        method: String,
        params: JsonObject,
        timeoutSec: Long,
    ): Pair<JsonObject, String?> {
        if (config.transport.equals("http", ignoreCase = true)) {
            return httpRpc(config, sessionId, method, params, timeoutSec)
        }
        return stdioRpc(config, method, params, timeoutSec) to null
    }

    private fun httpRpc(
        config: DesktopLocalMcpServerConfig,
        sessionId: String?,
        method: String,
        params: JsonObject,
        timeoutSec: Long,
    ): Pair<JsonObject, String?> {
        val uri = URI.create(config.url.trim())
        if (uri.scheme?.lowercase() !in setOf("http", "https")) error("Invalid MCP URL: ${config.url}")
        var activeSid = sessionId
        if (activeSid == null) {
            val initBody = buildJsonObject {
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
            val (_, sid) = postJson(uri, config.headers, null, initBody.toString(), minOf(timeoutSec, 15))
            activeSid = sid
        }
        val reqBody = buildJsonObject {
            put("jsonrpc", "2.0")
            put("id", 2)
            put("method", method)
            put("params", params)
        }
        val (parsed, sid) = postJson(uri, config.headers, activeSid, reqBody.toString(), timeoutSec)
        val err = (parsed["error"] as? JsonObject)?.get("message")?.jsonPrimitive?.content
        if (err != null) error(err)
        val res = (parsed["result"] as? JsonObject) ?: JsonObject(emptyMap())
        return res to (sid ?: activeSid)
    }

    private fun postJson(
        uri: URI,
        headers: Map<String, String>,
        sessionId: String?,
        body: String,
        timeoutSec: Long,
    ): Pair<JsonObject, String?> {
        val req = HttpRequest.newBuilder(uri)
            .timeout(Duration.ofSeconds(timeoutSec))
            .header("Content-Type", "application/json")
            .header("Accept", "application/json, text/event-stream")
            .apply {
                for ((k, v) in headers) header(k, v)
                if (sessionId != null) header("Mcp-Session-Id", sessionId)
            }
            .POST(HttpRequest.BodyPublishers.ofString(body, Charsets.UTF_8))
            .build()
        val resp = http.send(req, HttpResponse.BodyHandlers.ofString(Charsets.UTF_8))
        if (resp.statusCode() !in 200..299) error("HTTP ${resp.statusCode()} from $uri")
        val nextSid = resp.headers().firstValue("Mcp-Session-Id").orElse(null)
        val payload = extractSseOrJson(resp.body())
        val parsed = json.parseToJsonElement(payload).jsonObject
        return parsed to nextSid
    }

    private fun stdioRpc(
        config: DesktopLocalMcpServerConfig,
        method: String,
        params: JsonObject,
        timeoutSec: Long,
    ): JsonObject {
        val cmd = config.command.trim()
        if (cmd.isEmpty()) error("MCP server '${config.name}' has no command")
        val argv = buildProcessCommand(cmd, config.args)
        val pb = ProcessBuilder(argv)
        pb.environment().putAll(config.env)
        val proc = pb.start()
        try {
            val initMsg = buildJsonObject {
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
            val notifMsg = buildJsonObject {
                put("jsonrpc", "2.0")
                put("method", "notifications/initialized")
                put("params", JsonObject(emptyMap()))
            }
            val callMsg = buildJsonObject {
                put("jsonrpc", "2.0")
                put("id", 2)
                put("method", method)
                put("params", params)
            }
            BufferedWriter(OutputStreamWriter(proc.outputStream, Charsets.UTF_8)).use { w ->
                w.write(initMsg.toString()); w.newLine()
                w.write(notifMsg.toString()); w.newLine()
                w.write(callMsg.toString()); w.newLine()
                w.flush()
            }
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(timeoutSec)
            val reader = BufferedReader(InputStreamReader(proc.inputStream, Charsets.UTF_8))
            var found: JsonObject? = null
            while (System.nanoTime() < deadline) {
                val line = reader.readLine() ?: break
                val trimmed = line.trim()
                if (!trimmed.startsWith("{")) continue
                val obj = runCatching { json.parseToJsonElement(trimmed).jsonObject }.getOrNull() ?: continue
                if ((obj["id"] as? JsonPrimitive)?.intOrNull == 2) {
                    found = obj
                    break
                }
            }
            if (found != null) {
                val err = (found["error"] as? JsonObject)?.get("message")?.jsonPrimitive?.content
                if (err != null) error(err)
                return (found["result"] as? JsonObject) ?: JsonObject(emptyMap())
            }
            val stderr = runCatching { proc.errorStream.bufferedReader().readText().trim() }.getOrNull().orEmpty()
            error(stderr.take(300).ifEmpty { "MCP server '${config.name}' did not answer $method" })
        } finally {
            runCatching { proc.descendants().forEach { it.destroyForcibly() } }
            runCatching { proc.destroyForcibly() }
        }
    }

    private fun buildProcessCommand(command: String, args: List<String>): List<String> {
        val isWin = DesktopLocalWorkspaceConfig.detectPlatform() == WorkspacePeerPlatform.Windows
        if (isWin && !command.endsWith(".exe", ignoreCase = true) && !command.contains('\\') && !command.contains('/')) {
            return listOf("cmd.exe", "/c", command) + args
        }
        return listOf(DesktopLocalWorkspaceConfig.expandHome(command)) + args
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
}
