package dev.leash.personal.desktop.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.protocol.BoardWork
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectContextInfo
import dev.leash.personal.core.protocol.ProjectCoordinator
import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectEntry
import dev.leash.personal.core.protocol.ProjectEntryKind
import dev.leash.personal.core.protocol.ProjectEvent
import dev.leash.personal.core.protocol.ProjectIsolation
import dev.leash.personal.core.protocol.ProjectNote
import dev.leash.personal.core.protocol.ProjectNoteKind
import dev.leash.personal.core.protocol.ProjectOutput
import dev.leash.personal.core.protocol.ProjectOutputKind
import dev.leash.personal.core.protocol.ProjectReportHead
import dev.leash.personal.core.protocol.ProjectSpan
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.core.protocol.ProjectTaskDetail
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTaskWait
import dev.leash.personal.core.protocol.ProjectTint
import dev.leash.personal.core.protocol.ProjectWaitReason
import dev.leash.personal.core.protocol.ProjectWakes
import dev.leash.personal.core.protocol.ProjectWorktree
import dev.leash.personal.core.protocol.ProjectWorktreeState
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.projects.DesktopProjectDispatchGraphHero
import dev.leash.personal.desktop.projects.DesktopProjectPane
import dev.leash.personal.desktop.projects.DesktopProjectTaskPage
import dev.leash.personal.desktop.projects.DesktopProjectThreadStaticCanvas
import dev.leash.personal.desktop.projects.ProjectDrafts
import dev.leash.personal.desktop.projects.SentProjectReply
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.chat.ProjectNoteRow
import dev.leash.personal.ui.chat.UserBubble
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.projects.ProjectThreadFlight
import dev.leash.personal.ui.projects.ThreadPoint

/** Deterministic fixtures and screen layouts for `:desktop:renderScreens` verification of the Windows project pane. */
internal object ProjectScreens {
    private val FIXED_NOW_MS: Long by lazy { dev.leash.personal.core.Clock.now() }

