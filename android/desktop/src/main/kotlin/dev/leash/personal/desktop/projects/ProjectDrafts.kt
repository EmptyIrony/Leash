package dev.leash.personal.desktop.projects

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.leash.personal.core.protocol.ProjectContextResult

/** What the user is writing in one project. The shell keeps it: another tab, a scroll or a look at a task's chat loses nothing. */
internal class ProjectDrafts {
    var notes by mutableStateOf(NotesDraft())
    var savingNotes by mutableStateOf(false)
    val replies = mutableStateMapOf<String, String>()

    /** The tasks whose reply is on its way. */
    var sending by mutableStateOf(emptySet<String>())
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
