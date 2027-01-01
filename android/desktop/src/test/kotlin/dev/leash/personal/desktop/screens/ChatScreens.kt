package dev.leash.personal.desktop.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.NoticeItem
import dev.leash.personal.core.jsonObj
import dev.leash.personal.core.protocol.CompactionCause
import dev.leash.personal.core.protocol.ContextCompaction
import dev.leash.personal.core.protocol.NoticeKind
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.InspectorTab
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.ui.chat.AnswerView
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.chat.NoticeView
import dev.leash.personal.ui.chat.UserBubble
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalChatVersion
import java.util.Calendar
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

    private fun compactionTimestamps(): Triple<Long, Long, Long> {
        val nowMs = Clock.now()
        fun at(dayOffset: Int, hour: Int, minute: Int): Long = Calendar.getInstance().apply {
            timeInMillis = nowMs
            add(Calendar.DAY_OF_YEAR, dayOffset)
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis
        return Triple(at(0, 14, 32), at(-2, 9, 15), at(0, 11, 20))
    }

    /** A conversation showing all three compaction divider causes (idle, automatic, manual) plus a plain notice. */
    suspend fun compaction(shell: DesktopShell) {
        val id = "demo-refactor"
        open(shell, id)
        val store = shell.model.store(id)
        val (idleAt, autoAt, manualAt) = compactionTimestamps()
        store.reset(listOf(
            jsonObj("seq" to 1, "update" to jsonObj("sessionUpdate" to "user_message_chunk", "messageId" to "u1", "content" to jsonObj("type" to "text", "text" to "Keep going with the refactor and run the tests."))),
            jsonObj("seq" to 2, "update" to jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "c-manual", "title" to "Compact conversation", "kind" to "think", "status" to "in_progress")),
            jsonObj(
                "seq" to 3,
                "update" to jsonObj(
                    "sessionUpdate" to "notice",
                    "notice" to "contextCompacted",
                    "severity" to "info",
                    "compaction" to jsonObj("cause" to "manual", "at" to manualAt, "toolCallId" to "c-manual"),
                ),
            ),
            jsonObj("seq" to 4, "update" to jsonObj("sessionUpdate" to "agent_message_chunk", "messageId" to "a1", "content" to jsonObj("type" to "text", "text" to "Summarized the earlier turns and kept the working diff."))),
            jsonObj("seq" to 5, "update" to jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "c-auto", "title" to "Compact conversation", "kind" to "think", "status" to "in_progress")),
            jsonObj(
                "seq" to 6,
                "update" to jsonObj(
                    "sessionUpdate" to "notice",
                    "notice" to "contextCompacted",
                    "severity" to "info",
                    "compaction" to jsonObj("cause" to "automatic", "at" to autoAt, "beforeTokens" to 198_000L, "toolCallId" to "c-auto"),
                ),
            ),
            jsonObj("seq" to 7, "update" to jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "c-idle", "title" to "Compact conversation", "kind" to "think", "status" to "in_progress")),
            jsonObj(
                "seq" to 8,
                "update" to jsonObj(
                    "sessionUpdate" to "notice",
                    "notice" to "contextCompacted",
                    "severity" to "info",
                    "compaction" to jsonObj("cause" to "idle", "at" to idleAt, "beforeTokens" to 372_000L, "afterTokens" to 19_000L, "toolCallId" to "c-idle"),
                ),
            ),
            jsonObj("seq" to 9, "update" to jsonObj("sessionUpdate" to "notice", "notice" to "historyTruncated", "severity" to "info")),
            jsonObj("seq" to 10, "update" to jsonObj("sessionUpdate" to "agent_message_chunk", "messageId" to "a2", "content" to jsonObj("type" to "text", "text" to "Ready for your next message — all checks are green."))),
        ))
        delay(200)
    }

    /** Narrow 400 dp chat pane (as beside the project side pane) with all three compaction causes and a plain notice. */
    @Composable
    fun CompactionNarrow() {
        val notices = remember {
            val (idleAt, autoAt, manualAt) = compactionTimestamps()
            listOf(
                NoticeItem("info", NoticeKind.ContextCompacted, null, ContextCompaction(CompactionCause.Idle, idleAt, 372_000L, 19_000L, "c-idle")),
                NoticeItem("info", NoticeKind.ContextCompacted, null, ContextCompaction(CompactionCause.Automatic, autoAt, 198_000L, null, "c-auto")),
                NoticeItem("info", NoticeKind.ContextCompacted, null, ContextCompaction(CompactionCause.Manual, manualAt, null, null, "c-manual")),
                NoticeItem("info", NoticeKind.ContextCompacted, null, compaction = null),
            )
        }
        Row(Modifier.fillMaxSize().background(Desk.colors.sunkenBg)) {
            Column(
                Modifier
                    .width(400.dp)
                    .fillMaxHeight()
                    .background(Desk.colors.canvas)
                    .padding(horizontal = 24.dp, vertical = 20.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                notices.forEach { NoticeView(it) }
            }
            Box(Modifier.width(1.dp).fillMaxHeight().background(Desk.colors.hairline))
        }
    }
}
