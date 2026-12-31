package dev.leash.personal.desktop.projects

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AccountTree
import androidx.compose.material.icons.outlined.Add
import androidx.compose.material.icons.outlined.Archive
import androidx.compose.material.icons.outlined.Computer
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.archiveProject
import dev.leash.personal.core.loadProjectContext
import dev.leash.personal.core.loadProjectReport
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWorktreeAction
import dev.leash.personal.core.protocol.ProjectWorktreeState
import dev.leash.personal.core.replyProjectTask
import dev.leash.personal.core.resetProjectCoordinator
import dev.leash.personal.core.restoreProject
import dev.leash.personal.core.resumeProject
import dev.leash.personal.core.saveProjectContext
import dev.leash.personal.core.setProjectTaskStatus
import dev.leash.personal.core.stopProjectTask
import dev.leash.personal.core.worktreeProjectTask
import dev.leash.personal.core.folderShown
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.DesktopChatView
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_archive
import dev.leash.personal.desktop.res.proj_archive_ask
import dev.leash.personal.desktop.res.proj_archive_detail
import dev.leash.personal.desktop.res.proj_archived_section
import dev.leash.personal.desktop.res.proj_close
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
import dev.leash.personal.desktop.res.proj_notes_conflict
import dev.leash.personal.desktop.res.proj_notes_empty
import dev.leash.personal.desktop.res.proj_notes_keep_mine
import dev.leash.personal.desktop.res.proj_notes_save
import dev.leash.personal.desktop.res.proj_notes_saved
import dev.leash.personal.desktop.res.proj_notes_take_theirs
import dev.leash.personal.desktop.res.proj_reports_empty
import dev.leash.personal.desktop.res.proj_restore
import dev.leash.personal.desktop.res.proj_resume
import dev.leash.personal.desktop.res.proj_settings
import dev.leash.personal.desktop.res.proj_status_done
import dev.leash.personal.desktop.res.proj_status_review
import dev.leash.personal.desktop.res.proj_status_waiting
import dev.leash.personal.desktop.res.proj_status_working
import dev.leash.personal.desktop.res.proj_tab_notes
import dev.leash.personal.desktop.res.proj_tab_reports
import dev.leash.personal.desktop.res.proj_tab_tasks
import dev.leash.personal.desktop.res.proj_task_done
import dev.leash.personal.desktop.res.proj_task_open_chat
import dev.leash.personal.desktop.res.proj_task_reopen
import dev.leash.personal.desktop.res.proj_task_reply_hint
import dev.leash.personal.desktop.res.proj_task_send
import dev.leash.personal.desktop.res.proj_task_stop
import dev.leash.personal.desktop.res.proj_tasks_count
import dev.leash.personal.desktop.res.proj_tasks_empty
import dev.leash.personal.desktop.res.proj_wakes_held
import dev.leash.personal.desktop.res.proj_wt_dirty
import dev.leash.personal.desktop.res.proj_wt_force_remove
import dev.leash.personal.desktop.res.proj_wt_merge
import dev.leash.personal.desktop.res.proj_wt_merged
import dev.leash.personal.desktop.res.proj_wt_remove
import dev.leash.personal.desktop.res.proj_wt_removed
import dev.leash.personal.desktop.settings.FormField
import dev.leash.personal.desktop.team.TeamConfirmDialog
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.DesktopToolbarItems
import dev.leash.personal.desktop.ui.SheetBanner
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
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
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

