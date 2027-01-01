package dev.leash.personal.desktop.projects

import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.protocol.ProjectContextResult
import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectEntryKind
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectTaskDetail
import kotlinx.coroutines.sync.Mutex
import kotlinx.serialization.json.JsonElement

internal enum class ProjectSideTab { Tasks, Notes, Reports }

/** Pending confirmation for removing a task's worktree (`unmerged` = second ask after bridge refused). */
internal data class WorktreeRemovalAsk(val projectId: String, val taskId: String, val unmerged: Boolean = false)

/** Optimistic reply shown dimmed in the task record until the bridge echoes it. */
internal data class SentProjectReply(val id: String, val text: String, val atMs: Long, val attachments: Int = 0)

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
    /** The entries of a task's record that [settle] has seen. */
    private val seenEntries = HashMap<String, MutableSet<String>>()

    private val attached = mutableStateMapOf<String, ReplyAttachments>()
    /** Attachments whose copy is already where an agent works, with that agent: a reply sent again does not upload them again. */
    private val uploads = HashMap<PlatformUuid, Pair<String, JsonElement>>()
    /** Held while files are read for a reply: two drops one after the other do not pass the limit of pictures together. */
    val reading = Mutex()

    var removalAsk by mutableStateOf<WorktreeRemovalAsk?>(null)
    var undoDone by mutableStateOf<UndoDoneOffer?>(null)

    /** The hand-over of a task that is open over the page. */
    var handoff by mutableStateOf<ProjectHandoffDraft?>(null)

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

    fun hasReplyDraft(taskId: String): Boolean = !replies[taskId].isNullOrBlank() || taskId in attached

    /** The pictures and files that go with the reply to a task. */
    fun attachments(taskId: String): ReplyAttachments = attached[taskId] ?: ReplyAttachments.None

    private fun setAttachments(taskId: String, all: ReplyAttachments) {
        if (all.isEmpty) attached -= taskId else attached[taskId] = all
    }

    fun attach(taskId: String, more: ReplyAttachments) = setAttachments(taskId, attachments(taskId) + more)

    /** The user took them out again. */
    fun detach(taskId: String, those: ReplyAttachments) {
        setAttachments(taskId, attachments(taskId) - those)
        forgetUploads(those)
    }

    fun uploaded(id: PlatformUuid, agent: String): JsonElement? = uploads[id]?.takeIf { it.first == agent }?.second

    fun keepUpload(id: PlatformUuid, agent: String, link: JsonElement) {
        uploads[id] = agent to link
    }

    fun forgetUploads(those: ReplyAttachments) {
        uploads -= those.ids
    }

    /** [sent] leaves the field for the record (ios `ProjectReplyState.take`); what was typed or attached since stays. */
    fun take(taskId: String, sent: SentProjectReply, with: ReplyAttachments) {
        if (replies[taskId]?.trim() == sent.text) replies.remove(taskId)
        setAttachments(taskId, attachments(taskId) - with)
        sentReplies[taskId] = sentReplies[taskId].orEmpty() + sent
    }

    /** It was refused: back into the field, in front of what was typed or attached meanwhile (ios `giveBack`). */
    fun giveBack(taskId: String, sent: SentProjectReply, with: ReplyAttachments) {
        keepSent(taskId, sentReplies[taskId].orEmpty().filterNot { it.id == sent.id })
        val typed = replies[taskId].orEmpty()
        replies[taskId] = if (typed.isBlank()) sent.text else if (sent.text.isEmpty()) typed else sent.text + "\n" + typed
        setAttachments(taskId, with + attachments(taskId))
    }

    private fun keepSent(taskId: String, rest: List<SentProjectReply>) {
        if (rest.isEmpty()) sentReplies -= taskId else sentReplies[taskId] = rest
    }

    /**
     * The bridge's record holds the user's words now: as many of ours leave as there are new entries of theirs (ios `settle`).
     * A reply of attachments alone gets no entry there; it leaves when its agent has answered.
     */
    fun settle(taskId: String, entries: List<ProjectEntry>) {
        val seen = seenEntries.getOrPut(taskId) { HashSet() }
        var rest = sentReplies[taskId].orEmpty()
        for (e in entries) {
            if (!seen.add(e.id)) continue
            // an older entry of a record that has just loaded is not the answer to a reply sent meanwhile
            fun follows(s: SentProjectReply) = e.at > s.atMs - 120_000L
            when (e.kind) {
                ProjectEntryKind.You -> rest.firstOrNull { it.text.isNotEmpty() }?.takeIf(::follows)?.let { rest = rest - it }
                ProjectEntryKind.Agent -> rest = rest.filterNot { it.text.isEmpty() && follows(it) }
                else -> Unit
            }
        }
        keepSent(taskId, rest)
    }

    /** Lets go of what was attached for the tasks that are [gone]. */
    fun forgetAttachments(gone: (taskId: String) -> Boolean) = attached.keys.filter(gone).forEach { detach(it, attachments(it)) }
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
