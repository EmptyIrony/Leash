package dev.leash.personal.desktop.app

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.outlined.ViewSidebar
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.DesktopOpener
import dev.leash.personal.desktop.chat.DesktopChatHost
import dev.leash.personal.desktop.overlays.DesktopQuickSwitcher
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_back_esc
import dev.leash.personal.desktop.res.shell_back_help
import dev.leash.personal.desktop.res.shell_forward_help
import dev.leash.personal.desktop.res.shell_toggle_sidebar_help
import dev.leash.personal.desktop.projects.DesktopProjectsView
import dev.leash.personal.desktop.sidebar.DesktopSidebar
import dev.leash.personal.desktop.team.DesktopTeamView
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DesktopSplitHandle
import dev.leash.personal.desktop.ui.DesktopToastOverlay
import dev.leash.personal.desktop.ui.DesktopToolbarRow
import dev.leash.personal.desktop.ui.LocalTextScale
import dev.leash.personal.desktop.ui.LocalToolbarHost
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.desktop.usage.DesktopDailyReceiptSheet
import dev.leash.personal.desktop.usage.DesktopQuotaSheet
import dev.leash.personal.desktop.usage.DesktopUsageWorkspace
import dev.leash.personal.desktop.welcome.DesktopIgnitionOverlay
import dev.leash.personal.desktop.welcome.DesktopNewSessionSheet
import dev.leash.personal.desktop.welcome.DesktopParallelRaceSheet
import dev.leash.personal.desktop.welcome.DesktopWelcomeView
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.MotionCurve
import dev.leash.personal.ui.files.LocalOpenImage
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.jetbrains.compose.resources.stringResource

/** Played once per run of the app, like the Mac's static flag. */
private var didPlayColdIgnition = false

/**
 * The main window's content (ios MacRootView): the sidebar beside the workspace (Welcome / Chat / Team / Usage), the toolbar
 * with Back / Forward, the sheets, and over everything the quick switcher (Ctrl+K), toasts and the cold-boot ignition. No
 * window here, so screenshots render it as it is.
 */
@Composable
fun DesktopRoot(shell: DesktopShell) {
    val model = shell.model
    val nav = shell.navigation
    val state by model.state.collectAsState()
    val density = LocalDensity.current
    val scope = shell.scope
    var showIgnition by remember { mutableStateOf(false) }
    val titleBar = LocalTitleBar.current
    SideEffect { titleBar?.onDragAreaPressed = { nav.showQuickSwitcher = false } }

    CompositionLocalProvider(
        LocalDesktopShell provides shell,
        LocalAppModel provides model,
        LocalTextScale provides shell.textScale,
        LocalToolbarHost provides shell.toolbar,
        LocalOpenFile provides { path -> nav.inspectFile(path) },
        LocalOpenImage provides { name, data -> scope.launch { openImage(name, data) } },
    ) {
        Box(
            Modifier.fillMaxSize().background(Desk.colors.canvas).onSizeChanged {
                with(density) {
                    val w = it.width.toDp().value
                    val h = it.height.toDp().value
                    if (kotlin.math.abs(nav.windowWidth - w) >= 1f || kotlin.math.abs(nav.windowHeight - h) >= 1f) {
                        nav.windowWidth = w
                        nav.windowHeight = h
                    }
                }
            },
        ) {
            Row(Modifier.fillMaxSize()) {
                if (!shell.sidebarHidden) {
                    Box(Modifier.width(shell.sidebarWidth.dp).fillMaxHeight().background(Desk.colors.sunkenBg)) {
                        DesktopSidebar(onOpenSwitcher = { nav.showQuickSwitcher = true })
                    }
                    SidebarResizeHandle(shell)
                }
                if (nav.selection == null) {
                    // the home's aura runs up under the toolbar (the Mac's toolbar is transparent over it)
                    Box(Modifier.weight(1f).fillMaxHeight()) {
                        Detail(shell)
                        DetailToolbar(shell)
                    }
                } else {
                    Column(Modifier.weight(1f).fillMaxHeight()) {
                        DetailToolbar(shell)
                        Box(Modifier.weight(1f).fillMaxWidth()) { Detail(shell) }
                    }
                }
            }

            DesktopNewSessionSheet(
                visible = nav.showNew,
                onCreated = { id -> nav.showNew = false; nav.openConversation(id) },
                onDismiss = { nav.showNew = false },
            )
            DesktopQuotaSheet(visible = nav.showQuota, onDismiss = { nav.showQuota = false })
            DesktopDailyReceiptSheet(visible = nav.showDailyReceipt, onDismiss = { nav.showDailyReceipt = false })
            DesktopParallelRaceSheet(
                visible = nav.showParallelRace,
                initialPrompt = nav.parallelRacePrompt,
                initialWorkspace = nav.parallelRaceWorkspace,
                onAdopt = { id -> nav.showParallelRace = false; nav.select(id) },
                onDismiss = { nav.showParallelRace = false },
            )

            val reduced = LocalReduceMotion.current
            AnimatedVisibility(
                nav.showQuickSwitcher,
                enter = fadeIn(MotionCurve.Quick.spec(reduced)) + scaleIn(MotionCurve.Quick.spec(reduced), initialScale = 0.97f),
                exit = fadeOut(MotionCurve.Quick.spec(reduced)) + scaleOut(MotionCurve.Quick.spec(reduced), targetScale = 0.97f),
            ) {
                DesktopQuickSwitcher(onClose = { nav.showQuickSwitcher = false }, onOpenQuota = { nav.showQuota = true })
            }
            DesktopToastOverlay()
            // over the sheets' scrim: they belong to the window, not to what is under a sheet
            if (titleBar != null) WindowButtons(titleBar, Modifier.align(Alignment.TopEnd))
            if (showIgnition) {
                androidx.compose.runtime.key(nav.ignitionReplayTick) {
                    DesktopIgnitionOverlay(agents = state.agents, onFinish = { showIgnition = false })
                }
            }
        }
    }

    // the cold boot plays once settings are read (the setting may turn it off)
    LaunchedEffect(state.settingsLoaded) {
        if (state.settingsLoaded && shell.coldIgnition && !didPlayColdIgnition) {
            didPlayColdIgnition = true
            if (state.ignitionEnabled) showIgnition = true
        }
    }
    LaunchedEffect(state.sessions) {
        shell.unsent.sessionsChanged()
        nav.sessionsChanged(state.sessions.mapTo(HashSet()) { it.id })
    }
    LaunchedEffect(state.teamBoard) { shell.unsent.teamBoardChanged() }
    LaunchedEffect(state.projectsBoard) { state.projectsBoard?.let(shell::forgetLostAttachments) }
    LaunchedEffect(nav.ignitionReplayTick) { if (nav.ignitionReplayTick > 0) showIgnition = true }
    // a trailing inspector in a narrow window takes the sidebar's room; a bottom deck sits with it
    LaunchedEffect(nav.showInspector) {
        if (nav.showInspector && nav.effectiveInspectorPlacement == InspectorPlacement.Trailing && nav.windowWidth < 1080f && !shell.sidebarHidden) {
            shell.autoHideSidebar()
        }
    }
    // a notification click or a leash:// link: that project, Team thread, or conversation, with the window back
    LaunchedEffect(state.openRequest) {
        val request = state.openRequest ?: return@LaunchedEffect
        shell.showWindow()
        val stays = request.projectId != null || request.threadId != null || shell.awaitOwner(request.sessionId)
        model.openHandled(request)
        if (!stays) return@LaunchedEffect
        nav.consumeOpenRequest(
            sessionId = request.sessionId,
            threadId = request.threadId,
            projectId = request.projectId,
            taskId = request.taskId,
            projectsBoard = model.state.value.projectsBoard,
            openTask = { pid, tid -> shell.projectDrafts(pid).openTask(tid) },
        )
    }
}

