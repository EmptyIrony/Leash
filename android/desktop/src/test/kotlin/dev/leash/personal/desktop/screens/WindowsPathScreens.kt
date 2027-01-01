package dev.leash.personal.desktop.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.MessageItem
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.chat.DesktopLinkMenu
import dev.leash.personal.desktop.chat.DesktopTranscript
import dev.leash.personal.desktop.projects.ProjectFileDemo
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.markdown.LocalLinkMenu

/** An answer with Windows paths in it, in a pane of some width. */
internal object WindowsPathScreens {
    private val ANSWER = """
        `C:\Users\AlexDoe12\workspace\Leash\android\desktop\build\compose\binaries\main\msi\Leash-0.0.21.msi`

        安装包在这里：`C:\Users\AlexDoe12\workspace\Leash\android\desktop\build\compose\binaries\main\msi\Leash-0.0.21.msi`，说明写在 `android\desktop\PLAN.md`。

        - A name with spaces: `C:\Program Files (x86)\Leash\docs\发布 说明 2027-01-01.md:12`
        - Ordinary code stays as it is: `./gradlew.bat :desktop:test`, `\d+\.\d+`, `DOMAIN\user`, `parse(text)`
    """.trimIndent()

    /** A file of the folder the conversation works in, for the menu of its link. */
    fun here(shell: DesktopShell) = shell.model.state.value.sessions.first { it.id == ProjectFileDemo.COORDINATOR }.workspace!!.root + "\\src\\Parser.kt"

    @Composable
    fun Answer(shell: DesktopShell, width: Dp, text: String = ANSWER) {
        val item = remember { MessageItem(MessageItem.Role.Agent, text, "a") }
        val store = remember {
            ChatStore("winpath").apply {
                loading = false
                attached = true
                entries.add(ChatEntry.Message(item))
            }
        }
        CompositionLocalProvider(
            LocalAppModel provides shell.model, LocalChatVersion provides 1L, LocalOpenFile provides {}, LocalDesktopShell provides shell,
            LocalLinkMenu provides remember { DesktopLinkMenu({ ProjectFileDemo.COORDINATOR }, { "claude" }) },
        ) {
            Box(Modifier.fillMaxSize().background(Desk.colors.sunkenBg)) {
                DesktopTranscript(
                    model = shell.model, state = AppState(), store = store, items = listOf(DisplayItem.Answer(item)), listState = rememberLazyListState(), pinned = false,
                    onPinnedChange = {}, scrollToEndTick = 0, bottomInset = 0.dp, blocked = false, agentReady = true, composerEnabled = true,
                    canUndoBase = true, canForkBase = true, onUndoTarget = {}, onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                    modifier = Modifier.width(width).fillMaxHeight().background(Desk.colors.canvas),
                )
            }
        }
    }
}
