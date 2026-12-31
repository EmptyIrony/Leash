package dev.leash.personal.desktop.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.MessageItem
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.InspectorTab
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.ui.chat.AnswerView
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.chat.UserBubble
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalChatVersion
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull

/** The chat and inspector screens' preparation: demo conversations attached and loaded before the first frame. */
internal object ChatScreens {
    /** Selects [id] with its history loaded. */
    suspend fun open(shell: DesktopShell, id: String) {
        shell.navigation.openConversation(id)
        load(shell, id)
    }

    suspend fun load(shell: DesktopShell, id: String) {
        val store = shell.model.store(id)
        if (!store.attached) shell.model.attach(store)
        withTimeoutOrNull(8_000) { while (store.entries.isEmpty() || store.loading) delay(50) }
        delay(300)
    }

    /** A conversation where the agent asks several questions (the demo answers a prompt naming "questions" with a form). */
    suspend fun question(shell: DesktopShell) {
        val id = "demo-refactor"
        open(shell, id)
        shell.model.send(shell.model.store(id), "Ask me some questions about the plan")
        withTimeoutOrNull(8_000) { while (shell.model.state.value.pendingFor(id).none { !it.isPermission }) delay(50) }
        delay(300)
    }

    /** The connection goes, then the user writes. */
    suspend fun waiting(shell: DesktopShell) {
        val id = "demo-refactor"
        open(shell, id)
        shell.model.link.disconnect()
        shell.model.send(shell.model.store(id), "Please also cover the empty input")
        delay(300)
    }

    /** A message the demo bridge does not run (its words pick why): "moved on" or "not sure". */
    suspend fun unsent(shell: DesktopShell, text: String) {
        val id = "demo-refactor"
        open(shell, id)
        val store = shell.model.store(id)
        shell.model.send(store, text)
        withTimeoutOrNull(8_000) { while (store.outgoing.none { it.state.isNotSent }) delay(50) }
        delay(300)
    }

    /** demo-changes with the panel on its Changes tab. */
    suspend fun changes(shell: DesktopShell) {
        open(shell, "demo-changes")
        shell.navigation.inspectorTab = InspectorTab.Changes
        shell.navigation.showInspector = true
    }

    /** A question and an answer with every kind of block, to select in. */
    @Composable
    fun Selection(shell: DesktopShell) {
        CompositionLocalProvider(LocalAppModel provides shell.model, LocalChatVersion provides 1L, LocalOpenFile provides {}) {
            Column(Modifier.fillMaxSize().background(Desk.colors.canvas).padding(40.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                UserBubble(MessageItem(MessageItem.Role.User, "Why does the parser drop the last line?", "q"))
                AnswerView(MessageItem(MessageItem.Role.Agent, SELECTION_ANSWER, "a"))
            }
        }
    }

    private val SELECTION_ANSWER = """
        ## The last line has no line break

        `MarkdownParser.parse` splits at line breaks and **drops the rest**. See [MarkdownParser.kt](/work/MarkdownParser.kt) and the [CommonMark spec](https://spec.commonmark.org).

        - It affects `parse(text)` with an open `fence`
        - A trailing [link](https://example.com) is lost too

        1. Keep the tail
        2. 最后一行也要解析

        > A quote stays a quote.

        ```kotlin
        fun parse(text: String): List<Block> {
            return text.split('\n').map(::block)
        }
        ```

        | Case | Before | After |
        |---|---|---|
        | `open fence` | 0 | 1 |
        | trailing link | 2 | 3 |

        Nothing below this line is selected.
    """.trimIndent()

    /** demo-refactor with demo-changes beside it in Split View. */
    suspend fun split(shell: DesktopShell) {
        open(shell, "demo-refactor")
        load(shell, "demo-changes")
        shell.navigation.openSplitView("demo-changes")
    }
}