private enum class ProjectSideTab { Tasks, Notes, Reports }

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

    Box(Modifier.fillMaxSize()) {
        if (selected != null) {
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
                            "${state.agentLabel(p.agent)} · ${stringResource(Res.string.proj_tasks_count, totalTasks)}",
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
                    Text(stringResource(Res.string.proj_tasks_count, a.tasks), style = DeskType.of(11.5f), color = c.textTertiary)
                    LeashButton(
                        stringResource(Res.string.proj_restore),
                        {
                            scope.launch {
                                runCatching { shell.model.restoreProject(a.id) }
                                    .onProblem { DesktopToasts.show(it, LeashIcons.warning, ToastTint.Danger) }
                            }
                        },
                        style = ButtonStyle.Plain,
                        size = ButtonSize.Small,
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

    var tab by remember(project.id) { mutableStateOf(ProjectSideTab.Tasks) }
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
    val subtitle = "${state.agentLabel(project.agent)} · ${stringResource(Res.string.proj_tasks_count, totalTasks)}$peerTag"

    DesktopToolbarItems(project.name, subtitle) {
        if (project.wakes.held) {
            LeashButton(
                stringResource(Res.string.proj_resume),
                { act { shell.model.resumeProject(project.id) } },
                style = ButtonStyle.Tinted,
                size = ButtonSize.Small,
            )
        }
        ToolbarIconButton(Icons.Outlined.Refresh, stringResource(Res.string.proj_fresh_coordinator)) { askFresh = true }
        ToolbarIconButton(Icons.Outlined.Tune, stringResource(Res.string.proj_settings), onClick = onOpenSettings)
        ToolbarIconButton(Icons.Outlined.Archive, stringResource(Res.string.proj_archive)) { askArchive = true }
    }

    Row(Modifier.fillMaxSize()) {
        // Left: Coordinator live chat
        Box(Modifier.weight(1f).fillMaxHeight()) {
            val sid = project.coordinator.sessionId
            if (sid != null) {
                DesktopChatView(
                    sessionId = sid,
                    primary = false,
                    openSession = { nav.openConversation(it) },
                    modifier = Modifier.fillMaxSize(),
                )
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
                        LeashButton(
                            stringResource(Res.string.proj_coordinator_retry),
                            { act { shell.model.resumeProject(project.id) } },
                            style = ButtonStyle.Tinted,
                            size = ButtonSize.Regular,
                        )
                    } else {
                        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp, color = c.accent)
                        Spacer(Modifier.height(10.dp))
                        Text(stringResource(Res.string.proj_coordinator_starting), style = DeskType.of(13f), color = c.textSecondary)
                    }
                }
            }
        }

        Box(Modifier.width(1.dp).fillMaxHeight().background(Desk.colors.hairline))

        // Right: Tasks / Notes / Reports pane
        Column(Modifier.width(360.dp).fillMaxHeight().background(Desk.colors.sunkenBg)) {
            actionError?.let { err ->
                Box(Modifier.padding(10.dp)) { SheetBanner(err, Icons.Outlined.ErrorOutline, c.danger) }
            }
            if (project.wakes.held) {
                Row(
                    Modifier.fillMaxWidth().background(c.attention.copy(alpha = 0.12f)).padding(horizontal = 12.dp, vertical = 7.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(stringResource(Res.string.proj_wakes_held), style = DeskType.of(11.5f, FontWeight.Medium), color = c.attention, modifier = Modifier.weight(1f))
                    LeashButton(
                        stringResource(Res.string.proj_resume),
                        { act { shell.model.resumeProject(project.id) } },
                        style = ButtonStyle.Plain,
                        size = ButtonSize.Small,
                    )
                }
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                SideTabPill(stringResource(Res.string.proj_tab_tasks), tab == ProjectSideTab.Tasks, Modifier.weight(1f)) { tab = ProjectSideTab.Tasks }
                SideTabPill(stringResource(Res.string.proj_tab_notes), tab == ProjectSideTab.Notes, Modifier.weight(1f)) { tab = ProjectSideTab.Notes }
                SideTabPill(stringResource(Res.string.proj_tab_reports), tab == ProjectSideTab.Reports, Modifier.weight(1f)) { tab = ProjectSideTab.Reports }
            }
            Box(Modifier.fillMaxWidth().height(1.dp).background(Desk.colors.hairline))

            when (tab) {
                ProjectSideTab.Tasks -> TasksPane(project, drafts, onError = { actionError = it })
                ProjectSideTab.Notes -> NotesPane(project, drafts, onError = { actionError = it })
                ProjectSideTab.Reports -> ReportsPane(project, onError = { actionError = it })
            }
        }
    }

    // Last, so that they lie over the page.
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

@Composable
private fun SideTabPill(label: String, selected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val c = Leash.colors
    Box(
        modifier
            .clip(RoundedCornerShape(7.dp))
            .background(if (selected) c.accent.copy(alpha = 0.14f) else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(vertical = 6.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            style = DeskType.of(12f, if (selected) FontWeight.SemiBold else FontWeight.Medium),
            color = if (selected) c.accent else c.textSecondary,
        )
    }
}

@Composable
private fun TasksPane(project: Project, drafts: ProjectDrafts, onError: (String?) -> Unit) {
    val shell = LocalDesktopShell.current
    val nav = shell.navigation
    val state by shell.model.state.collectAsState()
    val scope = rememberCoroutineScope()
    val c = Leash.colors

    if (project.tasks.isEmpty()) {
        Box(Modifier.fillMaxSize().padding(20.dp), contentAlignment = Alignment.Center) {
            Text(stringResource(Res.string.proj_tasks_empty), style = DeskType.of(12.5f), color = c.textTertiary)
        }
        return
    }

    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        items(project.tasks, key = { it.id }) { task ->
            TaskCard(
                projectId = project.id,
                task = task,
                agentLabel = state.agentLabel(task.agent),
                reply = drafts.replies[task.id].orEmpty(),
                onReplyChange = { drafts.replies[task.id] = it },
                sending = task.id in drafts.sending,
                onSend = { text ->
                    onError(null)
                    drafts.sending += task.id
                    // Not this pane's scope: the reply goes out, and its field is cleared, also when the user moves on.
                    shell.scope.launch {
                        runCatching { shell.model.replyProjectTask(project.id, task.id, text) }
                            .onSuccess { if (drafts.replies[task.id]?.trim() == text) drafts.replies.remove(task.id) }
                            .onProblem(onError)
                        drafts.sending -= task.id
                    }
                },
                onOpenChat = { task.sessionId?.let { nav.openConversation(it) } },
                onAction = { block ->
                    onError(null)
                    scope.launch { runCatching { block() }.onProblem(onError) }
                },
            )
        }
    }
}

@Composable
private fun TaskCard(
    projectId: String,
    task: ProjectTask,
    agentLabel: String,
    reply: String,
    onReplyChange: (String) -> Unit,
    sending: Boolean,
    onSend: (String) -> Unit,
    onOpenChat: () -> Unit,
    onAction: (suspend () -> Unit) -> Unit,
) {
    val shell = LocalDesktopShell.current
    val c = Leash.colors
    var askForceRemove by remember(task.id) { mutableStateOf(false) }

    val (statusLabel, statusColor) = when (task.status) {
        ProjectTaskStatus.Working -> stringResource(Res.string.proj_status_working) to c.accent
        ProjectTaskStatus.WaitingOnYou -> stringResource(Res.string.proj_status_waiting) to c.attention
        ProjectTaskStatus.ReadyForReview -> stringResource(Res.string.proj_status_review) to c.success
        ProjectTaskStatus.Done -> stringResource(Res.string.proj_status_done) to c.textTertiary
    }

    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(c.bgRaised)
            .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
            .padding(10.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(task.title, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Text(
                statusLabel,
                style = DeskType.of(10.5f, FontWeight.SemiBold),
                color = statusColor,
                modifier = Modifier.background(statusColor.copy(alpha = 0.14f), LeashShapes.capsule).padding(horizontal = 7.dp, vertical = 2.dp),
            )
        }
        Text(
            "$agentLabel · ${task.step.ifBlank { task.summary.orEmpty() }}".trimEnd(' ', '·'),
            style = DeskType.of(11.5f),
            color = c.textSecondary,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        val waitDetail = task.wait?.detail
        if (waitDetail != null) {
            Text(waitDetail, style = DeskType.of(11.5f), color = c.attention, maxLines = 3, overflow = TextOverflow.Ellipsis)
        }
        val wt = task.worktree
        if (wt != null) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Icon(Icons.Outlined.AccountTree, null, Modifier.size(12.dp), tint = c.textTertiary)
                val wtState = when (wt.state) {
                    ProjectWorktreeState.Active -> buildString {
                        append(wt.branch)
                        if (wt.ahead > 0) append(" · +${wt.ahead}")
                        if (wt.dirty) append(" · ").append(stringResource(Res.string.proj_wt_dirty))
                    }
                    ProjectWorktreeState.Merged -> "${wt.branch} · ${stringResource(Res.string.proj_wt_merged)}"
                    ProjectWorktreeState.Removed -> "${wt.branch} · ${stringResource(Res.string.proj_wt_removed)}"
                }
                Text(wtState, style = DeskType.of(11f, mono = true), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            if (task.sessionId != null) {
                LeashButton(stringResource(Res.string.proj_task_open_chat), onOpenChat, style = ButtonStyle.Tinted, size = ButtonSize.Small)
            }
            if (task.running) {
                LeashButton(stringResource(Res.string.proj_task_stop), { onAction { shell.model.stopProjectTask(projectId, task.id) } }, style = ButtonStyle.Plain, size = ButtonSize.Small)
            } else if (task.status != ProjectTaskStatus.Done) {
                LeashButton(stringResource(Res.string.proj_task_done), { onAction { shell.model.setProjectTaskStatus(projectId, task.id, ProjectTaskStatus.Done) } }, style = ButtonStyle.Plain, size = ButtonSize.Small)
            } else {
                LeashButton(stringResource(Res.string.proj_task_reopen), { onAction { shell.model.setProjectTaskStatus(projectId, task.id, ProjectTaskStatus.ReadyForReview) } }, style = ButtonStyle.Plain, size = ButtonSize.Small)
            }
        }
        if (wt != null && wt.state == ProjectWorktreeState.Active && !task.running) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                LeashButton(
                    stringResource(Res.string.proj_wt_merge),
                    { onAction { shell.model.worktreeProjectTask(projectId, task.id, ProjectWorktreeAction.Merge) } },
                    style = ButtonStyle.Tinted,
                    size = ButtonSize.Small,
                )
                if (!askForceRemove) {
                    LeashButton(
                        stringResource(Res.string.proj_wt_remove),
                        {
                            onAction {
                                runCatching { shell.model.worktreeProjectTask(projectId, task.id, ProjectWorktreeAction.Remove) }
                                    .onFailure { err ->
                                        if ((err as? BridgeError)?.problem?.kind == CallFailure.WorktreeUnmerged) askForceRemove = true
                                        throw err
                                    }
                            }
                        },
                        style = ButtonStyle.Plain,
                        size = ButtonSize.Small,
                    )
                } else {
                    LeashButton(
                        stringResource(Res.string.proj_wt_force_remove),
                        {
                            askForceRemove = false
                            onAction { shell.model.worktreeProjectTask(projectId, task.id, ProjectWorktreeAction.Remove, force = true) }
                        },
                        style = ButtonStyle.Destructive,
                        size = ButtonSize.Small,
                    )
                }
            }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(Modifier.weight(1f)) {
                FormField(reply, onReplyChange, stringResource(Res.string.proj_task_reply_hint))
            }
            LeashButton(
                stringResource(Res.string.proj_task_send),
                { onSend(reply.trim()) },
                style = ButtonStyle.Plain,
                size = ButtonSize.Small,
                enabled = reply.isNotBlank() && !sending,
            )
        }
    }
}

