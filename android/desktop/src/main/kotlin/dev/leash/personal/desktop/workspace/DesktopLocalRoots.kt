package dev.leash.personal.desktop.workspace

import java.io.File
import java.nio.file.Path

/**
 * Which folders a request may work in: the ones allowed in Settings or, without such a list, the ones picked on this
 * computer, and Leash's own worktrees of a repository in one of them. The root in a request comes from the bridge (and
 * there perhaps from an agent), so it is never taken as the user's choice.
 */
internal class DesktopLocalRoots(private val config: DesktopLocalWorkspaceConfig, private val worktrees: DesktopLocalWorktree) {
    private val permitted: List<Path> by lazy {
        config.permittedRoots.mapNotNull { root ->
            runCatching { File(DesktopLocalWorkspaceConfig.expandHome(root)).toPath().toRealPath() }.getOrNull()
        }
    }

    fun validated(raw: String?): Path {
        val folder = existing(raw)
        if (permitted.any { folder.startsWith(it) } || worktrees.belongs(folder, permitted)) return folder
        error(refusal())
    }

    fun validatedOrNull(raw: String?): Path? = runCatching { validated(raw) }.getOrNull()

    /**
     * The repository a finished task is merged into. It may lie above the picked folder: the task was started from there,
     * and git works on the whole repository. A list in Settings is taken at its word.
     */
    fun validatedRepository(raw: String?): Path {
        val folder = existing(raw)
        if (config.allowedRoots.isEmpty()) {
            val shared = worktrees.sharedGitFolder(folder)
            if (shared != null && permitted.any { worktrees.sharedGitFolder(it) == shared }) return folder
        }
        return validated(raw)
    }

    private fun existing(raw: String?): Path {
        val text = raw?.trim().orEmpty()
        if (text.isEmpty() || '\u0000' in text) error("workspace root is missing")
        val name = DesktopLocalWorkspaceConfig.expandHome(text)
        val file = File(name)
        // only to look at another computer signs the user in there, so somebody must have picked a folder on one
        val onlyHere = permitted.none { DesktopLocalPaths.isNetwork(it.toString()) }
        if (onlyHere && (DesktopLocalPaths.isNetwork(name) || DesktopLocalPaths.withoutLinks(file.toPath().toAbsolutePath().normalize()) == null)) error(refusal())
        if (!file.isDirectory) error("workspace root does not exist: $raw")
        return file.toPath().toRealPath()
    }

    private fun refusal(): String =
        if (config.allowedRoots.isNotEmpty()) "folder is outside allowed workspace folders in Settings"
        else "folder was not picked on this computer: the user has to choose it there once, or allow it in Settings"
}
