package dev.leash.personal.ui.chat

/**
 * Maps a file on this computer straight to the path the agent opens it at, when the agent can reach it (ios
 * MacAttachmentMapper): the bridge runs on this computer and the agent is native there, or it is containerized Claude Code
 * and the file is under one of its bind mounts. Then the message links the file in place instead of uploading a copy to
 * the agent's host (`~/.leash/uploads/`). Null whenever the agent can't reach it: the bytes are uploaded instead.
 *
 * Paths are compared as the local platform names them: on Windows case-insensitively, with `\\` or `/` between parts.
 */
object AttachmentMapper {
    /** What decides whether a local path is the agent's too. [localPlatform] uses the bridge's names ("win32", "darwin", "linux"). */
    data class HostContext(
        val localHome: String,
        val localHostname: String?,
        val localPlatform: String,
        val bridgeHome: String?,
        val bridgeHostname: String?,
        val bridgePlatform: String?,
        val agentId: String,
        val agentHome: String?,
        val ccMounts: List<Mount> = DEFAULT_CC_MOUNTS,
    )

    /** A containerized Claude Code bind mount: [container] inside, [localTilde] on this computer (`~` is the local home). */
    data class Mount(val container: String, val localTilde: String)

    data class MappedPath(val localPath: String, val agentPath: String, val name: String, val isDirectoryHint: Boolean)

    val DEFAULT_CC_MOUNTS = listOf(Mount("/config/workspace", "~/workspace"), Mount("/config/Downloads", "~/Downloads"))

    private fun isWindows(platform: String) = platform == "win32"

    /** True when the connected bridge runs on this computer (not a remote box). Before `ready` (nothing known) it is assumed local. */
    fun isLocalBridge(ctx: HostContext): Boolean {
        val platform = ctx.bridgePlatform?.trim().orEmpty()
        if (platform.isNotEmpty() && !platform.equals(ctx.localPlatform, ignoreCase = true)) return false
        val remote = normalizeHost(ctx.bridgeHostname)
        val local = normalizeHost(ctx.localHostname)
        return !(remote != null && local != null && remote != local)
    }

    /**
     * Strict test that the bridge runs on this very computer: both platform and host name are known and equal
     * (after host-name normalization), and a known bridge home does not contradict this user's home. Unknown values
     * (not connected yet, missing host name or platform) return false. A bridge in WSL or a Linux container on a
     * Windows or Mac PC reports platform `"linux"` and returns false.
     */
    fun isSameComputerBridge(ctx: HostContext): Boolean {
        val localPlatform = ctx.localPlatform.trim()
        val bridgePlatform = ctx.bridgePlatform?.trim().orEmpty()
        if (localPlatform.isEmpty() || bridgePlatform.isEmpty()) return false
        if (!bridgePlatform.equals(localPlatform, ignoreCase = true)) return false
        val local = normalizeHost(ctx.localHostname) ?: return false
        val remote = normalizeHost(ctx.bridgeHostname) ?: return false
        if (local != remote) return false
        val bridgeHome = ctx.bridgeHome?.trim().orEmpty()
        val localHome = ctx.localHome.trim()
        if (bridgeHome.isNotEmpty() && localHome.isNotEmpty()) {
            val win = isWindows(localPlatform.lowercase())
            val b = stripTrailingSeparator(bridgeHome, win)
            val l = stripTrailingSeparator(localHome, win)
            if (!samePath(b, l, win) && suffixUnder(b, l, win) == null) return false
        }
        return true
    }

    /** True when the agent's reported home is known to be under `/config` (containerized Claude Code), without the unknown-home fallback. */
    fun isKnownContainerizedCC(ctx: HostContext): Boolean = isConfigHome(ctx.agentHome)

    /** True when the agent is containerized Claude Code (its home under `/config`). */
    fun isContainerizedCC(ctx: HostContext): Boolean {
        val h = ctx.agentHome
        if (!h.isNullOrEmpty()) return isConfigHome(h)
        return ctx.agentId == "claude"
    }

    private fun isConfigHome(home: String?): Boolean = !home.isNullOrEmpty() && (home == "/config" || home.startsWith("/config/"))

