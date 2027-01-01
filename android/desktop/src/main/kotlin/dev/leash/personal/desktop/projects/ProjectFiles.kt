package dev.leash.personal.desktop.projects

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.DesktopLinkMenu
import dev.leash.personal.desktop.chat.DesktopWindowSheet
import dev.leash.personal.desktop.chat.openNamedFile
import dev.leash.personal.desktop.inspector.FilePreview
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.components.Transcript
import dev.leash.personal.ui.markdown.LocalLinkMenu
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch

/** A file named on a page that has no inspector, with the conversation that named it: a relative path is taken from its folder. */
internal data class ProjectFile(val path: String, val agent: String, val sessionId: String?)

/** File links in [content] open over the project page (ios MacProjectsArea's `openedFile`), as files of the conversation [sessionId]. */
@Composable
internal fun ProjectFileLinks(drafts: ProjectDrafts, agent: String, sessionId: String?, content: @Composable () -> Unit) =
    SheetFileLinks({ drafts.file = it }, agent, sessionId, content)

/** The file picked on the page, over everything on it. Nothing under it changes, and leaving the page closes it. */
@Composable
internal fun ProjectFileSheet(drafts: ProjectDrafts) {
    DisposableEffect(drafts) { onDispose { drafts.file = null } }
    FileSheet(drafts.file) { drafts.file = null }
}

/**
 * File links in [content] are files of the conversation [sessionId], and a click gives one to [show], for a page without an
 * inspector: the window's own opener would show nothing there and leave its panel open for the next conversation.
 */
@Composable
internal fun SheetFileLinks(show: (ProjectFile) -> Unit, agent: String, sessionId: String?, content: @Composable () -> Unit) {
    val now by rememberUpdatedState(ProjectFile("", agent, sessionId))
    val showNow by rememberUpdatedState(show)
    val shell = LocalDesktopShell.current
    // rendered text keeps the opener it was drawn with, so it is one opener that reads what is current
    val open: (String) -> Unit = remember(shell) {
        { path ->
            val file = now.copy(path = path)
            shell.scope.launch(start = CoroutineStart.UNDISPATCHED) { openNamedFile(shell, path, file.agent, file.sessionId) { showNow(file) } }
        }
    }
    val menu = remember { DesktopLinkMenu({ now.sessionId }, { now.agent }) }
    CompositionLocalProvider(
        LocalOpenFile provides open,
        LocalLinkMenu provides menu,
        LocalTranscript provides Transcript(agent, sessionId),
        content = content,
    )
}

/** [file] over the page it was picked on. */
@Composable
internal fun FileSheet(file: ProjectFile?, close: () -> Unit) {
    if (file == null) return
    DesktopWindowSheet(close, maxWidth = 860.dp) {
        key(file) { FilePreview(file.path, file.agent, file.sessionId, onClose = close, inSheet = true) }
    }
}