@Composable
private fun NotesPane(project: Project, drafts: ProjectDrafts, onError: (String?) -> Unit) {
    val shell = LocalDesktopShell.current
    val c = Leash.colors
    val savedToast = stringResource(Res.string.proj_notes_saved)
    val draft = drafts.notes

    LaunchedEffect(project.id, project.context.revision) {
        runCatching { shell.model.loadProjectContext(project.id) }
            .onSuccess { res ->
                // While a save is under way this may be the user's own text coming back: its answer goes first.
                snapshotFlow { drafts.savingNotes }.first { !it }
                drafts.notes = drafts.notes.arrived(res)
            }
            .onProblem(onError)
    }

    fun save() {
        val sent = drafts.notes.text
        val from = drafts.notes.loaded ?: return
        drafts.savingNotes = true
        onError(null)
        // Not this pane's scope: a save that began is finished also when the user moves on.
        shell.scope.launch {
            runCatching { shell.model.saveProjectContext(project.id, sent, from.info.revision) }
                .onSuccess { res ->
                    drafts.notes = drafts.notes.saved(sent, res)
                    DesktopToasts.show(savedToast)
                }
                .onProblem(onError)
            drafts.savingNotes = false
        }
    }

    Column(Modifier.fillMaxSize().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (draft.newer != null) {
            SheetBanner(stringResource(Res.string.proj_notes_conflict), Icons.Outlined.ErrorOutline, c.attention)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.End)) {
                LeashButton(stringResource(Res.string.proj_notes_take_theirs), { drafts.notes = drafts.notes.takeNewer() }, style = ButtonStyle.Plain, size = ButtonSize.Small)
                LeashButton(stringResource(Res.string.proj_notes_keep_mine), { drafts.notes = drafts.notes.keepMine() }, style = ButtonStyle.Tinted, size = ButtonSize.Small)
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth()) {
            FormField(draft.text, { drafts.notes = drafts.notes.copy(text = it) }, stringResource(Res.string.proj_notes_empty), singleLine = false, minLines = 12, maxLines = 28)
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
            LeashButton(
                stringResource(Res.string.proj_notes_save),
                ::save,
                style = ButtonStyle.Prominent,
                size = ButtonSize.Small,
                enabled = !drafts.savingNotes && draft.canSave,
            )
        }
    }
}