@Composable
private fun Detail(shell: DesktopShell) {
    val nav = shell.navigation
    val sel = nav.selection
    when {
        DesktopNavigation.isTeamArea(sel) -> DesktopTeamView()
        DesktopNavigation.isProjectsArea(sel) -> DesktopProjectsView()
        DesktopNavigation.isUsage(sel) -> DesktopUsageWorkspace()
        // one chat host across the selection: a switch hands it the next conversation
        sel != null -> DesktopChatHost(sessionId = sel, openSession = { nav.select(it) })
        else -> DesktopWelcomeView(onOpenSwitcher = { nav.showQuickSwitcher = true }, onOpenQuota = { nav.showQuota = true }, topInset = TOOLBAR_HEIGHT)
    }
}

/** The toolbar row above the workspace: the sidebar button when it is hidden, Back / Forward, the detail's title and buttons. */
@Composable
private fun DetailToolbar(shell: DesktopShell) {
    val nav = shell.navigation
    // the page's actions keep a little distance from the window's buttons
    val end = LocalTitleBar.current.buttonsWidth.let { if (it > 0.dp) it + 6.dp else 10.dp }
    DesktopToolbarRow(shell.toolbar.spec, Modifier.fillMaxWidth().height(TOOLBAR_HEIGHT).titleBarArea().padding(start = 10.dp, end = end)) {
        if (shell.sidebarHidden) {
            ToolbarIconButton(Icons.AutoMirrored.Outlined.ViewSidebar, stringResource(Res.string.shell_toggle_sidebar_help)) { shell.run(ShellCommand.ToggleSidebar) }
        }
        val inReport = shell.openReport != null
        if ((shell.canGoBack || nav.canGoForward) && nav.selectedThreadId == null) {
            ToolbarIconButton(
                Icons.AutoMirrored.Rounded.KeyboardArrowLeft,
                stringResource(if (inReport) Res.string.proj_back_esc else Res.string.shell_back_help), enabled = shell.canGoBack,
            ) { shell.goBack() }
            ToolbarIconButton(Icons.AutoMirrored.Rounded.KeyboardArrowRight, stringResource(Res.string.shell_forward_help), enabled = nav.canGoForward) { nav.goForward() }
        }
    }
}

/** The sidebar's trailing edge: drag to resize (204…300 dp), remembered when the drag ends. */
@Composable
private fun RowScope.SidebarResizeHandle(shell: DesktopShell) {
    val density = LocalDensity.current
    DesktopSplitHandle(
        orientation = Orientation.Horizontal,
        onDrag = { px -> shell.sidebarWidth += with(density) { px.toDp().value } },
        thickness = 5.dp,
        lineAlignment = Alignment.CenterStart,
        onDragEnd = { shell.saveSidebarWidth() },
    )
}

/** A photo from a message, handed to the system's image viewer through a temp file. */
private suspend fun openImage(name: String, data: ByteArray) {
    val file = withContext(Dispatchers.IO) {
        val dir = File(System.getProperty("java.io.tmpdir"), "leash-images").apply { mkdirs() }
        val safe = name.substringAfterLast('/').substringAfterLast('\\').ifBlank { "image.png" }
        File(dir, safe).apply { writeBytes(data) }
    }
    DesktopOpener.openFile(file)
}

val TOOLBAR_HEIGHT = 46.dp
