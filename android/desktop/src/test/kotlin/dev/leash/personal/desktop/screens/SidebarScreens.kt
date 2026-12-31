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
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.core.protocol.ProjectsBoard
import dev.leash.personal.core.protocol.SessionProjectRef
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.sidebar.DesktopSidebar
import dev.leash.personal.desktop.sidebar.SidebarFooterBar
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.ui.design.Leash

/** The sidebar on more conversations than the demo bridge has, at its widths, and its footer at every width. */
object SidebarScreens {
    private const val MINUTE = 60_000L

    private fun row(
        id: String,
        agent: String,
        folder: String,
        title: String,
        minutes: Int,
        running: Boolean = false,
        pending: Int = 0,
        unread: Boolean = false,
        project: SessionProjectRef? = null,
    ) = SessionSummary(id, agent, "/Users/me/$folder".trimEnd('/'), title, Clock.now() - minutes * MINUTE, running, pending, markedUnread = unread, project = project)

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

    /**
     * The sidebar with an active project whose coordinator and tasks sit in the same folder as ordinary conversations:
     * active project rows stay hidden from Working and from ~/Projects/Leash (only a waiting task stays in Needs Approval),
     * while an archived project's conversation appears as an ordinary row.
     */
    @Composable
    fun WithProjects(shell: DesktopShell) {
        val state = remember {
            val base = state(shell.model.state.value, attention = false)
            val leash = "Projects/Leash"
            val old = "Projects/archive-app"
            val coordRef = SessionProjectRef("p-leash", "LeashWindows", taskId = null, earlier = false, archived = false)
            val taskRef = SessionProjectRef("p-leash", "LeashWindows", taskId = "t-1", earlier = false, archived = false)
            val waitTaskRef = SessionProjectRef("p-leash", "LeashWindows", taskId = "t-2", earlier = false, archived = false)
            val earlierRef = SessionProjectRef("p-leash", "LeashWindows", taskId = null, earlier = true, archived = false)
            val archivedRef = SessionProjectRef("p-old", "ArchiveApp", taskId = null, earlier = false, archived = true)
            val now = Clock.now()
            val board = ProjectsBoard(
                projects = listOf(
                    Project(
                        id = "p-leash",
                        name = "LeashWindows",
                        tint = ProjectTint.Indigo,
                        agent = "claude",
                        cwd = "/Users/me/$leash",
                        coordinator = ProjectCoordinator(
                            sessionId = "proj-coord",
                            since = now - 60 * MINUTE,
                            running = true,
                            pending = 0L,
                            step = "Reviewing task output",
                            contextUsed = null,
                            contextSize = null,
                            crowded = false,
                            earlier = emptyList(),
                            error = null,
                        ),
                        tasks = emptyList(),
                        counts = ProjectCounts(working = 1, waiting = 1, review = 0, done = 2),
                        stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0),
                        context = ProjectContextInfo(1, 0, "", null, null),
                        reports = emptyList(),
                        wakes = ProjectWakes(enabled = true, used = 1, limit = 12, held = false),
                        createdAt = now - 120 * MINUTE,
                        updatedAt = now,
                    ),
                ),
                archived = emptyList(),
                waiting = 1L,
                updatedAt = now,
            )
            base.copy(
                projectsBoard = board,
                running = setOf("proj-coord", "proj-task-run", "run-1"),
                expandedFolders = "~/$leash\n~/Projects/game-server\n~/$old",
                sessions = listOf(
                    // Hidden: active project's running coordinator, running task, and earlier coordinator (all newest in Leash)
                    row("proj-coord", "claude", leash, "大管家：协调 LeashWindows", 1, running = true, unread = true, project = coordRef),
                    row("proj-task-run", "claude", leash, "修复侧边栏项目对话混入", 1, running = true, project = taskRef),
                    row("proj-earlier", "claude", leash, "早期大管家对话", 5, project = earlierRef),
                    // Shown in Needs Approval: active project's task waiting on user approval
                    row("proj-task-wait", "claude", leash, "确认 Windows 构建脚本权限", 2, pending = 1, project = waitTaskRef),
                    // Ordinary conversations
                    row("run-1", "claude", leash, "修复 Mac 聊天滚动跳动", 3, running = true),
                    row("l1", "claude", leash, "Prompt cache 倒计时的文案和位置", 32, unread = true),
                    row("l2", "agy", leash, "Live Activity 新样式", 95),
                    row("g1", "codex", "Projects/game-server", "慢查询定位", 240),
                    // Shown as ordinary: archived project conversation
                    row("arch-1", "claude", old, "已归档项目的总结对话", 360, project = archivedRef),
                ),
            )
        }
        Row(Modifier.fillMaxSize().background(Leash.colors.bgBase)) {
            Box(Modifier.width(shell.sidebarWidth.dp).fillMaxHeight().background(Desk.colors.sunkenBg)) {
                DesktopSidebar(shell, state, TeamBoard()) {}
            }
        }
    }
}
