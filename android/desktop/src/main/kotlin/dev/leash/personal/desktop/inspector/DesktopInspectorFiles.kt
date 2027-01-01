package dev.leash.personal.desktop.inspector

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.SwapHoriz
import androidx.compose.material.icons.outlined.SwapVert
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.FileDownloadProgress
import dev.leash.personal.core.Problem
import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.core.toProblem
import dev.leash.personal.core.folderShown
import dev.leash.personal.core.hostFileName
import dev.leash.personal.core.splitLineSuffix
import dev.leash.personal.core.workspaceOf
import dev.leash.personal.desktop.app.InspectorPlacement
import dev.leash.personal.desktop.app.InspectorTarget
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.app.SplitPane
import dev.leash.personal.desktop.chat.DesktopChatView
import dev.leash.personal.desktop.chat.FileHere
import dev.leash.personal.desktop.chat.findFileHere
import dev.leash.personal.desktop.chat.onAnyPress
import dev.leash.personal.desktop.chat.rememberFileOpener
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.res.chatd_path_copied
import dev.leash.personal.desktop.res.insp_back_to_list
import dev.leash.personal.desktop.res.insp_copy_path
import dev.leash.personal.desktop.res.insp_empty_folder
import dev.leash.personal.desktop.res.insp_folder_up
import dev.leash.personal.desktop.res.insp_no_folder
import dev.leash.personal.desktop.res.insp_open_with
import dev.leash.personal.desktop.res.insp_refresh
import dev.leash.personal.desktop.res.insp_show_in_explorer
import dev.leash.personal.desktop.res.insp_split_none
import dev.leash.personal.desktop.res.insp_split_none_desc
import dev.leash.personal.desktop.res.insp_split_pick
import dev.leash.personal.desktop.res.insp_split_swap_help_bottom
import dev.leash.personal.desktop.res.insp_split_swap_help_trailing
import dev.leash.personal.desktop.res.insp_wrap
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.problemText
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.design.components.EmptyState
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LoadingState
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.plainTextClipEntry
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.files.FileKinds
import dev.leash.personal.ui.files.FileStore
import dev.leash.personal.ui.files.FileViewerBody
import dev.leash.personal.ui.files.Loaded
import dev.leash.personal.ui.files.loadTarget
import dev.leash.personal.ui.files.ViewTarget
import dev.leash.personal.ui.res.file_loading
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.ui.res.Res as SharedRes

/**
 * Where the preview keeps the files it fetched (the user's temp folder), for Open with and Show in File Explorer. A name
 * comes from the bridge: only its last part counts, as a whole path (`C:\...\plan.md`) would lead out of the temp folder, to
 * the user's own file.
 */
internal object DesktopFileStore : FileStore {
    private val root: File by lazy { File(System.getProperty("java.io.tmpdir"), "leash-files").apply { mkdirs() } }

    override fun createTarget(name: String): File = File(root, UUID.randomUUID().toString()).apply { mkdirs() }.resolve(FileKinds.safeName(name.substringAfterLast('\\')).takeUnless { it.all { c -> c == '.' } } ?: "file")

    override fun write(name: String, data: ByteArray): File = createTarget(name).apply { writeBytes(data) }
}

// MARK: files

/** The project's files (ios MacInspectorFilesTab): a folder list, and the picked file previewed in place. */
@Composable
internal fun InspectorFiles(sessionId: String) {
    val nav = LocalDesktopShell.current.navigation
    when (val t = nav.inspectorTarget) {
        is InspectorTarget.File -> {
            val model = LocalDesktopShell.current.model
            val from = t.sessionId ?: sessionId
            val store = remember(from) { model.store(from) }
            FilePreview(t.path, store.agent, from, onClose = { nav.clearInspectorTarget() })
        }
        else -> FolderBrowser(sessionId)
    }
}

@Composable
private fun FolderBrowser(sessionId: String) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val nav = shell.navigation
    val store = remember(sessionId) { model.store(sessionId) }
    val c = Leash.colors
    val cwd = store.cwd
    var path by remember(sessionId) { mutableStateOf(cwd) }
    var result by remember(sessionId) { mutableStateOf<BrowseResult?>(null) }
    var error by remember(sessionId) { mutableStateOf<Problem?>(null) }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(path, reload) {
        val p = path ?: return@LaunchedEffect
        error = null
        try {
            result = model.browse(p, store.agent, sessionId = store.sessionId)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.toProblem()
        }
    }
    if (cwd == null) {
        EmptyState(LeashIcons.folder, stringResource(Res.string.insp_no_folder), Modifier.fillMaxSize().padding(24.dp))
        return
    }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth().height(34.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            val parent = result?.parent
            ToolbarIconButton(LeashIcons.back, stringResource(Res.string.insp_folder_up), enabled = parent != null) { path = parent }
            Text(result?.path ?: path.orEmpty(), Modifier.weight(1f), style = DeskType.of(11.5f, mono = true), color = c.textSecondary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            ToolbarIconButton(LeashIcons.refresh, stringResource(Res.string.insp_refresh)) { reload++ }
        }
        val r = result
        when {
            error != null -> EmptyState(LeashIcons.failed, problemText(error!!), Modifier.fillMaxSize().padding(24.dp))
            r == null -> LoadingState(stringResource(SharedRes.string.file_loading), Modifier.fillMaxWidth().padding(top = 40.dp))
            r.dirs.isEmpty() && r.files.isEmpty() -> EmptyState(LeashIcons.folder, stringResource(Res.string.insp_empty_folder), Modifier.fillMaxSize().padding(24.dp))
            else -> LazyColumn(Modifier.fillMaxSize().padding(horizontal = 6.dp)) {
                items(r.dirs, key = { "d:$it" }) { name -> EntryRow(name, true) { path = join(r.path, name) } }
                items(r.files, key = { "f:$it" }) { name -> EntryRow(name, false) { nav.inspectFile(join(r.path, name)) } }
            }
        }
    }
}

