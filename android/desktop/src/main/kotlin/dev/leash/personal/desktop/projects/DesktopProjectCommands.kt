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
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.array
import dev.leash.personal.core.get
import dev.leash.personal.core.j
import dev.leash.personal.core.platform.PlatformUuid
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
import dev.leash.personal.core.upload
import dev.leash.personal.core.worktreeProjectTask
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.chat.DeskAttachment
import dev.leash.personal.desktop.chat.DesktopAttachmentLoader
import dev.leash.personal.desktop.chat.hostContext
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
import dev.leash.personal.ui.chat.AttachmentMapper
import dev.leash.personal.ui.chat.AttachmentPolicy
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.projects.hasOpenWorktree
import dev.leash.personal.ui.projects.isLocked
import dev.leash.personal.ui.projects.replyKey
import java.awt.Image
import java.awt.Toolkit
import java.awt.datatransfer.StringSelection
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonElement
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

    /** Pictures are attached as such; an agent that takes none gets them as files (ios `takesImages`). */
    val takesPictures: Boolean get() = shell.model.state.value.let { it.agent(task.agent)?.imageInput ?: it.imageInput }
    val canAttach: Boolean get() = canReply && task.id !in drafts.sending

    /** Files from a drop, Ctrl+V or the file dialog, for the reply to this task, also when its page is left before they are read. */
    fun attachFiles(paths: List<File>) {
        if (paths.isEmpty()) return
        attach {
            val room = AttachmentPolicy.room(drafts.attachments(task.id).pictures.size, paths.size)
            val loaded = DesktopAttachmentLoader.load(paths, hostContext(shell.model.state.value, task.agent), takesPictures, room)
            ReplyAttachments(loaded.images.map(::ReplyPicture), loaded.files) to loaded.problem()
        }
    }

    /** A picture from the clipboard; false when there is no room for it. */
    fun attachPicture(image: Image): Boolean {
        if (!canAttach || drafts.attachments(task.id).pictures.size >= AttachmentPolicy.MAX_PHOTOS) return false
        attach {
            val jpeg = if (drafts.attachments(task.id).pictures.size < AttachmentPolicy.MAX_PHOTOS) DesktopAttachmentLoader.jpeg(image) else null
            ReplyAttachments(pictures = listOfNotNull(jpeg).map(::ReplyPicture)) to null
        }
        return true
    }

    private fun attach(read: suspend () -> Pair<ReplyAttachments, String?>) {
        if (!canAttach) return
        drafts.cardErrors.remove(task.replyKey)
        shell.scope.launch {
            drafts.reading.withLock {
                val (more, problem) = read()
                if (isGone) return@withLock
                if (!more.isEmpty) drafts.attach(task.id, more)
                if (problem != null) drafts.cardErrors[task.replyKey] = problem
            }
        }
    }

    private val isGone: Boolean get() = shell.model.state.value.projectsBoard?.lacks(project.id, task.id) == true

    /**
     * Files go to the agent's computer first; until they are there the field keeps everything. Then the words leave for the
     * record, and come back with what goes with them if the bridge refuses them (ios `ProjectReplyState.send`).
     */
    fun sendReply(rawText: String, attachments: ReplyAttachments = ReplyAttachments.None, onSent: () -> Unit = {}) {
        val text = rawText.trim()
        if (!canReply || (text.isEmpty() && attachments.isEmpty) || task.id in drafts.sending) return
        val key = task.replyKey
        drafts.cardErrors.remove(key)
        drafts.sending = drafts.sending + task.id
        // at once, so that words without files leave the field in the same moment
        shell.scope.launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                val (pictures, links) = outgoing(attachments)
                val sent = SentProjectReply(UUID.randomUUID().toString(), text, Clock.now(), attachments.count)
                drafts.take(task.id, sent, attachments)
                onSent()
                try {
                    shell.model.replyProjectTask(project.id, task.id, text, pictures, links)
                } catch (e: Exception) {
                    if (e !is CancellationException && !isGone) drafts.giveBack(task.id, sent, attachments)
                    throw e
                }
                drafts.forgetUploads(attachments)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                drafts.cardErrors[key] = desktopErrorText(e)
            } finally {
                drafts.sending = drafts.sending - task.id
            }
        }
    }

    /** What the bridge takes for [attachments]: pictures as they are, files as links to where the agent opens them. */
    private suspend fun outgoing(attachments: ReplyAttachments): Pair<List<ByteArray>, List<JsonElement>> {
        if (attachments.isEmpty) return emptyList<ByteArray>() to emptyList()
        val links = attachments.files.map { link(it) }
        if (takesPictures) return attachments.pictures.map { it.jpeg } to links
        val one = attachments.pictures.size == 1
        return emptyList<ByteArray>() to links + attachments.pictures.mapIndexed { i, p ->
            upload(p.id) { PendingFile(if (one) "image.png" else "image-" + (i + 1) + ".png", png(p.jpeg)) }
        }
    }

    private suspend fun link(file: DeskAttachment): JsonElement {
        if (file is DeskAttachment.Upload) return upload(file.id) { file.file }
        file as DeskAttachment.Linked
        // the task may have gone to an agent on another computer since the file was attached
        val ctx = hostContext(shell.model.state.value, task.agent)
        val mapped = AttachmentMapper.mapToAgentPath(file.mapped.localPath, file.mapped.isDirectoryHint, ctx)
        if (mapped != null) return j(AttachmentMapper.resourceLink(mapped, file.size, file.mime, ctx.bridgePlatform.orEmpty()))
        return upload(file.id) {
            val loaded = DesktopAttachmentLoader.load(listOf(File(file.mapped.localPath)), ctx, imageInput = false, photoRoom = 0)
            loaded.problem()?.let { throw IOException(it) }
            (loaded.files.single() as DeskAttachment.Upload).file
        }
    }

    private suspend fun upload(id: PlatformUuid, file: suspend () -> PendingFile): JsonElement =
        drafts.uploaded(id, task.agent)
            ?: shell.model.upload(file(), task.agent, task.sessionId).also { drafts.keepUpload(id, task.agent, it) }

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
