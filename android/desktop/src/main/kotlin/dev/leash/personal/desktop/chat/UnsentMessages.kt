package dev.leash.personal.desktop.chat

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.ui.chat.ComposerLogic
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest

/**
 * What is written but not sent in one conversation, on the home page ([HOME_MESSAGE]) or in a Team thread (its
 * DesktopNavigation.threadTag, which no conversation is called). Every pane that shows the conversation has the same one.
 */
class UnsentMessage internal constructor(private val all: UnsentMessages, val sessionId: String, text: String) {
    var draft by mutableStateOf(TextFieldValue(text, TextRange(text.length)))
    var images by mutableStateOf<List<ByteArray>>(emptyList())
    var files by mutableStateOf<List<DeskAttachment>>(emptyList())

    /** A Team thread's message is on its way; until it has arrived it is not sent again. */
    var sending by mutableStateOf(false)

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

/** Keeps [m] while the caller shows it, and its text saved. */
@Composable
internal fun KeepUnsent(m: UnsentMessage) {
    val shell = LocalDesktopShell.current
    DisposableEffect(m) {
        shell.unsent.shown(m)
        onDispose { shell.unsent.left(m) }
    }
    // also while it stays open: an update of the app ends it without a word
    LaunchedEffect(m) {
        snapshotFlow { m.draft.text }.collectLatest {
            if (it.isNotEmpty()) delay(DRAFT_SAVE_DELAY_MS)
            shell.model.setDraft(it, m.sessionId)
        }
    }
}

/** How long after the last key the text is saved. */
private const val DRAFT_SAVE_DELAY_MS = 500L

/** The message on the home page, which starts a conversation: it is kept, and its text saved, like a conversation's. */
internal const val HOME_MESSAGE = "home.composer"

/**
 * The unsent messages of the conversations on screen, and of those left with attachments. The text is the model's
 * (AppState.drafts) and survives a restart; attachments are kept here while the app runs, until they are sent or removed or
 * the conversation is gone. On the model's thread.
 */
class UnsentMessages(private val model: AppModel) {
    private val kept = HashMap<String, UnsentMessage>()

    /** The bridge, and the Team threads it had last. */
    private var threads: Pair<String, Set<String>>? = null

    /** The bridge, and the conversations it has listed, each as it was listed last. */
    private var conversations: Pair<String, Map<String, SessionSummary>> = "" to emptyMap()

    /** What belongs to one bridge says nothing about another's. */
    private val bridge: String get() = model.state.value.run { if (useDemo) "" else "$host:$port" }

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
        if (m.panes == 0 && isDeleted(m.sessionId)) model.setDraft("", m.sessionId)
    }

    /** What was dropped, pasted or picked in [sessionId] and is read by now, also when the conversation was left meanwhile. */
    fun attach(sessionId: String, images: List<ByteArray>, files: List<DeskAttachment>) {
        if (images.isEmpty() && files.isEmpty()) return
        val m = of(sessionId)
        m.images += images
        m.files += files
        isGone(m)
    }

    /** [text] and [files] of [sessionId] are on their way: they go, and what has come since stays. */
    internal fun take(sessionId: String, text: String, files: List<DeskAttachment>) {
        val m = of(sessionId)
        if (m.draft.text.trim() == text) m.setText("")
        m.files = m.files.filter { a -> files.none { it.id == a.id } }
        keep(m)
    }

    /** They were not sent after all: what is no longer there comes before what is. */
    internal fun putBack(sessionId: String, text: String, files: List<DeskAttachment>) {
        val m = of(sessionId)
        if (text.isNotEmpty() && m.draft.text.trim() != text) m.setText(ComposerLogic.withUnsent(m.draft.text, text))
        m.files = files.filter { a -> m.files.none { it.id == a.id } } + m.files
        keep(m)
    }

    internal fun isEmpty(sessionId: String): Boolean {
        val m = kept[sessionId] ?: return model.state.value.drafts[sessionId].isNullOrBlank()
        return m.draft.text.isBlank() && !m.hasAttachments
    }

    /** Changed without a pane: a pane does this when it leaves. */
    private fun keep(m: UnsentMessage) {
        if (m.panes > 0) return
        model.setDraft(m.draft.text, m.sessionId)
        letGo(m)
    }

    internal fun write(sessionId: String, text: String) {
        val m = kept[sessionId]
        m?.setText(text)
        if (m == null || m.panes == 0) model.setDraft(text, sessionId)
    }

    /** The bridge's list changed: what is kept for a conversation that was deleted goes, its saved text too. */
    fun sessionsChanged() {
        kept.values.toList().forEach(::letGo)
        val before = if (conversations.first == bridge) conversations.second else emptyMap()
        conversations = bridge to before + model.state.value.sessions.associateBy { it.id }
        for (id in model.state.value.drafts.keys) if (id !in kept && isDeleted(id)) model.setDraft("", id)
    }

    /**
     * Whether the bridge had the conversation and no longer has it. The text cannot be had back, so this is stricter than
     * [isGone]. An agent's list is cut at its oldest end and may be missing as a whole, so one that is older has to be there
     * still; and one without a title has had no message yet, which the bridge does not list for long by itself.
     */
    private fun isDeleted(id: String): Boolean {
        val last = conversations.second[id]?.takeIf { conversations.first == bridge && it.title != null } ?: return false
        val at = last.updatedAtMs ?: return false
        val now = model.state.value.sessions
        return now.none { it.id == id } && now.any { it.agent == last.agent && (it.updatedAtMs ?: at) < at }
    }

    /** The Team board changed: what was written in a thread that was deleted goes, its saved text too. Another bridge's board says nothing. */
    fun teamBoardChanged() {
        val state = model.state.value
        val board = state.teamBoard ?: return
        val now = (board.threads + board.done).mapTo(HashSet()) { it.id }
        val before = threads
        threads = bridge to now
        if (before == null || before.first != bridge) return
        for (id in before.second - now) {
            val key = DesktopNavigation.threadTag(id)
            kept[key]?.let {
                it.setText("")
                it.images = emptyList()
                it.files = emptyList()
                letGo(it)
            }
            model.setDraft("", key)
        }
    }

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
