package dev.leash.personal.desktop.chat

import dev.leash.personal.core.splitLineSuffix
import dev.leash.personal.core.workspaceOf
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.res.chatd_path_gone
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.workspace.DesktopLocalPaths
import dev.leash.personal.ui.chat.AttachmentMapper
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.files.FileKinds
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.jetbrains.compose.resources.getString

/**
 * A file or folder a conversation named that is on this very PC. [inWorkspace]: the conversation works in a desktop folder here
 * and the file is in it; [outside]: it works in one, and the file is elsewhere.
 */
internal class FileHere(val file: File, val inWorkspace: Boolean, val outside: Boolean = false) {
    /** Whether the link's menu offers its default app: agents write into that folder, so nothing there is started. */
    val opensFromMenu: Boolean = inWorkspace && file.isFile && !DesktopOpener.startsProgram(file.name)

    /** Whether the viewer has nothing to show of it, so that a click shows it in Explorer. */
    val onlyInExplorer: Boolean = outside || file.isDirectory || !FileKinds.hasPreview(file.name)
}

/** What this PC knows of a path: the file, or that it is a path of this PC and nothing is there ([gone]). Else it is another computer's. */
internal class LookHere(val file: FileHere?, val gone: Boolean = false)

/** See [lookHere]. */
internal suspend fun findFileHere(shell: DesktopShell, path: String, agent: String, sessionId: String?): FileHere? = lookHere(shell, path, agent, sessionId).file

/**
 * [path] as the conversation [sessionId] wrote it, when that file is on this PC: in the desktop folder it works in, by its
 * whole path elsewhere on this PC, or because the bridge (and a native agent) runs here. A relative path is taken from the
 * conversation's folder.
 */
internal suspend fun lookHere(shell: DesktopShell, path: String, agent: String, sessionId: String?): LookHere {
    val state = shell.model.state.value
    val name = splitLineSuffix(path).first.removePrefix("file://")
    state.workspaceOf(sessionId)?.let { workspace ->
        shell.localWorkspace.fileHere(workspace, name)?.let { return LookHere(FileHere(it, inWorkspace = true)) }
        val place = shell.localWorkspace.elsewhereHere(workspace, name) ?: return LookHere(null)
        return LookHere(place.file?.let { FileHere(it.toFile(), inWorkspace = false, outside = true) }, gone = !place.there)
    }
    val ctx = hostContext(state, agent)
    // a mere look at \\host\share signs this user in there
    if (!AttachmentMapper.isLocalBridge(ctx) || AttachmentMapper.isContainerizedCC(ctx) || DesktopLocalPaths.isNetwork(name)) return LookHere(null)
    val cwd = sessionId?.let { shell.model.store(it).cwd }
    return withContext(Dispatchers.IO) {
        val named = File(name)
        val file = if (named.isAbsolute) named else cwd?.let { File(it, name) }
        if (file?.exists() == true) LookHere(FileHere(file, inWorkspace = false)) else LookHere(null, gone = named.isAbsolute)
    }
}

/**
 * A click on a file's link in the conversation [sessionId]: [preview] shows it, unless the viewer could not. Then Explorer
 * shows where it is; nothing is ever started. Of a path of this PC where nothing is, a toast says so.
 */
internal suspend fun openNamedFile(shell: DesktopShell, path: String, agent: String, sessionId: String?, preview: () -> Unit) {
    val look = lookHere(shell, path, agent, sessionId)
    when {
        look.gone -> DesktopToasts.show(getString(Res.string.chatd_path_gone), LeashIcons.failed)
        look.file?.onlyInExplorer == true -> DesktopOpener.showInExplorer(look.file.file)
        else -> preview()
    }
}
