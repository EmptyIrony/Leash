package dev.leash.personal.desktop.projects

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Archive
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.archiveProject
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.resetProjectCoordinator
import dev.leash.personal.core.restoreProject
import dev.leash.personal.core.resumeProject
import dev.leash.personal.core.folderShown
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.DesktopChatView
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_archive
import dev.leash.personal.desktop.res.proj_archive_ask
import dev.leash.personal.desktop.res.proj_archive_detail
import dev.leash.personal.desktop.res.proj_archived_section
import dev.leash.personal.desktop.res.proj_coordinator_retry
import dev.leash.personal.desktop.res.proj_coordinator_starting
import dev.leash.personal.desktop.res.proj_empty_body
import dev.leash.personal.desktop.res.proj_empty_title
import dev.leash.personal.desktop.res.proj_fresh_ask
import dev.leash.personal.desktop.res.proj_fresh_confirm
import dev.leash.personal.desktop.res.proj_fresh_coordinator
import dev.leash.personal.desktop.res.proj_fresh_detail
import dev.leash.personal.desktop.res.proj_home_subtitle
import dev.leash.personal.desktop.res.proj_home_title
import dev.leash.personal.desktop.res.proj_new
import dev.leash.personal.desktop.res.proj_restore
import dev.leash.personal.desktop.res.proj_resume
import dev.leash.personal.desktop.res.proj_settings
import dev.leash.personal.desktop.res.proj_status_waiting
import dev.leash.personal.desktop.res.proj_tasks_count
import dev.leash.personal.desktop.team.TeamConfirmDialog
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskButton
import dev.leash.personal.desktop.ui.DeskButtonStyle
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSplitHandle
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.DesktopToolbarItems
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

/** Words for what went wrong. A call that was cut off because the user went to another page is no error. */
private inline fun <T> Result<T>.onProblem(show: (String) -> Unit): Result<T> =
    onFailure { if (it !is CancellationException) show(desktopErrorText(it)) }

/** Top-level Projects (大管家) router: shows Projects Home or one Project Workspace. */
@Composable
fun DesktopProjectsView() {
    val shell = LocalDesktopShell.current
    val nav = shell.navigation
    val state by shell.model.state.collectAsState()
    val board = state.projectsBoard
    val projectId = DesktopNavigation.projectId(nav.selection)
    val selected = remember(board, projectId) { board?.projects?.firstOrNull { it.id == projectId } }

    var editingProject by remember { mutableStateOf<Project?>(null) }

    val drafts = projectId?.let { shell.projectDrafts(it) }
    val reportId = drafts?.openReportId
    val gone = board != null && selected == null
    LaunchedEffect(drafts, gone) { if (gone) drafts?.openReportId = null }

    Box(Modifier.fillMaxSize()) {
        if (selected != null && drafts != null && reportId != null) {
            // in the workspace's place: nothing under the page is drawn meanwhile
            DesktopProjectReportPage(selected, reportId, drafts)
        } else if (selected != null) {
            ProjectWorkspace(selected, onOpenSettings = { editingProject = selected })
        } else {
            ProjectsHome(onNew = { nav.showNewProject = true })
        }

        DesktopNewProjectSheet(
            visible = nav.showNewProject,
            onCreated = { id -> nav.showNewProject = false; nav.openProject(id) },
            onDismiss = { nav.showNewProject = false },
        )
        DesktopProjectSettingsSheet(project = editingProject, onDismiss = { editingProject = null })
    }
}

