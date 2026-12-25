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
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppState
import dev.leash.personal.core.Clock
import dev.leash.personal.core.SessionSummary
import dev.leash.personal.core.protocol.LinkPathKind
import dev.leash.personal.core.protocol.LinkPathPush
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.sidebar.DesktopSidebar
import dev.leash.personal.desktop.sidebar.SidebarFooterBar
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.ui.design.Leash

/** The sidebar on more conversations than the demo bridge has, at its widths, and its footer at every width. */
object SidebarScreens {
    private const val MINUTE = 60_000L

    private fun row(id: String, agent: String, folder: String, title: String, minutes: Int, running: Boolean = false, pending: Int = 0, unread: Boolean = false) =
        SessionSummary(id, agent, "/Users/me/$folder".trimEnd('/'), title, Clock.now() - minutes * MINUTE, running, pending, markedUnread = unread)

    private fun state(base: AppState, attention: Boolean): AppState {
        val leash = "Projects/Leash"
        val server = "Projects/game-server"
        return base.copy(
            useDemo = false, host = "127.0.0.1", token = "sample", bridgeName = "Mac mini",
            agents = listOf("claude" to "Claude Code", "codex" to "Codex", "agy" to "Antigravity").map { (id, label) ->
                AgentInfo(id, label, if (attention && id == "codex") "down" else "ready", home = "/Users/me")
            },
            linkPath = if (attention) LinkPathPush(LinkPathKind.Relayed, "tok") else LinkPathPush(LinkPathKind.Direct, null),
            linkLatencyMs = if (attention) 186 else 24,
            running = setOf("run-1"),
            drafts = mapOf("l2" to "later"),
            expandedFolders = "~/$leash\n~/$server",
            sessions = listOfNotNull(
                row("ask", "claude", server, "部署前检查迁移脚本", 2, running = true, pending = 1).takeIf { attention },
                row("run-1", "claude", leash, "修复 Mac 聊天滚动跳动", 1, running = true),
                row("l1", "claude", leash, "Prompt cache 倒计时的文案和位置", 32, unread = true),
                row("l2", "agy", leash, "Live Activity 新样式", 95),
                row("l3", "codex", leash, "Protocol fixtures for every push", 300),
                row("g1", "codex", server, "慢查询定位", 240),
                row("h1", "claude", "", "帮我把这份会议记录整理成要点", 60 * 26, unread = true),
            ) + (1..6).map { row("o$it", "claude", leash, "Older conversation $it", 60 * 24 * (it + 1)) },
        )
    }

    /** The sidebar alone, on the window's left; its footer at five widths beside it. */
    @Composable
    fun Sidebar(shell: DesktopShell, attention: Boolean = false) {
        val state = remember { state(shell.model.state.value, attention) }
        Row(Modifier.fillMaxSize().background(Leash.colors.bgBase)) {
            Box(Modifier.width(shell.sidebarWidth.dp).fillMaxHeight().background(Desk.colors.sunkenBg)) {
                DesktopSidebar(shell, state, TeamBoard()) {}
            }
            Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                val c = Leash.colors
                for (width in listOf(300, 260, 204, 160, 124)) {
                    for ((path, ms) in listOf(LinkPathPush(LinkPathKind.Direct, null) to 24, LinkPathPush(LinkPathKind.Relayed, "tok") to 186)) {
                        Box(Modifier.width(width.dp).background(Desk.colors.sunkenBg)) { SidebarFooterBar("3 agents ready", c.success, "", path, ms) {} }
                    }
                }
                Box(Modifier.width(204.dp).background(Desk.colors.sunkenBg)) { SidebarFooterBar("Reconnecting…", c.attention, "", null, null) {} }
            }
        }
    }
}
