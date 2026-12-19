package dev.leash.personal.desktop.chat

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.conversation_untitled
import dev.leash.personal.desktop.ui.StubPane
import org.jetbrains.compose.resources.stringResource

/** Stub of the chat workspace (ios MacChatHost): one host across the selection; [openSession] follows a link to another one. */
@Suppress("UNUSED_PARAMETER")
@Composable
fun DesktopChatHost(sessionId: String, openSession: (String) -> Unit) {
    val state by LocalDesktopShell.current.model.state.collectAsState()
    val s = state.sessions.firstOrNull { it.id == sessionId }
    StubPane(s?.displayTitle ?: stringResource(Res.string.conversation_untitled, sessionId.take(8)), s?.let { state.shortPath(it.cwd, it.agent) })
}
