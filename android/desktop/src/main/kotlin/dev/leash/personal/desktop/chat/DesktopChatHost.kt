package dev.leash.personal.desktop.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.automirrored.outlined.ViewSidebar
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CallToAction
import androidx.compose.material.icons.outlined.HorizontalSplit
import androidx.compose.material.icons.outlined.VerticalSplit
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.input.pointer.pointerHoverIcon
import androidx.compose.ui.input.pointer.PointerIcon
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.Dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.folderShown
import dev.leash.personal.desktop.app.InspectorPlacement
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.app.SplitPane
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.inspector.DesktopInspectorPanel
import dev.leash.personal.desktop.res.chatd_browse_files
import dev.leash.personal.desktop.res.chatd_conversation
import dev.leash.personal.desktop.res.chatd_copy_folder_path
import dev.leash.personal.desktop.res.chatd_fork
import dev.leash.personal.desktop.res.chatd_inspector_close
import dev.leash.personal.desktop.res.chatd_inspector_open
import dev.leash.personal.desktop.res.chatd_more
import dev.leash.personal.desktop.res.chatd_new_here
import dev.leash.personal.desktop.res.chatd_path_copied
import dev.leash.personal.desktop.res.chatd_shell_toggle
import dev.leash.personal.desktop.res.chatd_show_folder_in_explorer
import dev.leash.personal.desktop.res.chatd_split_help_bottom
import dev.leash.personal.desktop.res.chatd_split_help_trailing
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.DesktopToolbarItems
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.ui.chat.AttachmentMapper
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LocalSheetPresenter
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.plainTextClipEntry
import java.awt.Cursor
import java.io.File
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/**
 * The chat workspace (ios MacChatHost): the selected conversation, and the inspector panel stacked under it or docked
 * beside it (DesktopNavigation decides where), with a handle to resize the split. One host across the selection;
 * [openSession] follows a link to another conversation.
 */
@Composable
fun DesktopChatHost(sessionId: String, openSession: (String) -> Unit) {
    val nav = LocalDesktopShell.current.navigation
    // a file or diff picked in one conversation does not follow to the next
    var shown by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(sessionId) {
        if (shown != null && shown != sessionId) nav.clearInspectorTarget()
        shown = sessionId
    }
    CompositionLocalProvider(LocalSheetPresenter provides DesktopSheetPresenter) {
        val primary: @Composable (Modifier) -> Unit = { m -> PrimaryPane(sessionId, openSession, m) }
        when {
            !nav.showInspector -> primary(Modifier.fillMaxSize())
            nav.effectiveInspectorPlacement == InspectorPlacement.Bottom -> BoxWithConstraints(Modifier.fillMaxSize()) {
                val total = maxHeight
                val density = LocalDensity.current
                val minPane = 220.dp
                val ratio = nav.bottomSplitRatio.coerceIn(RATIO_MIN, RATIO_MAX)
                val panel = (total * ratio).coerceIn(minOf(minPane, total / 2), maxOf(total - minPane, total / 2))
                Column(Modifier.fillMaxSize()) {
                    primary(Modifier.weight(1f).fillMaxWidth())
                    SplitHandle(Orientation.Vertical, onDrag = { px ->
                        val totalPx = with(density) { total.toPx() }
                        if (totalPx > 0f) nav.bottomSplitRatio = (nav.bottomSplitRatio - px / totalPx).coerceIn(RATIO_MIN, RATIO_MAX)
                    }, onReset = { nav.bottomSplitRatio = RATIO_DEFAULT })
                    DesktopInspectorPanel(sessionId, Modifier.height(panel).fillMaxWidth())
                }
            }
            else -> {
                var width by remember { mutableFloatStateOf(TRAILING_IDEAL) }
                val density = LocalDensity.current
                Row(Modifier.fillMaxSize()) {
                    primary(Modifier.weight(1f).fillMaxHeight())
                    SplitHandle(Orientation.Horizontal, onDrag = { px ->
                        width = (width - with(density) { px.toDp().value }).coerceIn(TRAILING_MIN, TRAILING_MAX)
                    }, onReset = { width = TRAILING_IDEAL })
                    DesktopInspectorPanel(sessionId, Modifier.width(width.dp).fillMaxHeight())
                }
            }
        }
    }
}

private const val RATIO_MIN = 0.24f
private const val RATIO_MAX = 0.64f
private const val RATIO_DEFAULT = 0.42f
private const val TRAILING_MIN = 270f
private const val TRAILING_MAX = 480f
private const val TRAILING_IDEAL = 330f

/** The selected conversation, with the window toolbar; in Split View a click focuses it and it wears the accent edge. */
@Composable
private fun PrimaryPane(sessionId: String, openSession: (String) -> Unit, modifier: Modifier) {
    val nav = LocalDesktopShell.current.navigation
    val focused = nav.isSplitActive && nav.focusedPane == SplitPane.Primary
    DesktopChatView(
        sessionId = sessionId, primary = true, openSession = openSession,
        modifier = modifier.onAnyPress { nav.focusPane(SplitPane.Primary) }
            .then(if (focused) Modifier.border(1.5.dp, Leash.colors.accent.copy(alpha = 0.45f)) else Modifier),
        toolbar = { actions -> ChatToolbar(sessionId, actions) },
    )
}