@Composable
private fun ProjectsHome(onNew: () -> Unit) {
    val shell = LocalDesktopShell.current
    val nav = shell.navigation
    val state by shell.model.state.collectAsState()
    val scope = rememberCoroutineScope()
    val board = state.projectsBoard
    val c = Leash.colors

    DesktopToolbarItems(stringResource(Res.string.proj_home_title), null) {
        ToolbarIconButton(Icons.Outlined.Add, stringResource(Res.string.proj_new), onClick = onNew)
    }

    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 28.dp, vertical = 22.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item(key = "header") {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(stringResource(Res.string.proj_home_title), style = DeskType.of(22f, FontWeight.SemiBold), color = c.textPrimary)
                    Text(stringResource(Res.string.proj_home_subtitle), style = DeskType.of(13f), color = c.textSecondary)
                }
                LeashButton(stringResource(Res.string.proj_new), onNew, style = ButtonStyle.Prominent, size = ButtonSize.Regular, enabled = state.agentReady)
            }
        }

        val projects = board?.projects.orEmpty()
        if (projects.isEmpty()) {
            item(key = "empty") {
                Column(
                    Modifier
                        .fillMaxWidth()
                        .padding(top = 24.dp)
                        .clip(RoundedCornerShape(12.dp))
                        .background(c.bgRaised)
                        .border(1.dp, c.hairline, RoundedCornerShape(12.dp))
                        .padding(24.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(stringResource(Res.string.proj_empty_title), style = DeskType.of(15f, FontWeight.SemiBold), color = c.textPrimary)
                    Text(stringResource(Res.string.proj_empty_body), style = DeskType.of(13f), color = c.textSecondary)
                }
            }
        } else {
            items(projects, key = { it.id }) { p ->
                val ws = p.workspace
                val peerOnline = ws == null || state.workspacePeers.any { it.peerId == ws.peerId && it.online }
                val totalTasks = p.counts.working + p.counts.waiting + p.counts.review + p.counts.done
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(12.dp))
                        .background(c.bgRaised)
                        .border(1.dp, c.hairline, RoundedCornerShape(12.dp))
                        .clickable { nav.openProject(p.id) }
                        .padding(14.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    ProjectTintBadge(p.tint, p.name, size = 34.dp)
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(p.name, style = DeskType.of(14.5f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            if (ws != null) {
                                Row(
                                    Modifier
                                        .background(c.bgSunken, LeashShapes.capsule)
                                        .padding(horizontal = 7.dp, vertical = 2.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                                ) {
                                    Box(Modifier.size(6.dp).background(if (peerOnline) c.success else c.attention, CircleShape))
                                    Icon(Icons.Outlined.Computer, null, Modifier.size(11.dp), tint = c.textSecondary)
                                    Text(ws.peerName ?: ws.peerId, style = DeskType.of(11f, FontWeight.Medium), color = c.textSecondary)
                                }
                            }
                        }
                        Text(
                            p.coordinator.step.ifBlank { state.folderShown(p.cwd, p.agent, ws) },
                            style = DeskType.of(12f),
                            color = c.textSecondary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                        Text(
                            "${state.agentLabel(p.agent)} · ${pluralStringResource(Res.plurals.proj_tasks_count, totalTasks.toInt(), totalTasks)}",
                            style = DeskType.of(11.5f),
                            color = c.textTertiary,
                        )
                        val waiting = p.counts.waiting + if (p.coordinator.pending > 0) 1 else 0
                        if (waiting > 0) {
                            Text(
                                "${stringResource(Res.string.proj_status_waiting)} $waiting",
                                style = DeskType.of(11f, FontWeight.SemiBold),
                                color = c.attention,
                            )
                        }
                    }
                }
            }
        }

        val archived = board?.archived.orEmpty()
        if (archived.isNotEmpty()) {
            item(key = "archived-header") {
                Text(
                    stringResource(Res.string.proj_archived_section),
                    style = DeskType.of(12f, FontWeight.SemiBold),
                    color = c.textTertiary,
                    modifier = Modifier.padding(top = 8.dp),
                )
            }
            items(archived, key = { "arch:${it.id}" }) { a ->
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(c.bgSunken)
                        .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    ProjectTintBadge(a.tint, a.name, size = 24.dp)
                    Text(a.name, style = DeskType.of(13f, FontWeight.Medium), color = c.textSecondary, modifier = Modifier.weight(1f))
                    Text(pluralStringResource(Res.plurals.proj_tasks_count, a.tasks.toInt(), a.tasks), style = DeskType.of(11.5f), color = c.textTertiary)
                    DeskButton(
                        stringResource(Res.string.proj_restore),
                        {
                            scope.launch {
                                runCatching { shell.model.restoreProject(a.id) }
                                    .onProblem { DesktopToasts.show(it, LeashIcons.warning, ToastTint.Danger) }
                            }
                        },
                        style = DeskButtonStyle.Plain,
                    )
                }
            }
        }
    }
}