    internal fun sampleProject(): Project {
        val working1 = ProjectTask(
            id = "t-work-1",
            title = "签名测试版发布前检查：修复远端命令引号丢失与标题栏路径显示",
            agent = "claude",
            sessionId = "sess-work-1",
            earlier = emptyList(),
            status = ProjectTaskStatus.Working,
            statusAt = FIXED_NOW_MS - 100 * 60_000L,
            wait = null,
            running = true,
            step = "cargo test --package leash-bridge workspace::tests",
            summary = null,
            isolation = ProjectIsolation.Worktree,
            worktree = ProjectWorktree(
                path = "C:\\Users\\JerryZhou\\.leash\\worktrees\\0c5c68b6\\f91210",
                branch = "leash/cc-remote-claude",
                base = "main",
                state = ProjectWorktreeState.Active,
                ahead = 4,
                dirty = true,
            ),
            handoff = null,
            outputs = emptyList(),
            spans = listOf(
                ProjectSpan(FIXED_NOW_MS - 120 * 60_000L, FIXED_NOW_MS - 75 * 60_000L),
                ProjectSpan(FIXED_NOW_MS - 62 * 60_000L, null),
            ),
            stats = ProjectStats(14, 62, 6_000_000L, 88, 7283, 1388, 4, 3, 0),
            createdAt = FIXED_NOW_MS - 125 * 60_000L,
            updatedAt = FIXED_NOW_MS - 10_000L,
        )

        val working2 = ProjectTask(
            id = "t-work-2",
            title = "Port Mac project dispatch graph hero card to Compose Desktop",
            agent = "codex",
            sessionId = "sess-work-2",
            earlier = emptyList(),
            status = ProjectTaskStatus.Working,
            statusAt = FIXED_NOW_MS - 28 * 60_000L,
            wait = null,
            running = true,
            step = "Editing DesktopProjectDispatchGraph.kt",
            summary = null,
            isolation = ProjectIsolation.Shared,
            worktree = null,
            handoff = null,
            outputs = emptyList(),
            spans = listOf(ProjectSpan(FIXED_NOW_MS - 35 * 60_000L, null)),
            stats = ProjectStats(5, 19, 1_680_000L, 6, 412, 37, 1, 2, 0),
            createdAt = FIXED_NOW_MS - 35 * 60_000L,
            updatedAt = FIXED_NOW_MS - 5_000L,
        )

        val waitDecision = ProjectTask(
            id = "t-wait-1",
            title = "Decide installer upgrade path when Leash tray is running",
            agent = "agy",
            sessionId = "sess-wait-1",
            earlier = emptyList(),
            status = ProjectTaskStatus.WaitingOnYou,
            statusAt = FIXED_NOW_MS - 14 * 60_000L,
            wait = ProjectTaskWait(
                reason = ProjectWaitReason.Decision,
                at = FIXED_NOW_MS - 14 * 60_000L,
                requestKey = null,
                detail = "Should MSI prompt the user to close the tray app or terminate it quietly during upgrade?",
            ),
            running = false,
            step = "",
            summary = null,
            isolation = ProjectIsolation.Shared,
            worktree = null,
            handoff = null,
            outputs = emptyList(),
            spans = listOf(ProjectSpan(FIXED_NOW_MS - 50 * 60_000L, FIXED_NOW_MS - 14 * 60_000L)),
            stats = ProjectStats(3, 11, 720_000L, 2, 48, 12, 0, 1, 0),
            createdAt = FIXED_NOW_MS - 52 * 60_000L,
            updatedAt = FIXED_NOW_MS - 14 * 60_000L,
        )

        val reviewWt = ProjectTask(
            id = "t-rev-1",
            title = "Fix Windows task card typography and action alignment",
            agent = "claude",
            sessionId = "sess-rev-1",
            earlier = emptyList(),
            status = ProjectTaskStatus.ReadyForReview,
            statusAt = FIXED_NOW_MS - 22 * 60_000L,
            wait = null,
            running = false,
            step = "",
            summary = "### Part A — Desktop pane parity\nPorted `MacProjectPane`, flat hairline task rows, hero dispatch graph, and `ProjectNoteRow`.",
            isolation = ProjectIsolation.Worktree,
            worktree = ProjectWorktree(
                path = "C:\\Users\\JerryZhou\\.leash\\worktrees\\0c5c68b6\\ee99ef",
                branch = "leash/desktop-project-pane",
                base = "main",
                state = ProjectWorktreeState.Active,
                ahead = 6,
                dirty = false,
            ),
            handoff = null,
            outputs = listOf(
                ProjectOutput("o1", ProjectOutputKind.Check, "desktop:test", "./gradlew :desktop:test", FIXED_NOW_MS - 23 * 60_000L, passed = true),
                ProjectOutput("o2", ProjectOutputKind.Commit, "Port Mac-style project task detail page", "db9d54a91234", FIXED_NOW_MS - 25 * 60_000L),
                ProjectOutput("o3", ProjectOutputKind.File, "DesktopProjectPane.kt", "android/desktop/.../DesktopProjectPane.kt", FIXED_NOW_MS - 24 * 60_000L, adds = 420, dels = 18),
            ),
            spans = listOf(ProjectSpan(FIXED_NOW_MS - 90 * 60_000L, FIXED_NOW_MS - 22 * 60_000L)),
            stats = ProjectStats(8, 31, 2_540_000L, 12, 1480, 210, 6, 4, 0),
            createdAt = FIXED_NOW_MS - 92 * 60_000L,
            updatedAt = FIXED_NOW_MS - 22 * 60_000L,
        )

        val reviewNoWt = ProjectTask(
            id = "t-rev-2",
            title = "Verify signed macOS workspace sandbox round 3",
            agent = "agy",
            sessionId = "sess-rev-2",
            earlier = emptyList(),
            status = ProjectTaskStatus.ReadyForReview,
            statusAt = FIXED_NOW_MS - 40 * 60_000L,
            wait = null,
            running = false,
            step = "",
            summary = "All **12 sandbox checks** passed cleanly with `hostsLocalWorkspace` enabled.",
            isolation = ProjectIsolation.Shared,
            worktree = null,
            handoff = null,
            outputs = emptyList(),
            spans = listOf(ProjectSpan(FIXED_NOW_MS - 110 * 60_000L, FIXED_NOW_MS - 40 * 60_000L)),
            stats = ProjectStats(4, 15, 1_100_000L, 1, 92, 4, 0, 2, 0),
            createdAt = FIXED_NOW_MS - 112 * 60_000L,
            updatedAt = FIXED_NOW_MS - 40 * 60_000L,
        )

        val doneTasks = (1..49).map { i ->
            val at = FIXED_NOW_MS - (15L + i * 18L) * 60_000L
            ProjectTask(
                id = "t-done-$i",
                title = "Completed milestone task #$i — verify protocol round-trip",
                agent = when (i % 3) { 0 -> "claude"; 1 -> "codex"; else -> "agy" },
                sessionId = "sess-done-$i",
                earlier = emptyList(),
                status = ProjectTaskStatus.Done,
                statusAt = at,
                wait = null,
                running = false,
                step = "",
                summary = "Verified and merged cleanly into `main`.",
                isolation = ProjectIsolation.Shared,
                worktree = null,
                handoff = null,
                outputs = emptyList(),
                spans = listOf(ProjectSpan(at - 15 * 60_000L, at)),
                stats = ProjectStats(2, 6, 480_000L, 3, 64, 14, 1, 1, 0),
                createdAt = at - 16 * 60_000L,
                updatedAt = at,
            )
        }

        val all = listOf(working1, working2, waitDecision, reviewWt) + doneTasks
        return Project(
            id = "proj-leash-win",
            name = "LeashWindows",
            tint = ProjectTint.Indigo,
            agent = "claude",
            cwd = "C:\\Users\\JerryZhou\\workspace\\Leash",
            workspace = null,
            coordinator = ProjectCoordinator(
                sessionId = "coord-demo",
                since = FIXED_NOW_MS - 5 * 3_600_000L,
                running = true,
                pending = 0,
                step = "Reviewing task results",
                contextUsed = 48_000,
                contextSize = 200_000,
                crowded = false,
                earlier = emptyList(),
                error = null,
            ),
            tasks = all,
            counts = ProjectCounts(working = 2, waiting = 1, review = 1, done = 49),
            stats = ProjectStats(120, 480, 32_000_000L, 140, 12_400, 3_120, 42, 60, 0),
            context = ProjectContextInfo(3, 1800, "Project notes...", FIXED_NOW_MS - 3_600_000L, null),
            reports = listOf(ProjectReportHead("rep-1", FIXED_NOW_MS - 30 * 60_000L, "Round 3 Wrap-Up", "All 49 tasks completed")),
            wakes = ProjectWakes(enabled = true, used = 2, limit = 12, held = false),
            createdAt = FIXED_NOW_MS - 24 * 3_600_000L,
            updatedAt = FIXED_NOW_MS - 5_000L,
        )
    }