/** Title and folder in the window toolbar, then More, Split View and the panel toggle (ios MacChatHost toolbar). */
@Composable
private fun ChatToolbar(sessionId: String, actions: ChatPaneActions) {
    val shell = LocalDesktopShell.current
    val nav = shell.navigation
    val model = shell.model
    val state by model.state.collectAsState()
    val store = remember(sessionId) { model.store(sessionId) }
    val title = store.title ?: state.sessions.firstOrNull { it.id == sessionId }?.displayTitle ?: stringResource(Res.string.chatd_conversation)
    val agent = store.agent
    val subtitle = state.folderShown(store).orEmpty().let { if (state.agents.size > 1) state.agentLabel(agent) + " · " + it else it }
    val bottom = nav.effectiveInspectorPlacement == InspectorPlacement.Bottom
    DesktopToolbarItems(title, subtitle.ifEmpty { null }) {
        MoreMenu(state, store, actions)
        ToolbarIconButton(
            if (bottom) Icons.Outlined.HorizontalSplit else Icons.Outlined.VerticalSplit,
            stringResource(if (bottom) Res.string.chatd_split_help_bottom else Res.string.chatd_split_help_trailing, "Ctrl+Shift+\\"),
            tint = if (nav.isSplitActive) Leash.colors.accent else Leash.colors.textSecondary,
        ) { nav.openSplitView() }
        ToolbarIconButton(
            if (bottom) Icons.Outlined.CallToAction else Icons.AutoMirrored.Outlined.ViewSidebar,
            stringResource(if (nav.showInspector) Res.string.chatd_inspector_close else Res.string.chatd_inspector_open),
            tint = if (nav.showInspector) Leash.colors.accent else Leash.colors.textSecondary,
        ) { nav.showInspector = !nav.showInspector }
    }
}

@Composable
private fun MoreMenu(state: AppState, store: ChatStore, actions: ChatPaneActions) {
    val nav = LocalDesktopShell.current.navigation
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    var open by remember { mutableStateOf(false) }
    val cwd = store.cwd
    val copied = stringResource(Res.string.chatd_path_copied)
    val ready = state.isReady(store.agent) && state.isConnected
    // the folder is on this PC only when the bridge is (and the agent is not in a container)
    val local = cwd != null && AttachmentMapper.isLocalBridge(hostContext(state, store.agent)) && !AttachmentMapper.isContainerizedCC(hostContext(state, store.agent))
    Box {
        ToolbarIconButton(LeashIcons.more, stringResource(Res.string.chatd_more)) { open = true }
        LeashMenu(open, { open = false }) {
            LeashMenuItem(stringResource(Res.string.chatd_new_here), { open = false; actions.startNewHere() }, icon = LeashIcons.newFile, enabled = cwd != null && ready && !actions.startingNew)
            if (actions.forkSupported) LeashMenuItem(stringResource(Res.string.chatd_fork), { open = false; actions.fork() }, icon = LeashIcons.subagent, enabled = actions.canFork)
            LeashMenuItem(stringResource(Res.string.chatd_shell_toggle), { open = false; actions.runShell() }, icon = LeashIcons.terminal, enabled = ready)
            LeashMenuDivider()
            LeashMenuItem(stringResource(Res.string.chatd_browse_files), { open = false; nav.browseFiles() }, icon = LeashIcons.folder, enabled = cwd != null)
            if (cwd != null) LeashMenuItem(stringResource(Res.string.chatd_copy_folder_path), {
                open = false
                scope.launch { clipboard.setClipEntry(plainTextClipEntry("path", cwd)); DesktopToasts.show(copied, LeashIcons.copy) }
            }, icon = LeashIcons.copy)
            if (local) LeashMenuItem(stringResource(Res.string.chatd_show_folder_in_explorer), {
                open = false
                scope.launch { DesktopOpener.openFile(File(cwd!!)) }
            }, icon = LeashIcons.openExternal)
        }
    }
}

/** The bar between the conversation and the panel: drag to resize, double-click to reset. */
@Composable
private fun SplitHandle(orientation: Orientation, onDrag: (Float) -> Unit, onReset: () -> Unit) {
    val vertical = orientation == Orientation.Vertical
    val cursor = PointerIcon(Cursor(if (vertical) Cursor.N_RESIZE_CURSOR else Cursor.E_RESIZE_CURSOR))
    val thickness: Dp = 7.dp
    Box(
        (if (vertical) Modifier.fillMaxWidth().height(thickness) else Modifier.fillMaxHeight().width(thickness))
            .pointerHoverIcon(cursor)
            .draggable(rememberDraggableState { onDrag(it) }, orientation)
            .pointerInput(Unit) { detectTapGestures(onDoubleTap = { onReset() }) },
        contentAlignment = Alignment.Center,
    ) {
        Box((if (vertical) Modifier.fillMaxWidth().height(1.dp) else Modifier.fillMaxHeight().width(1.dp)).background(Desk.colors.hairline))
    }
}
