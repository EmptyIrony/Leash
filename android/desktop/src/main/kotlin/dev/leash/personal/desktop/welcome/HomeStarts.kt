package dev.leash.personal.desktop.welcome

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.leash.personal.desktop.app.DesktopNavigation
import dev.leash.personal.desktop.chat.DeskAttachment
import dev.leash.personal.desktop.chat.HOME_MESSAGE
import dev.leash.personal.desktop.chat.UnsentMessages
import dev.leash.personal.desktop.ui.desktopErrorText
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/**
 * The conversations that are being started from the home page. Leaving the page does not stop them. The message stays the
 * home page's until the conversation has it, so quitting meanwhile does not lose it; but when the page is opened again
 * before that, it is free for a new one.
 */
class HomeStarts(private val scope: CoroutineScope, private val unsent: UnsentMessages, private val navigation: DesktopNavigation) {
    private class Message(val text: String, val files: List<DeskAttachment>)

    /** The message on the page that is on its way. */
    private var onPage by mutableStateOf<Message?>(null)
    val launching: Boolean get() = onPage != null

    /** What the page has to tell: why a conversation did not start, or a file could not be read. */
    var error by mutableStateOf<String?>(null)

    /** The home page is about to be shown. */
    fun pageOpened() {
        onPage?.let { unsent.take(HOME_MESSAGE, it.text, it.files) }
        onPage = null
    }

    /** [start] starts the conversation and sends it [text] and [files], which are on the page; it returns the conversation's id. */
    fun launch(text: String, files: List<DeskAttachment>, start: suspend () -> String) {
        val message = Message(text, files)
        onPage = message
        error = null
        scope.launch {
            try {
                val id = start()
                val waitedFor = onPage === message
                if (waitedFor) pageOpened()
                // who went elsewhere, or writes the next message, stays there
                if (navigation.selection == null && (waitedFor || unsent.isEmpty(HOME_MESSAGE))) navigation.select(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // another one that is on its way from the page is not mixed with it
                if (onPage === message) onPage = null else pageOpened()
                unsent.putBack(HOME_MESSAGE, text, files)
                error = desktopErrorText(e)
            }
        }
    }
}