@Composable
private fun ProjectWorkspace(project: Project, onOpenSettings: () -> Unit) {
    val shell = LocalDesktopShell.current
    val nav = shell.navigation
    val state by shell.model.state.collectAsState()
    val scope = rememberCoroutineScope()
    val c = Leash.colors

    var actionError by remember(project.id) { mutableStateOf<String?>(null) }
    var askArchive by remember(project.id) { mutableStateOf(false) }
    var askFresh by remember(project.id) { mutableStateOf(false) }
    val drafts = shell.projectDrafts(project.id)

    fun act(block: suspend () -> Unit) {
        actionError = null
        scope.launch { runCatching { block() }.onProblem { actionError = it } }
    }

    val ws = project.workspace
    val peerTag = ws?.let { " · ${it.peerName ?: it.peerId}" }.orEmpty()
    val totalTasks = project.counts.working + project.counts.waiting + project.counts.review + project.counts.done
    val subtitle = "${state.agentLabel(project.agent)} · ${pluralStringResource(Res.plurals.proj_tasks_count, totalTasks.toInt(), totalTasks)}$peerTag"

    DesktopToolbarItems(project.name, subtitle) {
        if (project.wakes.held) {
            DeskButton(
                stringResource(Res.string.proj_resume),
                { act { shell.model.resumeProject(project.id) } },
                style = DeskButtonStyle.Secondary,
            )
        }
        ToolbarIconButton(Icons.Outlined.Refresh, stringResource(Res.string.proj_fresh_coordinator)) { askFresh = true }
        ToolbarIconButton(Icons.Outlined.Tune, stringResource(Res.string.proj_settings), onClick = onOpenSettings)
        ToolbarIconButton(Icons.Outlined.Archive, stringResource(Res.string.proj_archive)) { askArchive = true }
    }

    val reduced = dev.leash.personal.ui.design.LocalReduceMotion.current
    val density = LocalDensity.current.density
    val threads = remember(scope) { DesktopProjectThreads(scope) }
    var dragStart by remember(project.id) { mutableStateOf<Float?>(null) }
    var dragDeltaDp by remember(project.id) { mutableFloatStateOf(0f) }
    var dragPaneWidth by remember(project.id) { mutableStateOf<Float?>(null) }
    val isDraggingDivider = dragStart != null || dragPaneWidth != null

    LaunchedEffect(project, drafts.tab, drafts.openTaskId, reduced, isDraggingDivider) {
        threads.updateWorkspaceContext(
            project = project,
            tab = drafts.tab,
            openTaskId = drafts.openTaskId,
            reduceMotion = reduced,
            isDraggingDivider = isDraggingDivider,
        )
    }

    DisposableEffect(shell.model, threads) {
        val prevBoard = shell.model.onLiveBoardTasksAdded
        val prevEvents = shell.model.onLiveProjectEvents
        shell.model.onLiveBoardTasksAdded = { pid, ids, p ->
            prevBoard?.invoke(pid, ids, p)
            threads.onLiveBoardTasks(pid, ids, p)
        }
        shell.model.onLiveProjectEvents = { sid, mid, evs ->
            prevEvents?.invoke(sid, mid, evs)
            threads.onLiveReturn(sid, mid, evs)
        }
        onDispose {
            shell.model.onLiveBoardTasksAdded = prevBoard
            shell.model.onLiveProjectEvents = prevEvents
            threads.interrupt()
        }
    }

    CompositionLocalProvider(LocalProjectThreads provides threads) {
        BoxWithConstraints(
            Modifier
                .fillMaxSize()
                .onGloballyPositioned { coords ->
                    threads.updateStageMetrics(
                        originInRootPx = coords.positionInRoot(),
                        widthPx = coords.size.width.toFloat(),
                        heightPx = coords.size.height.toFloat(),
                        density = density,
                    )
                },
        ) {
            val availableWidth = maxWidth.value
            val resolvedWidth = ProjectPaneLayout.resolvedPaneWidth(shell.projectPaneWidth, availableWidth)
            val paneWidth = (dragPaneWidth ?: resolvedWidth).dp
            Row(Modifier.fillMaxSize()) {
                // Left: Coordinator live chat
                Box(Modifier.weight(1f).fillMaxHeight()) {
                    val sid = project.coordinator.sessionId
                    if (sid != null) {
                        ProjectFileLinks(drafts, remember(sid) { shell.model.store(sid) }.agent, sid) {
                            DesktopChatView(
                                sessionId = sid,
                                primary = false,
                                openSession = { nav.openConversation(it) },
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    } else {
                        Column(
                            Modifier.fillMaxSize().padding(32.dp),
                            verticalArrangement = Arrangement.Center,
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            val err = project.coordinator.error?.text
                            if (err != null) {
                                Text(err, style = DeskType.of(13f), color = c.danger)
                                Spacer(Modifier.height(12.dp))
                                DeskButton(
                                    stringResource(Res.string.proj_coordinator_retry),
                                    { act { shell.model.resumeProject(project.id) } },
                                    style = DeskButtonStyle.Secondary,
                                )
                            } else {
                                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp, color = c.accent)
                                Spacer(Modifier.height(10.dp))
                                Text(stringResource(Res.string.proj_coordinator_starting), style = DeskType.of(13f), color = c.textSecondary)
                            }
                        }
                    }
                }

                DesktopSplitHandle(
                    orientation = Orientation.Horizontal,
                    thickness = 8.dp,
                    trailingBackground = Desk.colors.sunkenBg,
                    onDragStart = {
                        dragStart = resolvedWidth
                        dragDeltaDp = 0f
                        threads.setDraggingDivider(true)
                    },
                    onDrag = { px ->
                        if (availableWidth <= 0f) return@DesktopSplitHandle
                        val base = dragStart ?: resolvedWidth
                        if (dragStart == null) {
                            dragStart = base
                            dragDeltaDp = 0f
                            threads.setDraggingDivider(true)
                        }
                        dragDeltaDp += px / density
                        val next = ProjectPaneLayout.draggedPaneWidth(base, dragDeltaDp, availableWidth)
                        if (dragPaneWidth != next) dragPaneWidth = next
                    },
                    onDragEnd = {
                        dragPaneWidth?.let { shell.saveProjectPaneWidth(it) }
                        dragStart = null
                        dragDeltaDp = 0f
                        dragPaneWidth = null
                        threads.setDraggingDivider(false)
                    },
                    onReset = {
                        dragStart = null
                        dragDeltaDp = 0f
                        dragPaneWidth = null
                        threads.setDraggingDivider(false)
                        threads.interrupt()
                        shell.resetProjectPaneWidth()
                    },
                )

                // Right: Mac-style Tasks / Notes / Reports pane
                DesktopProjectPane(
                    project = project,
                    drafts = drafts,
                    actionError = actionError,
                    onError = { actionError = it },
                    modifier = Modifier.width(paneWidth),
                )
            }
            // Click-through Variant A flight canvas (zero redraws & zero composition when idle)
            DesktopProjectThreadCanvas(threads = threads)
        }
    }

    // Last, so that they lie over the page.
    ProjectFileSheet(drafts)
    ProjectHandoffSheet(project, drafts)
    TeamConfirmDialog(
        visible = askFresh,
        title = stringResource(Res.string.proj_fresh_ask),
        message = stringResource(Res.string.proj_fresh_detail),
        confirm = stringResource(Res.string.proj_fresh_confirm),
        destructive = false,
        onConfirm = { act { shell.model.resetProjectCoordinator(project.id) } },
        onDismiss = { askFresh = false },
    )
    TeamConfirmDialog(
        visible = askArchive,
        title = stringResource(Res.string.proj_archive_ask, project.name),
        message = stringResource(Res.string.proj_archive_detail),
        confirm = stringResource(Res.string.proj_archive),
        destructive = true,
        onConfirm = {
            act {
                shell.model.archiveProject(project.id)
                nav.openProjects()
            }
        },
        onDismiss = { askArchive = false },
    )
}
