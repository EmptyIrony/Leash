package dev.leash.personal.ui.chat

import androidx.compose.runtime.mutableStateMapOf
import dev.leash.personal.core.AppState
import dev.leash.personal.core.PendingFile
import dev.leash.personal.core.SessionSummary
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/** Photos (as JPEG) and files attached to a message that is not sent, each in the order they were added. */
class Attachments(val images: List<ByteArray> = emptyList(), val files: List<PendingFile> = emptyList()) {
    val isEmpty: Boolean get() = images.isEmpty() && files.isEmpty()
}

/**
 * What is attached and not sent, by conversation. It belongs to the app and not to the screen: it is still there when the
 * conversation is opened again, until it is sent or removed or the conversation is deleted. Nothing is kept for a conversation
 * without attachments, and nothing outlives the process (the text does: AppState.drafts). On the main thread.
 *
 * [scope] also reads what was picked, so that leaving the conversation meanwhile loses nothing. [isOpen]: on screen now.
 */
class UnsentAttachments(val scope: CoroutineScope, state: Flow<AppState>, private val isOpen: (sessionId: String) -> Boolean) {
    private val kept = mutableStateMapOf<String, Attachments>()
    private val listed = HashSet<String>()
    private var sessions = emptyList<SessionSummary>()

    /** The conversations something is kept for. */
    val sessionIds: Set<String> get() = kept.keys.toSet()

    init {
        scope.launch { state.map { it.sessions }.distinctUntilChanged { a, b -> a === b }.collect { sessions = it; forgetDeleted() } }
    }

    operator fun get(sessionId: String): Attachments = kept[sessionId] ?: NONE

    fun add(sessionId: String, images: List<ByteArray> = emptyList(), files: List<PendingFile> = emptyList()) =
        set(sessionId, this[sessionId].let { Attachments(it.images + images, it.files + files) })

    /** What was sent and came back goes in front of what was added since. */
    fun putBack(sessionId: String, images: List<ByteArray>, files: List<PendingFile>) =
        set(sessionId, this[sessionId].let { Attachments(images + it.images, files + it.files) })

    fun removeImage(sessionId: String, index: Int) =
        set(sessionId, this[sessionId].let { a -> Attachments(a.images.filterIndexed { i, _ -> i != index }, a.files) })

    fun removeFile(sessionId: String, file: PendingFile) =
        set(sessionId, this[sessionId].let { a -> Attachments(a.images, a.files.filter { it.id != file.id }) })

    /** They were sent. */
    fun clear(sessionId: String) = set(sessionId, NONE)

    private fun set(sessionId: String, now: Attachments) {
        if (now.isEmpty) {
            kept -= sessionId
            listed -= sessionId
        } else {
            kept[sessionId] = now
            if (sessions.any { it.id == sessionId }) listed += sessionId
        }
    }

    /** A conversation the bridge listed and lists no more is gone. An empty list says nothing: there is none between two connections. */
    private fun forgetDeleted() {
        if (kept.isEmpty() || sessions.isEmpty()) return
        val now = sessions.mapTo(HashSet()) { it.id }
        for (id in sessionIds) if (id in now) listed += id else if (id in listed && !isOpen(id)) clear(id)
    }

    private companion object { val NONE = Attachments() }
}
