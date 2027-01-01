package dev.leash.personal.core

import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextResult
import dev.leash.personal.core.protocol.ProjectContextSetParams
import dev.leash.personal.core.protocol.ProjectCreateParams
import dev.leash.personal.core.protocol.ProjectIdParams
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectReportParams
import dev.leash.personal.core.protocol.ProjectResult
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskDetail
import dev.leash.personal.core.protocol.ProjectTaskHandoffParams
import dev.leash.personal.core.protocol.ProjectTaskParams
import dev.leash.personal.core.protocol.ProjectTaskReplyParams
import dev.leash.personal.core.protocol.ProjectTaskResult
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTaskStatusParams
import dev.leash.personal.core.protocol.ProjectTaskWorktreeParams
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectUpdateParams
import dev.leash.personal.core.protocol.ProjectWorktreeAction
import dev.leash.personal.core.protocol.ProjectsResult
import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.core.protocol.decodeResult
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.core.team.teamAttachments
import dev.leash.personal.core.team.teamImages
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/**
 * Projects (Coordinator / 大管家) bridge RPCs on [AppModel].
 * Every mutating call is followed by a `{op: "projects"}` push from the bridge; we also refresh when needed.
 */
suspend fun AppModel.refreshProjects() {
    if (!state.value.isConnected || state.value.projectsBoard == null) return
    val r = runCatching { link.call("projects/list", JsonObject(emptyMap()), 30_000) }.getOrNull() ?: return
    val board = runCatching { decodeResult<ProjectsResult>(r, "projects/list result").board }.getOrNull() ?: return
    val prev = state.value.projectsBoard
    if (board != prev) {
        val before = projectSessionIds(prev)
        set { copy(projectsBoard = board) }
        if (projectSessionIds(board) != before) scope.launch { refreshSessions() }
    }
}

suspend fun AppModel.createProject(
    name: String,
    agent: String,
    cwd: String? = null,
    workspace: SessionWorkspaceRef? = null,
    tint: ProjectTint? = null,
    context: String? = null,
    goal: String? = null,
): Project {
    val params = ProjectCreateParams(
        name = name.trim(),
        agent = agent,
        cwd = cwd?.trim()?.takeIf { it.isNotEmpty() },
        workspace = workspace,
        tint = tint,
        context = context?.trim()?.takeIf { it.isNotEmpty() },
        goal = goal?.trim()?.takeIf { it.isNotEmpty() },
    )
    val r = link.call("projects/create", params.toProtocolJson(), 120_000)
    val made = decodeResult<ProjectResult>(r, "projects/create result").project
    if (state.value.projectsBoard?.projects?.none { it.id == made.id } == true) refreshProjects()
    return made
}

suspend fun AppModel.updateProject(
    projectId: String,
    name: String? = null,
    tint: ProjectTint? = null,
    cwd: String? = null,
    workspace: SessionWorkspaceRef? = null,
    wakes: Boolean? = null,
): Project {
    val params = ProjectUpdateParams(
        projectId = projectId,
        name = name?.trim()?.takeIf { it.isNotEmpty() },
        tint = tint,
        cwd = cwd?.trim()?.takeIf { it.isNotEmpty() },
        workspace = workspace,
        wakes = wakes,
    )
    val r = link.call("projects/update", params.toProtocolJson(), 60_000)
    return decodeResult<ProjectResult>(r, "projects/update result").project
}

suspend fun AppModel.archiveProject(projectId: String) {
    link.call("projects/archive", ProjectIdParams(projectId).toProtocolJson(), 60_000)
}

suspend fun AppModel.restoreProject(projectId: String) {
    link.call("projects/restore", ProjectIdParams(projectId).toProtocolJson(), 60_000)
    refreshProjects()
}

suspend fun AppModel.resumeProject(projectId: String) {
    link.call("projects/resume", ProjectIdParams(projectId).toProtocolJson(), 60_000)
}

suspend fun AppModel.resetProjectCoordinator(projectId: String) {
    link.call("projects/coordinatorReset", ProjectIdParams(projectId).toProtocolJson(), 120_000)
}

suspend fun AppModel.loadProjectContext(projectId: String): ProjectContextResult {
    val r = link.call("projects/context", ProjectIdParams(projectId).toProtocolJson(), 60_000)
    return decodeResult(r, "projects/context result")
}

suspend fun AppModel.saveProjectContext(projectId: String, markdown: String, revision: Long): ProjectContextResult {
    val r = link.call("projects/contextSet", ProjectContextSetParams(projectId, markdown, revision).toProtocolJson(), 60_000)
    return decodeResult(r, "projects/contextSet result")
}

suspend fun AppModel.loadProjectTask(projectId: String, taskId: String): ProjectTaskDetail {
    val r = link.call("projects/task", ProjectTaskParams(projectId, taskId).toProtocolJson(), 60_000)
    return decodeResult(r, "projects/task result")
}

/** The user to a task: text, [pictures] (JPEG) and the resource links of files that are where its agent works ([upload]). */
suspend fun AppModel.replyProjectTask(
    projectId: String,
    taskId: String,
    text: String,
    pictures: List<ByteArray> = emptyList(),
    attachments: List<JsonElement> = emptyList(),
) {
    val trimmed = text.trim()
    if (trimmed.isEmpty() && pictures.isEmpty() && attachments.isEmpty()) return
    val params = ProjectTaskReplyParams(projectId, taskId, trimmed.ifEmpty { null }, teamImages(pictures), teamAttachments(attachments))
    link.call("projects/taskReply", params.toProtocolJson(), 120_000)
}

suspend fun AppModel.stopProjectTask(projectId: String, taskId: String) {
    link.call("projects/taskStop", ProjectTaskParams(projectId, taskId).toProtocolJson(), 60_000)
}

suspend fun AppModel.setProjectTaskStatus(projectId: String, taskId: String, status: ProjectTaskStatus) {
    link.call("projects/taskStatus", ProjectTaskStatusParams(projectId, taskId, status).toProtocolJson(), 60_000)
}

/**
 * Gives a task to the agent [to]; the one that has it writes a note first. [folder]: where [to] works, once the bridge has asked
 * for it (`CallFailure.NeedsFolder`: it is on another computer).
 */
suspend fun AppModel.handOffProjectTask(projectId: String, taskId: String, to: String, question: String = "", folder: String? = null) {
    val params = ProjectTaskHandoffParams(projectId, taskId, to, question.trim().ifEmpty { null }, folder?.trim()?.ifEmpty { null })
    link.call("projects/taskHandoff", params.toProtocolJson(), 60_000)
}

suspend fun AppModel.worktreeProjectTask(
    projectId: String,
    taskId: String,
    action: ProjectWorktreeAction,
    force: Boolean = false,
): ProjectTask {
    val r = link.call(
        "projects/taskWorktree",
        ProjectTaskWorktreeParams(projectId, taskId, action, if (force) true else null).toProtocolJson(),
        120_000,
    )
    return decodeResult<ProjectTaskResult>(r, "projects/taskWorktree result").task
}

suspend fun AppModel.loadProjectReport(projectId: String, reportId: String): ProjectReport {
    val r = link.call("projects/report", ProjectReportParams(projectId, reportId).toProtocolJson(), 60_000)
    return decodeResult(r, "projects/report result")
}