    @Composable
    fun Pane(shell: DesktopShell, paneWidth: Dp) {
        val project = remember { sampleProject() }
        val drafts = remember { ProjectDrafts() }
        CompositionLocalProvider(LocalDesktopShell provides shell) {
            Row(Modifier.fillMaxSize().background(Desk.colors.canvas)) {
                // Simulated coordinator conversation on the left so the 360 / 300 dp right pane reads in context
                Box(Modifier.weight(1f).fillMaxHeight().padding(24.dp), contentAlignment = Alignment.TopStart) {
                    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        Text("Coordinator Conversation", style = DeskType.title3, color = Leash.colors.textPrimary)
                        val noteItem = remember {
                            MessageItem(
                                MessageItem.Role.User,
                                "- Fix Windows task card typography: Ported MacProjectPane and flat rows.\n- Verify signed sandbox: All 12 checks green.",
                                "m-ev",
                            )
                        }
                        ProjectNoteRow(
                            item = noteItem,
                            note = ProjectNote(
                                kind = ProjectNoteKind.Events,
                                events = listOf(
                                    ProjectEvent("t-rev-1", "Fix Windows task card typography and action alignment", ProjectTaskStatus.ReadyForReview),
                                    ProjectEvent("t-wait-1", "Decide installer upgrade path when Leash tray is running", ProjectTaskStatus.WaitingOnYou, ProjectWaitReason.Decision),
                                ),
                            ),
                            canOpenTask = { true },
                        )
                    }
                }
                Box(Modifier.width(1.dp).fillMaxHeight().background(Desk.colors.hairline))
                DesktopProjectPane(
                    project = project,
                    drafts = drafts,
                    actionError = null,
                    onError = {},
                    modifier = Modifier.width(paneWidth).fillMaxHeight(),
                    heroSlot = { p, onOpen ->
                        DesktopProjectDispatchGraphHero(
                            project = p,
                            drafts = drafts,
                            stale = false,
                            onOpenTask = onOpen,
                            fixedNowMs = FIXED_NOW_MS,
                        )
                    },
                )
            }
        }
    }

    @Composable
    fun TaskDetail(shell: DesktopShell) {
        val project = remember { sampleProject() }
        val task = remember { project.tasks.first { it.id == "t-rev-1" } }
        val drafts = remember {
            ProjectDrafts().apply {
                openTaskId = task.id
                replyOpenTasks = setOf(task.id)
                replies[task.id] = "Looks great — please also verify the 300 px minimum pane width."
                details[task.id] = ProjectTaskDetail(
                    task = task,
                    entries = listOf(
                        ProjectEntry("e1", FIXED_NOW_MS - 92 * 60_000L, ProjectEntryKind.Brief, text = "Port the Mac project side pane to Windows including hero graph and task detail page."),
                        ProjectEntry("e2", FIXED_NOW_MS - 60 * 60_000L, ProjectEntryKind.Agent, agent = "claude", text = "Completed the shared `DispatchGraphLayout` port and unit tests.", work = BoardWork(ms = 420_000L, tools = 14)),
                        ProjectEntry("e3", FIXED_NOW_MS - 22 * 60_000L, ProjectEntryKind.Status, status = ProjectTaskStatus.ReadyForReview, text = "All desktop tests and screenshot renders passed."),
                    ),
                )
                sentReplies[task.id] = listOf(SentProjectReply("sr-1", "Queued follow-up check on dark mode contrast.", FIXED_NOW_MS - 5_000L))
            }
        }
        CompositionLocalProvider(LocalDesktopShell provides shell) {
            Row(Modifier.fillMaxSize().background(Desk.colors.canvas)) {
                Box(Modifier.weight(1f).fillMaxHeight())
                Box(Modifier.width(1.dp).fillMaxHeight().background(Desk.colors.hairline))
                Box(Modifier.width(360.dp).fillMaxHeight()) {
                    DesktopProjectTaskPage(
                        project = project,
                        task = task,
                        drafts = drafts,
                        onBack = {},
                    )
                }
            }
        }
    }

    @Composable
    fun NoteCards(shell: DesktopShell) {
        val longBrief = "Project notes and standing rules:\n1. Always keep bridge and apps in sync with no legacy shims.\n2. Keep logic in the bridge; clients only render kinds and numbers.\n3. Verify en and zh-Hans localization parity on every change.\n4. Run shared unit tests, desktop classes, and visual screenshot diffs.\n5. Never alter shared Android touch defaults."
        val sampleEvents = listOf(
            ProjectEvent("t1", "签名测试版发布前检查：修复远端命令引号丢失", ProjectTaskStatus.ReadyForReview),
            ProjectEvent("t2", "Decide installer upgrade path when tray is running", ProjectTaskStatus.WaitingOnYou, ProjectWaitReason.Decision),
            ProjectEvent("t3", "Build native Windows MSI package", ProjectTaskStatus.WaitingOnYou, ProjectWaitReason.Failed),
        )
        CompositionLocalProvider(LocalDesktopShell provides shell) {
            Row(
                Modifier
                    .fillMaxSize()
                    .background(Desk.colors.canvas)
                    .padding(20.dp),
                horizontalArrangement = Arrangement.spacedBy(20.dp),
            ) {
                // Left column: folded cards (Events, Start, Brief, Handoff)
                Column(
                    Modifier.weight(1f).verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text("Folded (Default)", style = DeskType.trayTitle, color = Leash.colors.textSecondary)
                    ProjectNoteRow(
                        item = MessageItem(MessageItem.Role.User, "- 签名测试版…: Round 3 signed verification is complete; full details in mac-hosting-signed.md", "m1"),
                        note = ProjectNote(ProjectNoteKind.Events, sampleEvents),
                        canOpenTask = { it != "t3" },
                    )
                    ProjectNoteRow(
                        item = MessageItem(MessageItem.Role.User, longBrief, "m2"),
                        note = ProjectNote(ProjectNoteKind.Start),
                    )
                    ProjectNoteRow(
                        item = MessageItem(MessageItem.Role.User, "Port MacProjectPane.swift and ProjectDispatchGraph.swift to Compose Desktop.", "m3"),
                        note = ProjectNote(ProjectNoteKind.Brief),
                    )
                    ProjectNoteRow(
                        item = MessageItem(MessageItem.Role.User, "Handed over after finishing protocol layer; remaining UI work is in desktop/projects/.", "m4"),
                        note = ProjectNote(ProjectNoteKind.Handoff),
                    )
                }
                // Right column: unfolded cards + Message + Reply (rendered as normal UserBubble)
                Column(
                    Modifier.weight(1f).verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text("Unfolded + Reply (User Bubble)", style = DeskType.trayTitle, color = Leash.colors.textSecondary)
                    ProjectNoteRow(
                        item = MessageItem(MessageItem.Role.User, "- 签名测试版…: Round 3 signed verification is complete; full details in mac-hosting-signed.md\n- Installer decision needed.", "m5"),
                        note = ProjectNote(ProjectNoteKind.Events, sampleEvents.take(2)),
                        canOpenTask = { true },
                        initialExpanded = true,
                    )
                    ProjectNoteRow(
                        item = MessageItem(MessageItem.Role.User, longBrief, "m6"),
                        note = ProjectNote(ProjectNoteKind.Start),
                        initialExpanded = true,
                    )
                    ProjectNoteRow(
                        item = MessageItem(MessageItem.Role.User, "Please double-check light mode contrast before committing.", "m7"),
                        note = ProjectNote(ProjectNoteKind.Message),
                    )
                    // ProjectNoteKind.Reply renders as a normal user bubble (NOT a card), matching Mac!
                    UserBubble(
                        item = MessageItem(MessageItem.Role.User, "Yes, keep the quiet card style on the answer rail.", "m8").apply {
                            project = ProjectNote(ProjectNoteKind.Reply)
                        },
                    )
                }
            }
        }
    }

    @Composable
    fun ThreadFlightFrames(shell: DesktopShell) {
        val c = Leash.colors
        val timestamps = listOf(
            "Start (t = 0.12 s)" to 0.12,
            "Middle (t = 0.36 s)" to 0.36,
            "Landing (t = 0.62 s)" to 0.62,
        )
        CompositionLocalProvider(LocalDesktopShell provides shell) {
            Column(
                Modifier.fillMaxSize().background(Desk.colors.canvas).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Text("Variant A Project Thread Flight — Controlled Clock Frames", style = DeskType.title3, color = c.textPrimary)
                for ((label, tSec) in timestamps) {
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .clip(ContinuousShape(10.dp))
                            .background(Desk.colors.sunkenBg)
                            .border(1.dp, Desk.colors.hairline, ContinuousShape(10.dp)),
                    ) {
                        // Left coordinator capsule & return card target + right task icon anchors
                        Row(Modifier.fillMaxSize().padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f).fillMaxHeight(), verticalArrangement = Arrangement.SpaceBetween) {
                                Text(label, style = DeskType.of(12f, androidx.compose.ui.text.font.FontWeight.SemiBold), color = c.textSecondary)
                                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                                    Box(
                                        Modifier
                                            .clip(ContinuousShape(10.dp))
                                            .background(c.accent.copy(alpha = 0.10f))
                                            .border(1.dp, c.accent.copy(alpha = 0.24f), ContinuousShape(10.dp))
                                            .padding(horizontal = 12.dp, vertical = 6.dp),
                                    ) {
                                        Text("Task Updates card target", style = DeskType.meta, color = c.accent)
                                    }
                                }
                                Box(
                                    Modifier
                                        .clip(ContinuousShape(99.dp))
                                        .background(c.panel)
                                        .border(1.dp, Desk.colors.cardBorder, ContinuousShape(99.dp))
                                        .padding(horizontal = 12.dp, vertical = 5.dp),
                                ) {
                                    Text("Live Telemetry Capsule", style = DeskType.meta, color = c.textSecondary)
                                }
                            }
                            Spacer(Modifier.width(120.dp))
                            Column(Modifier.width(260.dp).fillMaxHeight(), verticalArrangement = Arrangement.SpaceEvenly) {
                                Text("• Task 1 (Claude Code)", style = DeskType.trayBody, color = c.textPrimary)
                                Text("• Task 2 (Codex)", style = DeskType.trayBody, color = c.textPrimary)
                                Text("• Task 3 (Antigravity — returning)", style = DeskType.trayBody, color = c.textPrimary)
                            }
                        }
                        val out1 = remember { ProjectThreadFlight.outgoing(ThreadPoint(190f, 195f), ThreadPoint(780f, 52f), portrait = false, index = 0, count = 2) }
                        val out2 = remember { ProjectThreadFlight.outgoing(ThreadPoint(190f, 195f), ThreadPoint(780f, 118f), portrait = false, index = 1, count = 2) }
                        val ret1 = remember { ProjectThreadFlight.returning(ThreadPoint(780f, 185f), ThreadPoint(660f, 120f), portrait = false, index = 0, count = 1) }
                        DesktopProjectThreadStaticCanvas(
                            flights = listOf(
                                Triple(out1, c.agentClaude, tSec),
                                Triple(out2, c.agentCodex, (tSec - 0.09).coerceAtLeast(0.0)),
                                Triple(ret1, c.agentAgy, tSec),
                            ),
                        )
                    }
                }
            }
        }
    }
}
