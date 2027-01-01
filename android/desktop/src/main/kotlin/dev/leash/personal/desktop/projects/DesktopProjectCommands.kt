package dev.leash.personal.desktop.projects

import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Reply
import androidx.compose.material.icons.outlined.AccountTree
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Forum
import androidx.compose.material.icons.outlined.Replay
import androidx.compose.material.icons.outlined.StopCircle
import androidx.compose.material.icons.outlined.SwapHoriz
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.Clock
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.array
import dev.leash.personal.core.get
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWorktreeAction
import dev.leash.personal.core.replyProjectTask
import dev.leash.personal.core.resumeProject
import dev.leash.personal.core.setProjectTaskStatus
import dev.leash.personal.core.stopProjectTask
import dev.leash.personal.core.string
import dev.leash.personal.core.worktreeProjectTask
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_copied
import dev.leash.personal.desktop.res.proj_copy_branch
import dev.leash.personal.desktop.res.proj_hand_to_other
import dev.leash.personal.desktop.res.proj_mark_done
import dev.leash.personal.desktop.res.proj_merged_into
import dev.leash.personal.desktop.res.proj_open_conversation
import dev.leash.personal.desktop.res.proj_remove_worktree_menu
import dev.leash.personal.desktop.res.proj_reopen
import dev.leash.personal.desktop.res.proj_reply
import dev.leash.personal.desktop.res.proj_stop_task
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.projects.hasOpenWorktree
import dev.leash.personal.ui.projects.isLocked
import dev.leash.personal.ui.projects.replyKey
import java.awt.Toolkit
import java.awt.datatransfer.StringSelection
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString
import org.jetbrains.compose.resources.stringResource

/**
 * What can be done with a task now, and doing it: one place for its row, its wait card, its detail page and its
 * context menu (ios `ProjectTaskCommands.swift`).
 */