@Composable
private fun EntryRow(name: String, dir: Boolean, onClick: () -> Unit) {
    val c = Leash.colors
    Row(
        Modifier.fillMaxWidth().height(28.dp).deskHover(6.dp).pressable(onClick = onClick).padding(horizontal = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(if (dir) LeashIcons.folder else LeashIcons.file, null, Modifier.size(14.dp), tint = if (dir) c.accent else c.textTertiary)
        Text(name, Modifier.weight(1f), style = DeskType.of(12.5f), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
        if (dir) Icon(LeashIcons.chevronRight, null, Modifier.size(11.dp), tint = c.textTertiary)
    }
}

/** A name under a folder of the agent's host, with that host's separator. */
private fun join(folder: String, name: String): String {
    val sep = if (folder.contains('\\') && !folder.contains('/')) "\\" else "/"
    return if (folder.endsWith(sep)) folder + name else folder + sep + name
}

/**
 * A file on the agent's host. The panel shows it in place of the folder list, the project page [inSheet] over itself.
 * [sessionId] is the conversation that named it: a relative path is taken from its folder. [onClose] leads back.
 */
@Composable
internal fun FilePreview(path: String, agent: String, sessionId: String?, onClose: () -> Unit, inSheet: Boolean = false) {
    val shell = LocalDesktopShell.current
    val model = shell.model
    val state by model.state.collectAsState()
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboard.current
    val target = remember(path) { ViewTarget.Path(path) }
    var loaded by remember(path) { mutableStateOf<Loaded?>(null) }
    var error by remember(path) { mutableStateOf<Problem?>(null) }
    var progress by remember(path) { mutableStateOf<FileDownloadProgress?>(null) }
    var wrap by remember { mutableStateOf(false) }
    var attempt by remember(path) { mutableIntStateOf(0) }
    LaunchedEffect(path, agent, sessionId, attempt) {
        loaded = null
        error = null
        try {
            loaded = loadTarget(DesktopFileStore, model, target, agent, sessionId) { progress = it }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.toProblem()
        }
    }
    // the file itself, when it is on this PC: shown and opened in place of the copy that was fetched
    var here by remember(path) { mutableStateOf<FileHere?>(null) }
    LaunchedEffect(path, agent, sessionId, state.workspaceOf(sessionId), state.bridgeHostname) { here = findFileHere(shell, path, agent, sessionId) }
    val name = remember(path) { hostFileName(splitLineSuffix(path).first).substringAfterLast('\\') }
    // an agent put it into a folder of this PC, or named it on a project page: a click may show a program, never run it
    fun onlyShown(h: FileHere?) = h?.outside == true || (inSheet || h?.inWorkspace == true) && (DesktopOpener.startsProgram(name) || h != null && DesktopOpener.startsProgram(h.file.name))
    // looked up again at the click: the file may have come or gone since
    fun show(copy: File?) { scope.launch { (findFileHere(shell, path, agent, sessionId)?.file ?: copy)?.let { DesktopOpener.showInExplorer(it) } } }
    fun open(copy: File) {
        scope.launch {
            val h = findFileHere(shell, path, agent, sessionId)
            val file = h?.file ?: copy
            if (onlyShown(h)) DesktopOpener.showInExplorer(file) else DesktopOpener.openFile(file)
        }
    }
    val copied = stringResource(Res.string.chatd_path_copied)
    fun copyPath(p: String) { scope.launch { clipboard.setClipEntry(plainTextClipEntry("path", p)); DesktopToasts.show(copied, LeashIcons.copy) } }
    fun fileOf(l: Loaded?): File? = when (l) {
        is Loaded.Text -> l.file
        is Loaded.Image -> l.file
        is Loaded.Pdf -> l.file
        is Loaded.Other -> l.file
        else -> null
    }
    val buttons: @Composable RowScope.() -> Unit = {
        if (loaded is Loaded.Text) ToolbarIconButton(LeashIcons.wrapText, stringResource(Res.string.insp_wrap), tint = if (wrap) c.accent else c.textSecondary) { wrap = !wrap }
        ToolbarIconButton(LeashIcons.copy, stringResource(Res.string.insp_copy_path)) { copyPath(path) }
        if (here != null) ToolbarIconButton(LeashIcons.folder, stringResource(Res.string.insp_show_in_explorer)) { show(null) }
        val file = fileOf(loaded)
        if (file != null && !onlyShown(here)) ToolbarIconButton(LeashIcons.openExternal, stringResource(Res.string.insp_open_with)) { open(file) }
    }
    Column(Modifier.fillMaxSize()) {
        if (inSheet) {
            SheetHeader(name, close = onClose, subtitle = path, accessory = { Row(horizontalArrangement = Arrangement.spacedBy(4.dp), content = buttons) })
        } else {
            Row(Modifier.fillMaxWidth().height(34.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                ToolbarIconButton(LeashIcons.back, stringResource(Res.string.insp_back_to_list), onClick = onClose)
                Text(path.substringAfterLast('/').substringAfterLast('\\'), Modifier.weight(1f), style = DeskType.of(12.5f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                buttons()
            }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(Desk.colors.hairline))
        Box(Modifier.weight(1f).fillMaxWidth()) {
            FileViewerBody(
                target = target, loaded = loaded, error = error, progress = progress, wrap = wrap, top = 8.dp,
                problemText = ::problemText, onRetry = { attempt++ }, onCopyPath = ::copyPath,
                onShare = { l -> show(l.file) },
                onOpen = { l -> open(l.file) },
                onSave = { l -> show(l.file) },
            )
        }
    }
}

// MARK: split

/**
 * A second conversation beside or under the first (ios MacInspectorSplitTab): which one, Swap, and the conversation itself.
 * A click focuses a pane; a conversation picked in the sidebar opens in the focused one.
 */
@Composable
internal fun InspectorSplit(primaryId: String) {
    val shell = LocalDesktopShell.current
    val nav = shell.navigation
    val state by shell.model.state.collectAsState()
    val c = Leash.colors
    val others = remember(state.sessions, primaryId) {
        state.sessions.filter { it.id != primaryId && it.thread == null }.sortedByDescending { it.updatedAtMs ?: 0L }
    }
    // no pinned conversation: the most recent other one
    val splitId = nav.splitSessionId?.takeIf { it != primaryId } ?: others.firstOrNull()?.id
    if (splitId == null) {
        EmptyState(Icons.Outlined.SwapHoriz, stringResource(Res.string.insp_split_none), Modifier.fillMaxSize().padding(24.dp), message = stringResource(Res.string.insp_split_none_desc))
        return
    }
    val focused = nav.focusedPane == SplitPane.Split
    val bottom = nav.effectiveInspectorPlacement == InspectorPlacement.Bottom
    Column(
        Modifier.fillMaxSize().onAnyPress { nav.focusPane(SplitPane.Split) }
            .then(if (focused) Modifier.border(1.5.dp, c.accent.copy(alpha = 0.45f)) else Modifier),
    ) {
        Row(Modifier.fillMaxWidth().height(34.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            var menu by remember { mutableStateOf(false) }
            val current = state.sessions.firstOrNull { it.id == splitId }
            Box(Modifier.weight(1f)) {
                Row(Modifier.deskHover(6.dp).pressable { menu = true }.padding(horizontal = 6.dp, vertical = 3.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    if (focused) Box(Modifier.size(6.dp).background(c.accent, ContinuousShape(3.dp)))
                    Text(current?.displayTitle ?: current?.folderName ?: splitId.take(8), style = DeskType.of(12.5f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Icon(LeashIcons.chevronDown, stringResource(Res.string.insp_split_pick), Modifier.size(11.dp), tint = c.textTertiary)
                }
                LeashMenu(menu, { menu = false }) {
                    others.take(14).forEach { s ->
                        LeashMenuItem(s.displayTitle ?: s.folderName.ifEmpty { s.shortId }, { menu = false; nav.splitSessionId = s.id }, supporting = state.folderShown(s), checkable = true, checked = s.id == splitId)
                    }
                }
            }
            ToolbarIconButton(
                if (bottom) Icons.Outlined.SwapVert else Icons.Outlined.SwapHoriz,
                stringResource(if (bottom) Res.string.insp_split_swap_help_bottom else Res.string.insp_split_swap_help_trailing),
            ) {
                nav.splitSessionId = primaryId
                nav.select(splitId)
            }
        }
        Box(Modifier.fillMaxWidth().height(1.dp).background(Desk.colors.hairline))
        CompositionLocalProvider(LocalOpenFile provides rememberFileOpener(splitId, primary = false)) {
            DesktopChatView(splitId, primary = false, openSession = { nav.openConversation(it) }, modifier = Modifier.weight(1f).fillMaxWidth())
        }
    }
}
