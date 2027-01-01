package dev.leash.personal.desktop.projects

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.leash.personal.core.protocol.ProjectContextResult
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectTaskDetail

internal enum class ProjectSideTab { Tasks, Notes, Reports }

/** Pending confirmation for removing a task's worktree (`unmerged` = second ask after bridge refused). */
internal data class WorktreeRemovalAsk(val projectId: String, val taskId: String, val unmerged: Boolean = false)

/** Optimistic reply shown dimmed in the task record until the bridge echoes it. */
internal data class SentProjectReply(val id: String, val text: String, val atMs: Long)

/** Short-lived Undo banner after marking a task done (ios `ProjectTaskPresenter.Undo`). */
internal data class UndoDoneOffer(val id: String, val taskId: String, val title: String)

/**
 * Per-project UI state and drafts kept on [dev.leash.personal.desktop.app.DesktopShell]: moving between tabs,
 * opening a task's conversation, or switching projects loses nothing (ios `ProjectsModel` + `MacProjectsState`).
 */
internal class ProjectDrafts(
    /** The reports opened on this device: one not among them has a dot on the Reports tab and in the list. */
    val seenReports: SeenReports = SeenReports(),
) {
    var tab by mutableStateOf(ProjectSideTab.Tasks)
    var openTaskId by mutableStateOf<String?>(null)
    var leftTaskId by mutableStateOf<String?>(null)
    var cursorTaskId by mutableStateOf<String?>(null)

    /** Task whose reply box should open and take focus when its detail page opens. */
    var pendingReplyTaskId by mutableStateOf<String?>(null)

    /** Tasks whose reply field is currently open on their detail page. */
    var replyOpenTasks by mutableStateOf(emptySet<String>())

    /** Folded state of the Done group (null = auto: open only when every task is done). */
    var doneOpen by mutableStateOf<Boolean?>(null)
    var showsAllDone by mutableStateOf(false)

    /** Folded state of the hero dispatch graph card. */
    var heroCollapsed by mutableStateOf(false)

    /** The report open as a page over the workspace. */
    var openReportId by mutableStateOf<String?>(null)

    /** The reports read last (`projects/report`); one never changes. */
    val fullReports = mutableStateMapOf<String, ProjectReport>()

    /** Where the list of reports was left. */
    val reportsList = LazyListState()

    var notes by mutableStateOf(NotesDraft())
    var savingNotes by mutableStateOf(false)
    val replies = mutableStateMapOf<String, String>()

    /** The tasks whose reply is on its way. */
    var sending by mutableStateOf(emptySet<String>())

    /** Per-card/task in-flight bridge RPCs and errors. */
    var busy by mutableStateOf(emptySet<String>())
    val cardErrors = mutableStateMapOf<String, String>()

    /** Task detail records (`projects/task`) of the tasks looked at last, for the moment until the bridge has sent them again. */
    val details = mutableStateMapOf<String, ProjectTaskDetail>()
    /** Their tasks, the latest last. */
    private val recentDetails = linkedSetOf<String>()
    val sentReplies = mutableStateMapOf<String, List<SentProjectReply>>()

    var removalAsk by mutableStateOf<WorktreeRemovalAsk?>(null)
    var undoDone by mutableStateOf<UndoDoneOffer?>(null)

    /** The file shown over the page. */
    var file by mutableStateOf<ProjectFile?>(null)

    fun keepDetail(taskId: String, detail: ProjectTaskDetail) {
        recentDetails -= taskId
        recentDetails += taskId
        details[taskId] = detail
        if (recentDetails.size > KEPT_DETAILS) {
            val oldest = recentDetails.first()
            recentDetails -= oldest
            details -= oldest
        }
    }

    fun keepReport(reportId: String, report: ProjectReport) {
        if (fullReports.size >= KEPT_REPORTS) fullReports.clear()
        fullReports[reportId] = report
    }

    fun openTab(next: ProjectSideTab) {
        tab = next
    }

    fun openTask(taskId: String, openReply: Boolean = false) {
        tab = ProjectSideTab.Tasks
        if (openReply) {
            pendingReplyTaskId = taskId
            replyOpenTasks = replyOpenTasks + taskId
        }
        openTaskId = taskId
        openReportId = null
    }

    fun closeTask() {
        leftTaskId = openTaskId
        if (cursorTaskId != null && openTaskId != null) cursorTaskId = openTaskId
        openTaskId = null
    }

    fun hasReplyDraft(taskId: String): Boolean = !replies[taskId].isNullOrBlank()
}

/**
 * The notes under the user's hands while the coordinator may write them too. [loaded] is the version the edit began from;
 * one that arrives during an edit waits in [newer] until the user chose, and nothing can be saved before that.
 */
internal data class NotesDraft(val loaded: ProjectContextResult? = null, val text: String = "", val newer: ProjectContextResult? = null) {
    val edited: Boolean get() = text != loaded?.markdown.orEmpty()
    val canSave: Boolean get() = loaded != null && newer == null && edited

    fun arrived(result: ProjectContextResult): NotesDraft = when {
        loaded != null && result.info.revision <= loaded.info.revision -> this
        !edited || text == result.markdown -> NotesDraft(result, result.markdown)
        else -> copy(newer = result)
    }

    fun takeNewer(): NotesDraft = newer?.let { NotesDraft(it, it.markdown) } ?: this

    /** Goes on with the user's text; saving it then replaces the version that arrived. */
    fun keepMine(): NotesDraft = newer?.let { NotesDraft(it, text) } ?: this

    /** [sent] was saved as [result]; what was typed meanwhile stays. */
    fun saved(sent: String, result: ProjectContextResult): NotesDraft = NotesDraft(result, if (text == sent) result.markdown else text)
}

/** How many tasks of a project keep their record while they are not looked at. */
internal const val KEPT_DETAILS = 10

/** How many of a project's reports are kept once read. */
private const val KEPT_REPORTS = 10