internal class DesktopProjectTaskCommands(
    private val shell: DesktopShell,
    private val drafts: ProjectDrafts,
    val project: Project,
    val task: ProjectTask,
    private val stale: Boolean,
) {
    val isBusy: Boolean get() = task.id in drafts.busy
    val isLocked: Boolean get() = task.isLocked
    private val isOpen: Boolean get() = !isLocked && !stale

    val canReply: Boolean get() = isOpen
    val canStop: Boolean get() = isOpen && task.running
    val canFinish: Boolean get() = isOpen && !task.running && task.status != ProjectTaskStatus.Done
    val canReopen: Boolean get() = isOpen && task.status == ProjectTaskStatus.Done
    val canHandOff: Boolean get() = isOpen && task.status != ProjectTaskStatus.Done
    val canChangeWorktree: Boolean get() = isOpen && !task.running && task.hasOpenWorktree
    val branch: String? get() = task.worktree?.branch

    private fun perform(key: String, block: suspend () -> Unit, onSuccess: suspend () -> Unit = {}) {
        drafts.cardErrors.remove(key)
        drafts.busy = drafts.busy + key
        shell.scope.launch {
            try {
                block()
                onSuccess()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                drafts.cardErrors[key] = desktopErrorText(e)
            } finally {
                drafts.busy = drafts.busy - key
            }
        }
    }

    fun finish() {
        val taskId = task.id
        val title = task.title
        perform(
            key = taskId,
            block = { shell.model.setProjectTaskStatus(project.id, taskId, ProjectTaskStatus.Done) },
            onSuccess = {
                val offer = UndoDoneOffer(UUID.randomUUID().toString(), taskId, title)
                drafts.undoDone = offer
                shell.scope.launch {
                    delay(6_000L)
                    if (drafts.undoDone?.id == offer.id) drafts.undoDone = null
                }
            },
        )
    }

    fun reopen() {
        perform(task.id, block = { shell.model.setProjectTaskStatus(project.id, task.id, ProjectTaskStatus.ReadyForReview) })
    }

    fun stop() {
        perform(task.id, block = { shell.model.stopProjectTask(project.id, task.id) })
    }

    fun restartAgent() {
        drafts.cardErrors.remove(task.id)
        shell.model.restartAgent(task.agent)
    }

    fun merge() {
        val base = task.worktree?.base ?: return
        perform(
            key = task.id,
            block = { shell.model.worktreeProjectTask(project.id, task.id, ProjectWorktreeAction.Merge) },
            onSuccess = {
                DesktopToasts.show(getString(Res.string.proj_merged_into, base), LeashIcons.doneFilled, ToastTint.Success)
            },
        )
    }

    fun askToRemoveWorktree() {
        drafts.removalAsk = WorktreeRemovalAsk(project.id, task.id, unmerged = false)
    }

    fun removeWorktree(force: Boolean) {
        val key = task.id
        drafts.cardErrors.remove(key)
        drafts.busy = drafts.busy + key
        shell.scope.launch {
            try {
                shell.model.worktreeProjectTask(project.id, task.id, ProjectWorktreeAction.Remove, force = force)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                if ((e as? BridgeError)?.problem?.kind == CallFailure.WorktreeUnmerged && !force) {
                    drafts.removalAsk = WorktreeRemovalAsk(project.id, task.id, unmerged = true)
                } else {
                    drafts.cardErrors[key] = desktopErrorText(e)
                }
            } finally {
                drafts.busy = drafts.busy - key
            }
        }
    }

    fun sendReply(rawText: String, onSent: () -> Unit = {}) {
        val text = rawText.trim()
        if (!canReply || text.isEmpty() || task.id in drafts.sending) return
        val key = task.replyKey
        drafts.cardErrors.remove(key)
        drafts.sending = drafts.sending + task.id
        val sentItem = SentProjectReply(UUID.randomUUID().toString(), text, Clock.now())
        // Clear draft immediately like Mac (`ProjectReplyState.take`) and restore if bridge refuses.
        if (drafts.replies[task.id]?.trim() == text) drafts.replies.remove(task.id)
        drafts.sentReplies[task.id] = drafts.sentReplies[task.id].orEmpty() + sentItem
        onSent()
        shell.scope.launch {
            try {
                shell.model.replyProjectTask(project.id, task.id, text)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                // Restore text in front of anything typed meanwhile (ios `giveBack`).
                drafts.sentReplies[task.id] = drafts.sentReplies[task.id].orEmpty().filterNot { it.id == sentItem.id }
                val typed = drafts.replies[task.id].orEmpty()
                drafts.replies[task.id] = if (typed.isNotBlank()) "$text\n$typed" else text
                drafts.cardErrors[key] = desktopErrorText(e)
            } finally {
                drafts.sending = drafts.sending - task.id
            }
        }
    }

    fun openConversation() {
        task.sessionId?.let { shell.navigation.openConversation(it) }
    }

    fun handOff() {
        if (canHandOff) drafts.handoff = ProjectHandoffDraft(task.id)
    }

    fun openTaskWithReply() {
        drafts.openTask(task.id, openReply = true)
    }

    fun copyBranch() {
        val b = branch ?: return
        copyTextWithToast(shell, b)
    }

    fun answerPermission(request: PendingRequest, allow: Boolean) {
        val options = request.params["options"].array.orEmpty()
        val kinds = if (allow) listOf("allow_once", "allow_always") else listOf("reject_once", "reject_always")
        val pick = kinds.firstNotNullOfOrNull { k -> options.firstOrNull { it["kind"].string == k } }
        shell.model.answerPermission(request, optionId = pick?.get("optionId").string, kind = pick?.get("kind").string ?: "")
    }
}

internal fun copyTextWithToast(shell: DesktopShell, text: String) {
    runCatching { Toolkit.getDefaultToolkit().systemClipboard.setContents(StringSelection(text), null) }
    shell.scope.launch {
        DesktopToasts.show(getString(Res.string.proj_copied), LeashIcons.copy, ToastTint.Success)
    }
}

