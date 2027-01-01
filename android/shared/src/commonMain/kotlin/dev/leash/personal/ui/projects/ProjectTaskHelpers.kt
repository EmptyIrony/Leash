package dev.leash.personal.ui.projects

import dev.leash.personal.core.DurationPart
import dev.leash.personal.core.DurationUnit
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.durationParts
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectWorktreeState
import dev.leash.personal.core.protocol.ProjectsBoard
import kotlin.math.floor
import kotlin.math.max

// Pure Projects model helpers, ported from ios/Leash/Core/Projects/ProjectTypes+Text.swift,
// ProjectsModel.swift, MacProjectTaskList.swift, MacProjectLayout.swift and ProjectTaskCard.swift.

val ProjectTask.needsYou: Boolean
    get() = status == ProjectTaskStatus.WaitingOnYou

val ProjectTask.hasOpenWorktree: Boolean
    get() = worktree?.state == ProjectWorktreeState.Active

val ProjectTask.isStarting: Boolean
    get() = status == ProjectTaskStatus.Working && sessionId == null && !running

/** Said nowhere else in the flat task list: the group's header has the plain status. */
val ProjectTask.isExceptional: Boolean
    get() = handoff != null || isStarting

/** Its agent is being started, or it is on its way to another one: nothing can be said to it yet. */
val ProjectTask.isLocked: Boolean
    get() = handoff != null || isStarting

/** Failures of a reply are kept apart from those of the task's other calls, so sending never holds up Stop. */
val ProjectTask.replyKey: String
    get() = "$id.reply"

/** The turn under way began then (ms since epoch), or null when idle. */
val ProjectTask.turnBeganMs: Long?
    get() = if (running) spans.lastOrNull()?.takeIf { it.end == null }?.start else null

/** Time its agents worked until [nowMs], with any turn under way. */
fun ProjectTask.activeSeconds(nowMs: Long): Double {
    val live = turnBeganMs?.let { max(0.0, (nowMs - it) / 1000.0) } ?: 0.0
    return stats.activeMs / 1000.0 + live
}

/**
 * The line under its title: why it waits, else its news, else what came of it.
 * [waitReasonTitle] is the localized title of `wait?.reason`, supplied by the UI when needed.
 */
fun ProjectTask.headline(waitReasonTitle: String? = null): String = when (status) {
    ProjectTaskStatus.WaitingOnYou -> wait?.detail?.takeIf { it.isNotEmpty() } ?: waitReasonTitle ?: step
    ProjectTaskStatus.ReadyForReview, ProjectTaskStatus.Done -> summary?.takeIf { it.isNotEmpty() } ?: step
    ProjectTaskStatus.Working -> step
}

val ProjectCounts.total: Long
    get() = working + waiting + review + done

val ProjectCounts.open: Long
    get() = total - done

/** Nothing works, waits or is left to check, and there was something. */
val ProjectCounts.isThrough: Boolean
    get() = working == 0L && waiting == 0L && review == 0L && done > 0L

fun ProjectCounts.countOf(status: ProjectTaskStatus): Long = when (status) {
    ProjectTaskStatus.Working -> working
    ProjectTaskStatus.WaitingOnYou -> waiting
    ProjectTaskStatus.ReadyForReview -> review
    ProjectTaskStatus.Done -> done
}

/** Its tasks as a board shows them: by status, the latest change first. */
fun Project.tasksByStatus(status: ProjectTaskStatus): List<ProjectTask> =
    tasks.filter { it.status == status }.sortedByDescending { it.statusAt }

val Project.allDone: Boolean
    get() = counts.total > 0L && counts.done == counts.total && coordinator.pending == 0L

/** The active project (and task, when it is a task's) a conversation belongs to right now (ios `ProjectsModel.owner(ofSession:)`). */
data class ProjectSessionOwner(val project: Project, val task: ProjectTask?)