    /** The path [ctx]'s agent opens [localPath] at, or null when the bytes must be uploaded. */
    fun mapToAgentPath(localPath: String, isDirectory: Boolean, ctx: HostContext): MappedPath? {
        if (!isLocalBridge(ctx)) return null
        val win = isWindows(ctx.localPlatform)
        val clean = stripTrailingSeparator(localPath, win)
        if (!isAbsolute(clean, win)) return null
        val name = lastComponent(clean, win)
        val home = stripTrailingSeparator(ctx.localHome, win)

        if (isContainerizedCC(ctx)) {
            for (m in ctx.ccMounts) {
                val mountLocal = expandTilde(m.localTilde, home, win)
                val mountContainer = stripTrailingSeparator(m.container, false)
                if (samePath(clean, mountLocal, win)) return MappedPath(clean, mountContainer, name.ifEmpty { mountContainer }, true)
                val suffix = suffixUnder(clean, mountLocal, win) ?: continue
                val mapped = mountContainer + suffix.replace('\\', '/')
                return MappedPath(clean, mapped, name.ifEmpty { mapped }, isDirectory)
            }
            return null
        }

        // a native agent here: its home (or the bridge's, before `ready`) must be this computer's home or under it;
        // any other home (an SSH agent's /home/ubuntu) means another filesystem
        val effective = (ctx.agentHome?.takeIf { it.isNotEmpty() } ?: ctx.bridgeHome)?.let { stripTrailingSeparator(it, win) }
        if (effective != null && !samePath(effective, home, win) && suffixUnder(effective, home, win) == null) return null
        return MappedPath(clean, clean, name.ifEmpty { clean }, isDirectory)
    }

    /**
     * The `file://` URI bridge-rs `platform::file_uri` builds for [path] (Windows separators become `/` behind a leading
     * `/`), with parentheses escaped too so a markdown `[@name](file://…)` link survives `foo (1).png`.
     */
    fun fileUri(path: String, platform: String): String {
        var s = stripTrailingSeparator(path, isWindows(platform))
        if (isWindows(platform)) {
            s = s.replace('\\', '/')
            if (!s.startsWith("/")) s = "/$s"
        }
        val out = StringBuilder("file://")
        for (ch in s) {
            when (ch) {
                '%' -> out.append("%25")
                '#' -> out.append("%23")
                '?' -> out.append("%3F")
                ' ' -> out.append("%20")
                '\t' -> out.append("%09")
                '\r' -> out.append("%0D")
                '\n' -> out.append("%0A")
                '(' -> out.append("%28")
                ')' -> out.append("%29")
                else -> out.append(ch)
            }
        }
        return out.toString()
    }

    /** The prompt block that links a mapped file in place (what `bridge/upload` returns for an uploaded one). */
    fun resourceLink(m: MappedPath, size: Long?, mimeType: String?, platform: String): Map<String, Any?> = buildMap {
        put("type", "resource_link")
        put("uri", fileUri(m.agentPath, platform))
        put("name", m.name)
        if (size != null && !m.isDirectoryHint) put("size", size)
        if (mimeType != null && !m.isDirectoryHint) put("mimeType", mimeType)
    }

    /** A mapped path's parent folder, short (`~/Downloads`, `/config/Downloads`). */
    fun compactFolderLabel(mappedPath: String, localHome: String, platform: String): String {
        val win = isWindows(platform)
        val clean = stripTrailingSeparator(mappedPath, win)
        val cut = clean.indexOfLast { it == '/' || (win && it == '\\') }
        val parent = if (cut <= 0) "" else clean.substring(0, cut)
        if (parent.isEmpty()) return mappedPath
        val home = stripTrailingSeparator(localHome, win)
        if (samePath(parent, home, win)) return "~"
        val under = suffixUnder(parent, home, win) ?: return parent
        return "~" + under
    }

    // MARK: paths

    private fun isSep(c: Char, win: Boolean) = c == '/' || (win && c == '\\')

    private fun isAbsolute(p: String, win: Boolean): Boolean =
        p.startsWith("/") || (win && (p.length >= 3 && p[0].isLetter() && p[1] == ':' && isSep(p[2], true) || p.startsWith("\\\\")))

    private fun stripTrailingSeparator(path: String, win: Boolean): String {
        var p = path
        // keep a root ("/", "C:\")
        while (p.length > 1 && isSep(p.last(), win) && !(win && p.length == 3 && p[1] == ':')) p = p.dropLast(1)
        return p
    }

    private fun lastComponent(p: String, win: Boolean): String = p.substring(p.indexOfLast { isSep(it, win) } + 1)

    private fun comparable(p: String, win: Boolean) = if (win) p.replace('\\', '/').lowercase() else p

    private fun samePath(a: String, b: String, win: Boolean) = comparable(a, win) == comparable(b, win)

    /** [p]'s part after [root] (starting at its separator) when [p] is inside [root]; a sibling like `Downloads2` is not. */
    private fun suffixUnder(p: String, root: String, win: Boolean): String? {
        val cp = comparable(p, win)
        val cr = comparable(root, win)
        if (!cp.startsWith("$cr/")) return null
        return p.substring(root.length)
    }

    private fun expandTilde(tilde: String, home: String, win: Boolean): String {
        val t = stripTrailingSeparator(tilde, false)
        if (t == "~") return home
        if (t.startsWith("~/")) return home + (if (win) t.substring(1).replace('/', '\\') else t.substring(1))
        return t
    }

    private fun normalizeHost(host: String?): String? {
        var h = host?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        if (h.endsWith(".local")) h = h.dropLast(6)
        return h.ifEmpty { null }
    }
}
