package dev.leash.personal.desktop.chat

import dev.leash.personal.core.splitLineSuffix
import dev.leash.personal.core.workspaceOf
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.ui.chat.AttachmentMapper
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** A file a conversation named that is on this very PC. [inWorkspace]: the conversation works in a desktop folder here. */
internal class FileHere(val file: File, val inWorkspace: Boolean) {
    /** Whether the link's menu offers its default app: agents write into that folder, so nothing there is started. */
    val opensFromMenu: Boolean = inWorkspace && file.isFile && !DesktopOpener.startsProgram(file.name)
}

/**
 * [path] as the conversation [sessionId] wrote it, when that file is on this PC: in the desktop folder it works in, or
 * because the bridge (and a native agent) runs here. A relative path is taken from the conversation's folder.
 */
internal suspend fun findFileHere(shell: DesktopShell, path: String, agent: String, sessionId: String?): FileHere? {
    val state = shell.model.state.value
    val name = splitLineSuffix(path).first.removePrefix("file://")
    state.workspaceOf(sessionId)?.let { workspace -> return shell.localWorkspace.fileHere(workspace, name)?.let { FileHere(it, inWorkspace = true) } }
    val ctx = hostContext(state, agent)
    if (!AttachmentMapper.isLocalBridge(ctx) || AttachmentMapper.isContainerizedCC(ctx)) return null
    val cwd = sessionId?.let { shell.model.store(it).cwd }
    return withContext(Dispatchers.IO) {
        val file = File(name).let { if (it.isAbsolute) it else cwd?.let { folder -> File(folder, name) } }
        file?.takeIf { it.exists() }?.let { FileHere(it, inWorkspace = false) }
    }
}