/** The active project (and task) [sessionId] currently belongs to, or null for earlier, archived, or ordinary conversations. */
fun ProjectsBoard.ownerOfSession(sessionId: String): ProjectSessionOwner? {
    for (p in projects) {
        if (p.coordinator.sessionId == sessionId) return ProjectSessionOwner(p, null)
        p.tasks.firstOrNull { it.sessionId == sessionId }?.let { return ProjectSessionOwner(p, it) }
    }
    return null
}

/** One thing in a project that waits on the user: a task, or the coordinator itself ([task] == null). */
data class ProjectWaitingItem(
    val project: Project,
    val task: ProjectTask?,
    val request: PendingRequest?,
    val sinceMs: Long,
) {
    val id: String = "${project.id}.${task?.id ?: "coordinator"}"
}

/** The request a task waits for, when its agent asked for one. */
fun pendingRequestForTask(
    task: ProjectTask,
    pending: Map<String, PendingRequest>,
    pendingFor: (String) -> List<PendingRequest>,
): PendingRequest? {
    if (task.status != ProjectTaskStatus.WaitingOnYou) return null
    val key = task.wait?.requestKey
    if (key != null) pending[key]?.let { return it }
    return task.sessionId?.let { pendingFor(it).firstOrNull() }
}

/** What waits in one project, the longest first (ios `ProjectsModel.waiting(in:)`). */
fun projectWaitingItems(
    project: Project,
    pending: Map<String, PendingRequest>,
    pendingFor: (String) -> List<PendingRequest>,
): List<ProjectWaitingItem> {
    val out = mutableListOf<ProjectWaitingItem>()
    val coordReq = project.coordinator.sessionId?.let { pendingFor(it).firstOrNull() }
    if (coordReq != null) {
        out += ProjectWaitingItem(project, null, coordReq, coordReq.createdAtMs ?: project.updatedAt)
    }
    for (t in project.tasks) {
        if (t.status == ProjectTaskStatus.WaitingOnYou) {
            out += ProjectWaitingItem(project, t, pendingRequestForTask(t, pending, pendingFor), t.wait?.at ?: t.statusAt)
        }
    }
    return out.sortedBy { it.sinceMs }
}

/** What waits over all active projects, the longest first (ios `ProjectsModel.waiting`). */
fun allProjectWaitingItems(
    board: ProjectsBoard?,
    pending: Map<String, PendingRequest>,
    pendingFor: (String) -> List<PendingRequest>,
): List<ProjectWaitingItem> =
    board?.projects.orEmpty().flatMap { projectWaitingItems(it, pending, pendingFor) }.sortedBy { it.sinceMs }

/** Flat row list of `MacProjectTaskList`: one list by task so a status change glides a row into its new group. */
sealed interface ProjectTaskListRow {
    val key: String
    val taskId: String?

    data class Header(val status: ProjectTaskStatus, val count: Int) : ProjectTaskListRow {
        override val key: String = "header.${status.string}"
        override val taskId: String? = null
    }

    data class CoordinatorWait(val item: ProjectWaitingItem) : ProjectTaskListRow {
        override val key: String = "coordinator"
        override val taskId: String? = null
    }

    data class TaskWait(val task: ProjectTask, val item: ProjectWaitingItem) : ProjectTaskListRow {
        override val key: String = "task.${task.id}"
        override val taskId: String = task.id
    }

    data class TaskItem(val task: ProjectTask, val first: Boolean) : ProjectTaskListRow {
        override val key: String = "task.${task.id}"
        override val taskId: String = task.id
    }

    data object ShowMoreDone : ProjectTaskListRow {
        override val key: String = "more"
        override val taskId: String? = null
    }
}

const val PROJECT_DONE_SHOWN = 5

