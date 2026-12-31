package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.PosixFilePermissions
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.UUID
import kotlinx.serialization.Serializable
import kotlinx.serialization.Transient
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
    /** Optional root allowlist (Settings); empty permits the folders in `pickedRoots` and no others. */
    val allowedRoots: List<String> = emptyList(),
    /** The folders the user chose on this computer for a conversation or a project. */
    val pickedRoots: List<String> = emptyList(),
    /** `"auto"`, `"git-bash"`, `"powershell"`, `"cmd"`, `"zsh"`, `"bash"`. */
    val shellPreference: String = "auto",
    val mcpServers: List<DesktopLocalMcpServerConfig> = emptyList(),
    val skillPaths: List<String> = listOf(
        "~/.claude/skills",
        "~/.agents/skills",
        "~/.codex/skills",
    ),
    val disabledSkills: List<String> = emptyList(),
    /** These are the defaults because the saved config could not be read just then; they must not replace it. */
    @Transient val unread: Boolean = false,
) {
    /** The folders a request may work in: the allowlist, or without one the folders picked on this computer. */
    val permittedRoots: List<String> get() = allowedRoots.ifEmpty { pickedRoots }

    /**
     * This config with `path` remembered as picked; unchanged when it is no folder or a picked one covers it already. The
     * home folder or a whole drive is remembered only when the user `agreed` to that.
     */
    fun withPickedRoot(path: String, agreed: Boolean = false): DesktopLocalWorkspaceConfig {
        val added = realFolder(path) ?: return this
        if (covers(pickedRoots, added)) return this
        if (!agreed && isBroad(added)) return this
        val kept = pickedRoots.filterNot { root -> realFolder(root)?.startsWith(added) == true }
        return copy(pickedRoots = kept + added.toString())
    }

    /** Whether picking `path` would open the home folder or a whole drive to agents, which the user has not agreed to yet. */
    fun needsConsent(path: String): Boolean = allowedRoots.isEmpty() && opensTooMuch(path)

    /** The first of `folders` a form may fill in by itself: not the home folder or a drive, unless agents may work there already. */
    fun proposal(folders: List<String>): String? = folders.firstOrNull { !opensTooMuch(it) }

    private fun opensTooMuch(path: String): Boolean {
        val folder = realFolder(path) ?: return false
        return isBroad(folder) && !covers(permittedRoots, folder)
    }

    private fun covers(roots: List<String>, folder: Path): Boolean = roots.any { root -> realFolder(root)?.let { folder.startsWith(it) } == true }

    /** The servers in `found` this config does not have yet (by name, or started the same way), each with an id of its own. */
    fun newServersFrom(found: List<DesktopLocalMcpServerConfig>): List<DesktopLocalMcpServerConfig> {
        fun target(s: DesktopLocalMcpServerConfig) = if (s.transport == "http") listOf(s.url, s.headers) else listOf(s.command, s.args, s.env)
        val names = mcpServers.mapTo(HashSet()) { it.name.trim().lowercase() }
        val targets = mcpServers.mapTo(HashSet()) { target(it) }
        val taken = mcpServers.mapTo(HashSet()) { it.id }
        return found.mapNotNull { server ->
            if (server.name.trim().lowercase() in names || target(server) in targets) return@mapNotNull null
            val id = uniqueServerId(server.name, taken)
            taken += id
            names += server.name.trim().lowercase()
            targets += target(server)
            server.copy(id = id)
        }
    }

    /** Every server with an id that works as a tool name prefix and that no other server has. */
    private fun withUsableServerIds(): DesktopLocalWorkspaceConfig {
        val taken = HashSet<String>()
        return copy(mcpServers = mcpServers.map { server -> server.copy(id = uniqueServerId(server.id, taken).also { taken += it }) })
    }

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

        /**
         * The saved config. A damaged one is moved aside (never overwritten), and the defaults apply. One that cannot be
         * read, because another program holds it for a moment, stays where it is: the defaults are then marked `unread`.
         */
        fun load(file: File = configFile()): DesktopLocalWorkspaceConfig = load(file, File::readText)

        internal fun load(file: File, read: (File) -> String): DesktopLocalWorkspaceConfig {
            if (!file.isFile) return DesktopLocalWorkspaceConfig()
            restrictToOwner(file)
            val text = readPatiently(file, read) ?: return DesktopLocalWorkspaceConfig(unread = true)
            decode(text)?.let { return it.withUsableServerIds() }
            setAside(file)
            return DesktopLocalWorkspaceConfig()
        }

        /** What a change starts from: `current`, or the saved config when that could not be read before. */
        fun current(current: DesktopLocalWorkspaceConfig, file: File): DesktopLocalWorkspaceConfig = if (current.unread) load(file) else current

        private fun readPatiently(file: File, read: (File) -> String): String? {
            repeat(READ_ATTEMPTS) { attempt ->
                if (attempt > 0) Thread.sleep(READ_PAUSE_MS)
                try {
                    return read(file)
                } catch (_: IOException) {
                    // Held by a virus scanner or a backup, most likely.
                }
            }
            return null
        }

        /**
         * Writes `config` in one step into a file only its owner can read (MCP environments and headers hold secrets). On
         * Windows it takes over the access rules of the user's profile folder. False when nothing was written: the disk
         * refused, a file that cannot be read is there, or a damaged one that cannot be moved aside.
         */
        fun save(config: DesktopLocalWorkspaceConfig, file: File = configFile()): Boolean = runCatching {
            if (config.unread) return@runCatching false
            val target = file.absoluteFile
            val folder = target.parentFile.toPath()
            Files.createDirectories(folder)
            // Reading throws when the file is held: then nothing is written.
            if (target.isFile && decode(target.readText()) == null && !setAside(target)) return@runCatching false
            // createTempFile makes it readable by its owner only where the file system knows POSIX permissions.
            val tmp = Files.createTempFile(folder, ".${target.name}-", ".tmp")
            try {
                Files.write(tmp, (json.encodeToString(config) + "\n").toByteArray(Charsets.UTF_8))
                try {
                    Files.move(tmp, target.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
                } catch (_: AtomicMoveNotSupportedException) {
                    Files.move(tmp, target.toPath(), StandardCopyOption.REPLACE_EXISTING)
                }
            } finally {
                Files.deleteIfExists(tmp)
            }
            true
        }.getOrDefault(false)

        private const val READ_ATTEMPTS = 4
        private const val READ_PAUSE_MS = 150L

        private fun decode(text: String): DesktopLocalWorkspaceConfig? =
            runCatching { json.decodeFromString<DesktopLocalWorkspaceConfig>(text) }.getOrNull()

        /** Where the folder `path` really is; null when there is none. */
        private fun realFolder(path: String): Path? =
            runCatching { File(expandHome(path)).toPath().toRealPath() }.getOrNull()?.takeIf { Files.isDirectory(it) }

        /** The user's home folder, one above it, or a whole drive. */
        private fun isBroad(folder: Path): Boolean = folder.parent == null || realFolder(homeDir())?.startsWith(folder) == true

        private fun setAside(file: File): Boolean = runCatching {
            val stamp = LocalDateTime.now().format(DateTimeFormatter.ofPattern("yyyyMMdd-HHmmss-SSS"))
            Files.move(file.toPath(), File(file.absoluteFile.parentFile, "${file.nameWithoutExtension}.bad-$stamp.json").toPath())
        }.isSuccess

        private fun restrictToOwner(file: File) {
            val path = file.toPath()
            if ("posix" !in path.fileSystem.supportedFileAttributeViews()) return
            runCatching { Files.setPosixFilePermissions(path, PosixFilePermissions.fromString("rw-------")) }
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

        /** A server's id is the prefix of its tools' names, `<id>__<tool>`: letters, digits, `-` and single `_` only. */
        fun sanitizeServerId(raw: String): String {
            val cleaned = raw.map { ch ->
                if (ch.code < 128 && (ch.isLetterOrDigit() || ch == '_' || ch == '-')) ch else '_'
            }.joinToString("").replace(Regex("_{2,}"), "_").trim('_')
            return cleaned.ifEmpty { "mcp" }
        }

        /** The id for a server named `raw`, numbered (`-2`, `-3`) when another server has it: names in Chinese all end up as `mcp`. */
        fun uniqueServerId(raw: String, taken: Set<String>): String {
            val base = sanitizeServerId(raw)
            if (base !in taken) return base
            return generateSequence(2) { it + 1 }.map { "$base-$it" }.first { it !in taken }
        }

        /** An MCP server's arguments as the editor shows them: one per line, so that spaces inside one survive. */
        fun argsToText(args: List<String>): String = args.joinToString("\n")

        /** The arguments in the editor's `text`; exactly `original` while the text was not touched. */
        fun argsFromText(text: String, original: List<String> = emptyList()): List<String> =
            if (text == argsToText(original)) original else text.lines().filter { it.isNotBlank() }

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
            val byName = linkedMapOf<String, DesktopLocalMcpServerConfig>()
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
                        byName[key] = DesktopLocalMcpServerConfig(
                            id = id, name = key, transport = "http", url = url, headers = headers, enabled = true,
                        )
                    } else if (cmd.isNotEmpty()) {
                        val args = runCatching { obj["args"]?.jsonArray?.map { it.jsonPrimitive.content } }.getOrNull().orEmpty()
                        val env = (obj["env"] as? JsonObject)?.mapValues { (_, v) ->
                            (v as? JsonPrimitive)?.content.orEmpty()
                        }.orEmpty()
                        byName[key] = DesktopLocalMcpServerConfig(
                            id = id, name = key, transport = "stdio", command = cmd, args = args, env = env, enabled = true,
                        )
                    }
                }
            }
            return byName.values.sortedBy { it.name.lowercase() }
        }
    }
}