@Composable
private fun ReportsPane(project: Project, onError: (String?) -> Unit) {
    val shell = LocalDesktopShell.current
    val scope = rememberCoroutineScope()
    val c = Leash.colors
    var openReport by remember { mutableStateOf<ProjectReport?>(null) }

    if (project.reports.isEmpty()) {
        Box(Modifier.fillMaxSize().padding(20.dp), contentAlignment = Alignment.Center) {
            Text(stringResource(Res.string.proj_reports_empty), style = DeskType.of(12.5f), color = c.textTertiary)
        }
    } else {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(project.reports, key = { it.id }) { head ->
                Column(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(c.bgRaised)
                        .border(1.dp, c.hairline, RoundedCornerShape(10.dp))
                        .clickable {
                            scope.launch {
                                runCatching { shell.model.loadProjectReport(project.id, head.id) }
                                    .onSuccess { openReport = it }
                                    .onProblem(onError)
                            }
                        }
                        .padding(10.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    Text(head.title, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary)
                    Text(head.headline, style = DeskType.of(12f), color = c.textSecondary, maxLines = 3, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }

    val r = openReport
    DesktopSheet(visible = r != null, onDismiss = { openReport = null }, maxWidth = 600.dp) {
        if (r == null) return@DesktopSheet
        SheetHeader(r.head.title, close = { openReport = null }, subtitle = r.head.headline)
        Column(
            Modifier
                .fillMaxWidth()
                .heightIn(max = 460.dp)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(r.body, style = DeskType.of(13f), color = c.textPrimary)
        }
        SheetFooter(leading = {}) {
            LeashButton(stringResource(Res.string.proj_close), { openReport = null }, style = ButtonStyle.Prominent, size = ButtonSize.Regular)
        }
    }
}
