package dev.leash.personal.desktop.chat

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.chatd_link_copied
import dev.leash.personal.desktop.res.chatd_link_copy
import dev.leash.personal.desktop.res.chatd_link_copy_path
import dev.leash.personal.desktop.res.chatd_link_open
import dev.leash.personal.desktop.res.chatd_link_open_file
import dev.leash.personal.desktop.res.chatd_link_show_in_explorer
import dev.leash.personal.desktop.res.chatd_path_copied
import dev.leash.personal.desktop.res.insp_open_with
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.ui.chat.AttachmentMapper
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.SheetPresenter
import dev.leash.personal.ui.design.plainTextClipEntry
import dev.leash.personal.ui.markdown.LinkMenu
import dev.leash.personal.ui.markdown.LinkTarget
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString
import org.jetbrains.compose.resources.stringResource

/**
 * A sheet over the whole window from anywhere in the tree (a transcript row, a tray): [DesktopSheet] in a popup that covers
 * the window, so it is not clipped to the composable that opened it. Esc and a click outside call [onDismiss].
 */
@Composable
fun DesktopWindowSheet(onDismiss: () -> Unit, maxWidth: Dp = 640.dp, content: @Composable ColumnScope.() -> Unit) {
    Popup(popupPositionProvider = WindowOrigin, onDismissRequest = null, properties = PopupProperties(focusable = true)) {
        Box(Modifier.fillMaxSize()) {
            DesktopSheet(visible = true, onDismiss = onDismiss, maxWidth = maxWidth, content = content)
        }
    }
}

private object WindowOrigin : PopupPositionProvider {
    override fun calculatePosition(anchorBounds: IntRect, windowSize: IntSize, layoutDirection: LayoutDirection, popupContentSize: IntSize) = IntOffset.Zero
}

/** The shared UI's sheets (Select Text, a request's diff, …) as the Mac's centred window sheets instead of bottom sheets. */
object DesktopSheetPresenter : SheetPresenter {
    @Composable
    override fun Present(
        onDismiss: () -> Unit,
        title: String?,
        doneLabel: String?,
        onDone: (() -> Unit)?,
        leadingAction: (@Composable () -> Unit)?,
        content: @Composable ColumnScope.() -> Unit,
    ) {
        DesktopWindowSheet(onDismiss, maxWidth = 720.dp) {
            SheetHeader(title.orEmpty(), close = onDismiss, accessory = { leadingAction?.invoke() })
            Column(Modifier.weight(1f, fill = false).padding(bottom = if (onDone == null) 12.dp else 0.dp)) { content() }
            if (onDone != null) SheetFooter { LeashButton(doneLabel.orEmpty(), onDone, style = ButtonStyle.Prominent, size = ButtonSize.Small) }
        }
    }
}

/**
 * The right-click menu on a link in an answer (ios MacLinkMenu): Open and Copy Link for a web link; for a file, the viewer,
 * Copy Path and, when the file is on this PC, Show in File Explorer (and its default app, in a desktop folder here).
 */
class DesktopLinkMenu(private val sessionId: () -> String?, private val agent: () -> String) : LinkMenu {
    @Composable
    override fun Menu(target: LinkTarget, offset: DpOffset, onDismiss: () -> Unit) {
        val shell = LocalDesktopShell.current
        val scope = rememberCoroutineScope()
        val clipboard = LocalClipboard.current
        val openFile = LocalOpenFile.current
        var here by remember(target) { mutableStateOf<FileHere?>(null) }
        // the menu waits for the look at the disk: an entry that came later would move the others under the pointer
        var looked by remember(target) { mutableStateOf(target.filePath == null) }
        LaunchedEffect(target) {
            here = target.filePath?.let { findFileHere(shell, it, agent(), sessionId()) }
            looked = true
        }
        if (!looked) return
        fun copy(text: String, toast: org.jetbrains.compose.resources.StringResource) {
            onDismiss()
            scope.launch {
                clipboard.setClipEntry(plainTextClipEntry("link", text))
                DesktopToasts.show(getString(toast), LeashIcons.copy)
            }
        }
        Box(Modifier.offset(offset.x, offset.y)) {
            LeashMenu(true, onDismiss) {
                val url = target.url
                val path = target.filePath
                if (url != null) {
                    LeashMenuItem(stringResource(Res.string.chatd_link_open), { onDismiss(); scope.launch { DesktopOpener.openUrl(url) } }, icon = LeashIcons.openExternal)
                    LeashMenuItem(stringResource(Res.string.chatd_link_copy), { copy(url, Res.string.chatd_link_copied) }, icon = LeashIcons.copy)
                } else if (path != null) {
                    here?.let { h ->
                        LeashMenuItem(stringResource(Res.string.chatd_link_show_in_explorer), { onDismiss(); shell.scope.launch { DesktopOpener.showInExplorer(h.file) } }, icon = LeashIcons.folder)
                        if (h.opensFromMenu) LeashMenuItem(stringResource(Res.string.insp_open_with), { onDismiss(); shell.scope.launch { DesktopOpener.openFile(h.file) } }, icon = LeashIcons.openExternal)
                        LeashMenuDivider()
                    }
                    if (here?.onlyInExplorer != true) LeashMenuItem(stringResource(Res.string.chatd_link_open_file), { onDismiss(); openFile(path) }, icon = LeashIcons.file)
                    LeashMenuItem(stringResource(Res.string.chatd_link_copy_path), { copy(path, Res.string.chatd_path_copied) }, icon = LeashIcons.copy)
                }
            }
        }
    }
}

/** This PC as the attachment mapper sees it, beside what the bridge reported for [agent]. */
fun hostContext(state: dev.leash.personal.core.AppState, agent: String) = AttachmentMapper.HostContext(
    localHome = System.getProperty("user.home").orEmpty(),
    localHostname = localHostname,
    localPlatform = localPlatform,
    bridgeHome = state.bridgeHome,
    bridgeHostname = state.bridgeHostname,
    bridgePlatform = state.bridgePlatform,
    agentId = agent,
    agentHome = state.agent(agent)?.home,
)

/**
 * Whether [state]'s bridge runs natively on this computer for [agent]: then this computer's local workspace peer
 * duplicates the bridge and is omitted from the location switcher. Containerized Claude Code (known `/config` home)
 * cannot see the whole computer, so the choice stays for it.
 */
internal fun isBridgeThisComputer(state: dev.leash.personal.core.AppState, agent: String): Boolean {
    val ctx = hostContext(state, agent)
    return AttachmentMapper.isSameComputerBridge(ctx) && !AttachmentMapper.isKnownContainerizedCC(ctx)
}

/** The bridge's name for this OS ("win32" on Windows), so a bridge here compares equal. */
val localPlatform: String = System.getProperty("os.name").orEmpty().lowercase().let {
    when {
        it.startsWith("windows") -> "win32"
        it.startsWith("mac") -> "darwin"
        else -> "linux"
    }
}

internal val localHostname: String? by lazy {
    System.getenv("COMPUTERNAME")?.takeIf { it.isNotBlank() } ?: runCatching { java.net.InetAddress.getLocalHost().hostName }.getOrNull()
}

/** Calls [onPress] on any press inside, before the content handles it and without taking it (ios MacPaneFocusDetector). */
fun Modifier.onAnyPress(onPress: () -> Unit): Modifier = pointerInput(Unit) {
    awaitPointerEventScope {
        while (true) {
            val ev = awaitPointerEvent(PointerEventPass.Initial)
            if (ev.type == PointerEventType.Press) onPress()
        }
    }
}
