package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import java.io.File
import java.net.InetAddress
import java.util.UUID
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

@Serializable
data class DesktopLocalMcpServerConfig(
    val id: String,
    val name: String,
    /** `"stdio"` or `"http"`. */
    val transport: String = "stdio",
    val command: String = "",
    val args: List<String> = emptyList(),
    val env: Map<String, String> = emptyMap(),
    val url: String = "",
    val headers: Map<String, String> = emptyMap(),
    val enabled: Boolean = true,
)

@Serializable
data class DesktopLocalWorkspaceConfig(
    val enabled: Boolean = false,
    val peerId: String = defaultPeerId(),
    val name: String = defaultHostName(),
    /** Optional root allowlist; empty permits any folder picked by the user. */
    val allowedRoots: List<String> = emptyList(),
    /** `"auto"`, `"git-bash"`, `"powershell"`, `"cmd"`, `"zsh"`, `"bash"`. */
    val shellPreference: String = "auto",
    val mcpServers: List<DesktopLocalMcpServerConfig> = emptyList(),
    val skillPaths: List<String> = listOf(
        "~/.claude/skills",
        "~/.agents/skills",
        "~/.codex/skills",
    ),
    val disabledSkills: List<String> = emptyList(),
) {
    companion object {
        private val json = Json {
            ignoreUnknownKeys = true
            prettyPrint = true
            encodeDefaults = true
        }

        fun detectPlatform(): WorkspacePeerPlatform {
            val os = System.getProperty("os.name").orEmpty().lowercase()
            return when {
                os.contains("win") -> WorkspacePeerPlatform.Windows
                os.contains("mac") -> WorkspacePeerPlatform.Macos
                else -> WorkspacePeerPlatform.Linux
            }
        }

        fun defaultPeerId(): String {
            val prefix = when (detectPlatform()) {
                WorkspacePeerPlatform.Windows -> "win"
                WorkspacePeerPlatform.Macos -> "mac"
                WorkspacePeerPlatform.Linux -> "linux"
            }
            return "$prefix-${UUID.randomUUID().toString().take(8).lowercase()}"
        }

        fun defaultHostName(): String =
            System.getenv("COMPUTERNAME")?.takeIf { it.isNotBlank() }
                ?: runCatching { InetAddress.getLocalHost().hostName }.getOrNull()?.takeIf { it.isNotBlank() }
                ?: "Desktop"

        fun homeDir(): String = System.getProperty("user.home").orEmpty()

        fun configFile(): File = File(File(homeDir(), ".leash"), "desktop-workspace.json")

        fun load(file: File = configFile()): DesktopLocalWorkspaceConfig {
            if (!file.isFile) return DesktopLocalWorkspaceConfig()
            return runCatching { json.decodeFromString<DesktopLocalWorkspaceConfig>(file.readText()) }
                .getOrElse { DesktopLocalWorkspaceConfig() }
        }

        fun save(config: DesktopLocalWorkspaceConfig, file: File = configFile()) {
            runCatching {
                file.parentFile?.mkdirs()
                val tmp = File(file.parentFile, "${file.name}.tmp")
                tmp.writeText(json.encodeToString(config) + "\n")
                if (!tmp.renameTo(file)) {
                    file.writeText(json.encodeToString(config) + "\n")
                    tmp.delete()
                }
            }
        }

        fun expandHome(raw: String): String {
            val trimmed = raw.trim()
            val home = homeDir()
            if (home.isEmpty()) return trimmed
            if (trimmed == "~") return home
            if (trimmed.startsWith("~/") || trimmed.startsWith("~\\")) {
                val tail = trimmed.substring(2).replace('/', File.separatorChar).replace('\\', File.separatorChar)
                return File(home, tail).path
            }
            return trimmed
        }

        fun sanitizeServerId(raw: String): String {
            val cleaned = raw.map { ch ->
                if (ch.code < 128 && (ch.isLetterOrDigit() || ch == '_' || ch == '-')) ch else '_'
            }.joinToString("").trim('_')
            return cleaned.ifEmpty { "mcp" }
        }

        /** Discovers MCP servers from `~/.claude.json`, `~/.claude/settings.json`, Claude Desktop config, and optional `.mcp.json`. */
        fun discoverClaudeMcpServers(projectRoot: String? = null): List<DesktopLocalMcpServerConfig> {
            val home = homeDir()
            val candidates = mutableListOf(
                File(home, ".claude.json"),
                File(File(home, ".claude"), "settings.json"),
            )
            System.getenv("APPDATA")?.takeIf { it.isNotBlank() }?.let { appData ->
                candidates += File(File(appData, "Claude"), "claude_desktop_config.json")
            }
            if (!projectRoot.isNullOrBlank()) {
                candidates += File(projectRoot, ".mcp.json")
            }
            val byId = linkedMapOf<String, DesktopLocalMcpServerConfig>()
            for (file in candidates) {
                if (!file.isFile) continue
                val root = runCatching { json.parseToJsonElement(file.readText()).jsonObject }.getOrNull() ?: continue
                val servers = (root["mcpServers"] as? JsonObject) ?: continue
                for ((key, value) in servers) {
                    val obj = value as? JsonObject ?: continue
                    val id = sanitizeServerId(key)
                    val url = (obj["url"] as? JsonPrimitive)?.content?.trim().orEmpty()
                    val cmd = (obj["command"] as? JsonPrimitive)?.content?.trim().orEmpty()
                    if (url.isNotEmpty()) {
                        val headers = (obj["headers"] as? JsonObject)?.mapValues { (_, v) ->
                            (v as? JsonPrimitive)?.content.orEmpty()
                        }.orEmpty()
                        byId[id] = DesktopLocalMcpServerConfig(
                            id = id, name = key, transport = "http", url = url, headers = headers, enabled = true,
                        )
                    } else if (cmd.isNotEmpty()) {
                        val args = runCatching { obj["args"]?.jsonArray?.map { it.jsonPrimitive.content } }.getOrNull().orEmpty()
                        val env = (obj["env"] as? JsonObject)?.mapValues { (_, v) ->
                            (v as? JsonPrimitive)?.content.orEmpty()
                        }.orEmpty()
                        byId[id] = DesktopLocalMcpServerConfig(
                            id = id, name = key, transport = "stdio", command = cmd, args = args, env = env, enabled = true,
                        )
                    }
                }
            }
            return byId.values.sortedBy { it.name.lowercase() }
        }
    }
}