internal fun resumeProjectWithDrafts(shell: DesktopShell, drafts: ProjectDrafts, projectId: String) {
    val key = "$projectId.resume"
    drafts.cardErrors.remove(key)
    drafts.busy = drafts.busy + key
    shell.scope.launch {
        try {
            shell.model.resumeProject(projectId)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            drafts.cardErrors[key] = desktopErrorText(e)
        } finally {
            drafts.busy = drafts.busy - key
        }
    }
}

/** A task's context menu (row right-click + detail dock More button, matching ios `ProjectTaskMenu`). */
@Composable
internal fun DesktopProjectTaskMenu(
    expanded: Boolean,
    onDismiss: () -> Unit,
    commands: DesktopProjectTaskCommands,
) {
    val c = Leash.colors
    val task = commands.task
    DropdownMenu(
        expanded = expanded,
        onDismissRequest = onDismiss,
        containerColor = c.panel,
    ) {
        if (task.sessionId != null) {
            DropdownMenuItem(
                text = { Text(stringResource(Res.string.proj_open_conversation), style = DeskType.trayBody) },
                leadingIcon = { Icon(Icons.Outlined.Forum, null, Modifier.size(16.dp)) },
                onClick = { onDismiss(); commands.openConversation() },
            )
        }
        DropdownMenuItem(
            text = { Text(stringResource(Res.string.proj_reply), style = DeskType.trayBody) },
            leadingIcon = { Icon(Icons.AutoMirrored.Outlined.Reply, null, Modifier.size(16.dp)) },
            enabled = commands.canReply,
            onClick = { onDismiss(); commands.openTaskWithReply() },
        )
        if (task.status != ProjectTaskStatus.Done) {
            DropdownMenuItem(
                text = { Text(stringResource(Res.string.proj_hand_to_other), style = DeskType.trayBody) },
                leadingIcon = { Icon(Icons.Outlined.SwapHoriz, null, Modifier.size(16.dp)) },
                enabled = commands.canHandOff,
                onClick = { onDismiss(); commands.handOff() },
            )
        }
        HorizontalDivider(color = c.hairline)
        if (task.running) {
            DropdownMenuItem(
                text = { Text(stringResource(Res.string.proj_stop_task), style = DeskType.trayBody, color = c.danger) },
                leadingIcon = { Icon(Icons.Outlined.StopCircle, null, Modifier.size(16.dp), tint = c.danger) },
                enabled = commands.canStop,
                onClick = { onDismiss(); commands.stop() },
            )
        }
        if (task.status == ProjectTaskStatus.Done) {
            DropdownMenuItem(
                text = { Text(stringResource(Res.string.proj_reopen), style = DeskType.trayBody) },
                leadingIcon = { Icon(Icons.Outlined.Replay, null, Modifier.size(16.dp)) },
                enabled = commands.canReopen,
                onClick = { onDismiss(); commands.reopen() },
            )
        } else if (!task.running) {
            DropdownMenuItem(
                text = { Text(stringResource(Res.string.proj_mark_done), style = DeskType.trayBody) },
                leadingIcon = { Icon(Icons.Outlined.CheckCircle, null, Modifier.size(16.dp)) },
                enabled = commands.canFinish,
                onClick = { onDismiss(); commands.finish() },
            )
        }
        if (commands.branch != null) {
            HorizontalDivider(color = c.hairline)
            DropdownMenuItem(
                text = { Text(stringResource(Res.string.proj_copy_branch), style = DeskType.trayBody) },
                leadingIcon = { Icon(Icons.Outlined.ContentCopy, null, Modifier.size(16.dp)) },
                onClick = { onDismiss(); commands.copyBranch() },
            )
            if (task.hasOpenWorktree) {
                DropdownMenuItem(
                    text = { Text(stringResource(Res.string.proj_remove_worktree_menu), style = DeskType.trayBody, color = c.danger) },
                    leadingIcon = { Icon(Icons.Outlined.DeleteOutline, null, Modifier.size(16.dp), tint = c.danger) },
                    enabled = commands.canChangeWorktree,
                    onClick = { onDismiss(); commands.askToRemoveWorktree() },
                )
            }
        }
    }
}