/** Builds the flat row sequence matching `MacProjectTaskList.rows`. */
fun projectTaskListRows(
    project: Project,
    waiting: List<ProjectWaitingItem>,
    showsDone: Boolean,
    showsAllDone: Boolean,
    doneShown: Int = PROJECT_DONE_SHOWN,
): List<ProjectTaskListRow> {
    val out = mutableListOf<ProjectTaskListRow>()
    if (waiting.isNotEmpty()) {
        out += ProjectTaskListRow.Header(ProjectTaskStatus.WaitingOnYou, waiting.size)
        for (item in waiting) {
            out += if (item.task != null) ProjectTaskListRow.TaskWait(item.task, item) else ProjectTaskListRow.CoordinatorWait(item)
        }
    }
    for (status in listOf(ProjectTaskStatus.Working, ProjectTaskStatus.ReadyForReview)) {
        val tasks = project.tasksByStatus(status)
        if (tasks.isEmpty()) continue
        out += ProjectTaskListRow.Header(status, tasks.size)
        tasks.forEachIndexed { i, t -> out += ProjectTaskListRow.TaskItem(t, first = i == 0) }
    }
    val done = project.tasksByStatus(ProjectTaskStatus.Done)
    if (done.isNotEmpty()) {
        out += ProjectTaskListRow.Header(ProjectTaskStatus.Done, done.size)
        if (showsDone) {
            val visible = if (showsAllDone) done else done.take(doneShown)
            visible.forEachIndexed { i, t -> out += ProjectTaskListRow.TaskItem(t, first = i == 0) }
            if (!showsAllDone && done.size > doneShown) out += ProjectTaskListRow.ShowMoreDone
        }
    }
    return out
}

/**
 * Duration formatting helpers matching Swift `ProjectTaskTime.active` and `ProjectGraphCaption.span`.
 * Units and wording come from Compose resources in the UI layer.
 */
object ProjectTaskTime {
    /**
     * "49m", "1h 3m": seconds only under a minute, so a card/row's number does not tick every second.
     */
    fun activeParts(seconds: Double): List<DurationPart> {
        if (seconds < 60.0) return durationParts(seconds, maxUnits = 2)
        val totalMinutes = max(1L, seconds.toLong() / 60L)
        val hours = totalMinutes / 60L
        val minutes = totalMinutes % 60L
        return buildList {
            if (hours > 0L) add(DurationPart(DurationUnit.Hour, hours))
            if (minutes > 0L || isEmpty()) add(DurationPart(DurationUnit.Minute, minutes))
        }.take(2)
    }

    /** Elapsed wait/work span: at least 1 minute, up to 2 units (days, hours, minutes). */
    fun spanParts(fromMs: Long, toMs: Long): List<DurationPart> {
        val totalMinutes = max(1L, floor((toMs - fromMs) / 60_000.0).toLong())
        val days = totalMinutes / (24L * 60L)
        val hours = (totalMinutes % (24L * 60L)) / 60L
        val minutes = totalMinutes % 60L
        val all = listOf(
            DurationUnit.Day to days,
            DurationUnit.Hour to hours,
            DurationUnit.Minute to minutes,
        )
        val first = all.indexOfFirst { it.second > 0L }.takeIf { it >= 0 } ?: return listOf(DurationPart(DurationUnit.Minute, 1L))
        return all.drop(first).take(2).filter { it.second > 0L }.map { DurationPart(it.first, it.second) }
    }
}

/** The row [step] away from [id]: stops at the ends, and starts at the first when [id] is null/absent (MacProjectLayout.neighbour). */
fun neighbourId(id: String?, step: Int, ids: List<String>): String? {
    if (ids.isEmpty()) return null
    val i = ids.indexOfFirst { it == id }
    if (i < 0) return ids.first()
    return ids[(i + step).coerceIn(0, ids.lastIndex)]
}

/** Folding rule of `ProjectNoteRow`: fold if > 280 chars or > 5 lines. */
fun projectNoteFolds(trimmedText: String): Boolean =
    trimmedText.length > 280 || trimmedText.count { it == '\n' } + 1 > 5
