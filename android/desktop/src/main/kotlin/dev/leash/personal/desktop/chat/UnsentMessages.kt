package dev.leash.personal.desktop.chat

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import dev.leash.personal.core.AppModel

/** What is written but not sent in one conversation. Every pane that shows the conversation has the same one. */
class UnsentMessage internal constructor(private val all: UnsentMessages, val sessionId: String, text: String) {
    var draft by mutableStateOf(TextFieldValue(text, TextRange(text.length)))
    var images by mutableStateOf<List<ByteArray>>(emptyList())
    var files by mutableStateOf<List<DeskAttachment>>(emptyList())

    /** The panes that show it now. */
    internal var panes = 0

    /** The bridge's list had the conversation: when it no longer does, the conversation is gone. */
    internal var listed = false

    val hasAttachments: Boolean get() = images.isNotEmpty() || files.isNotEmpty()

    fun setText(t: String) {
        draft = TextFieldValue(t, TextRange(t.length))
    }

    /** Dictated words: the last of them come after the conversation was left. */
    fun dictate(t: String) = all.write(sessionId, t)
}

/**
 * The unsent messages of the conversations on screen, and of those left with attachments. The text is the model's
 * (AppState.drafts) and survives a restart; attachments are kept here while the app runs, until they are sent or removed or
 * the conversation is gone. On the model's thread.
 */
class UnsentMessages(private val model: AppModel) {
    private val kept = HashMap<String, UnsentMessage>()

    /** The conversations something is kept for. */
    internal val sessionIds: Set<String> get() = kept.keys

    /** For a pane that is about to show [sessionId]; it then calls [shown], and [left] when it moves on. */
    fun of(sessionId: String): UnsentMessage {
        val saved = model.state.value.drafts[sessionId].orEmpty()
        val m = kept.getOrPut(sessionId) { UnsentMessage(this, sessionId, saved) }
        // in a pane it is newer than what is saved: two panes may be changing places
        if (m.panes == 0 && m.draft.text != saved) m.setText(saved)
        return m
    }

    fun shown(m: UnsentMessage) {
        kept[m.sessionId] = m
        m.panes++
        isGone(m)
    }

    fun left(m: UnsentMessage) {
        m.panes--
        model.setDraft(m.draft.text, m.sessionId)
        letGo(m)
    }

    /** What was dropped, pasted or picked in [sessionId] and is read by now, also when the conversation was left meanwhile. */
    fun attach(sessionId: String, images: List<ByteArray>, files: List<DeskAttachment>) {
        if (images.isEmpty() && files.isEmpty()) return
        val m = of(sessionId)
        m.images += images
        m.files += files
        isGone(m)
    }

    internal fun write(sessionId: String, text: String) {
        val m = kept[sessionId]
        m?.setText(text)
        if (m == null || m.panes == 0) model.setDraft(text, sessionId)
    }

    /** The bridge's list changed: what is kept for a conversation that was deleted goes. */
    fun sessionsChanged() = kept.values.toList().forEach(::letGo)

    private fun letGo(m: UnsentMessage) {
        val gone = isGone(m)
        if (m.panes > 0 || (m.hasAttachments && !gone)) return
        kept.remove(m.sessionId)
        // a remembered lambda of the chat view may hold on to it longer
        m.images = emptyList()
        m.files = emptyList()
    }

    /** An empty list says nothing: there is none between two connections. */
    private fun isGone(m: UnsentMessage): Boolean {
        val sessions = model.state.value.sessions
        if (sessions.any { it.id == m.sessionId }) m.listed = true
        else if (m.listed) return sessions.isNotEmpty()
        return false
    }
}
