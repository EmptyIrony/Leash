package dev.leash.personal.desktop.overlays

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ReceiptLong
import androidx.compose.material.icons.outlined.AddComment
import androidx.compose.material.icons.outlined.EditCalendar
import androidx.compose.material.icons.outlined.HorizontalSplit
import androidx.compose.material.icons.outlined.VerticalSplit
import androidx.compose.material.icons.automirrored.outlined.ViewSidebar
import androidx.compose.material.icons.rounded.BarChart
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.PushPin
import androidx.compose.material.icons.rounded.TextIncrease
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.folderShown
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.InspectorPlacement
import dev.leash.personal.desktop.app.ShellCommand
import dev.leash.personal.desktop.app.run
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.conversation_untitled
import dev.leash.personal.desktop.res.qa_dock_bottom
import dev.leash.personal.desktop.res.qa_dock_right
import dev.leash.personal.desktop.res.qa_dock_sub
import dev.leash.personal.desktop.res.qa_files
import dev.leash.personal.desktop.res.qa_files_sub
import dev.leash.personal.desktop.res.qa_ignition
import dev.leash.personal.desktop.res.qa_ignition_sub
import dev.leash.personal.desktop.res.qa_inspector_hide
import dev.leash.personal.desktop.res.qa_inspector_show
import dev.leash.personal.desktop.res.qa_inspector_sub
import dev.leash.personal.desktop.res.qa_new_chat
import dev.leash.personal.desktop.res.qa_new_chat_sub
import dev.leash.personal.desktop.res.qa_new_schedule
import dev.leash.personal.desktop.res.qa_new_schedule_sub
import dev.leash.personal.desktop.res.qa_new_thread
import dev.leash.personal.desktop.res.qa_new_thread_sub
import dev.leash.personal.desktop.res.qa_next_approval
import dev.leash.personal.desktop.res.qa_pill_auto
import dev.leash.personal.desktop.res.qa_pill_pin
import dev.leash.personal.desktop.res.qa_pill_sub
import dev.leash.personal.desktop.res.qa_quota
import dev.leash.personal.desktop.res.qa_quota_sub
import dev.leash.personal.desktop.res.qa_race
import dev.leash.personal.desktop.res.qa_race_sub
import dev.leash.personal.desktop.res.qa_receipt
import dev.leash.personal.desktop.res.qa_receipt_sub
import dev.leash.personal.desktop.res.qa_refresh
import dev.leash.personal.desktop.res.qa_refresh_sub
import dev.leash.personal.desktop.res.qa_schedules
import dev.leash.personal.desktop.res.qa_schedules_sub
import dev.leash.personal.desktop.res.qa_settings
import dev.leash.personal.desktop.res.qa_settings_sub
import dev.leash.personal.desktop.res.qa_split
import dev.leash.personal.desktop.res.qa_split_sub_bottom
import dev.leash.personal.desktop.res.qa_split_sub_side
import dev.leash.personal.desktop.res.qa_team
import dev.leash.personal.desktop.res.qa_team_sub
import dev.leash.personal.desktop.res.qa_usage
import dev.leash.personal.desktop.res.qa_usage_sub
import dev.leash.personal.desktop.res.qa_voice
import dev.leash.personal.desktop.res.qa_voice_sub
import dev.leash.personal.desktop.res.qa_zoom_in
import dev.leash.personal.desktop.res.qa_zoom_in_sub
import dev.leash.personal.desktop.res.qa_zoom_reset
import dev.leash.personal.desktop.res.qa_zoom_reset_sub
import dev.leash.personal.desktop.res.qs_needs_you
import dev.leash.personal.desktop.res.qs_team_thread
import dev.leash.personal.desktop.res.qs_thread
import dev.leash.personal.desktop.res.qs_working
import dev.leash.personal.desktop.sidebar.relativeAgeText
import dev.leash.personal.desktop.ui.Desk
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.list.QuickJump
import org.jetbrains.compose.resources.stringResource

/**
 * One command in the quick switcher (ios MacQuickSwitcher.ActionItem): its words, glyph and tint, the [command] whose shortcut
 * its keycap shows, and what it does. [keywords] are search words only, never shown.
 */
class SwitcherAction(
    val id: String,
    val command: ShellCommand?,
    val title: String,
    val subtitle: String,
    val icon: ImageVector,
    val tint: Color,
    val keywords: String,
    val run: () -> Unit,
) {
    val searchText: String get() = "$title $subtitle $keywords"
}

/** The switcher's commands in the Mac's order; with a request waiting, "Jump to Pending Approval" comes first. */
@Composable
internal fun switcherActions(shell: DesktopShell, state: AppState, onOpenQuota: () -> Unit): List<SwitcherAction> {
    val nav = shell.navigation
    val c = Leash.colors
    val bottom = nav.effectiveInspectorPlacement == InspectorPlacement.Bottom
    val list = mutableListOf(
        SwitcherAction(
            "new-chat", ShellCommand.NewConversation, stringResource(Res.string.qa_new_chat),
            stringResource(Res.string.qa_new_chat_sub),
            LeashIcons.squareAndPencil, c.accent, "new chat conversation create start",
        ) { shell.run(ShellCommand.NewConversation) },
        SwitcherAction(
            "voice-input", ShellCommand.VoiceInput, stringResource(Res.string.qa_voice),
            stringResource(Res.string.qa_voice_sub),
            Icons.Rounded.Mic, c.danger, "voice mic speech dictate 语音 麦克风",
        ) { shell.run(ShellCommand.VoiceInput) },
        SwitcherAction(
            "dual-split", ShellCommand.SplitView, stringResource(Res.string.qa_split),
            stringResource(if (bottom) Res.string.qa_split_sub_bottom else Res.string.qa_split_sub_side),
            if (bottom) Icons.Outlined.HorizontalSplit else Icons.Outlined.VerticalSplit, c.accent, "split dual two chat portrait bottom top 上下 分屏 双屏",
        ) { shell.run(ShellCommand.SplitView) },
        SwitcherAction(
            "switch-split-dock", ShellCommand.DockPanel, stringResource(if (bottom) Res.string.qa_dock_right else Res.string.qa_dock_bottom),
            stringResource(Res.string.qa_dock_sub),
            if (bottom) Icons.Outlined.VerticalSplit else Icons.Outlined.HorizontalSplit, c.textSecondary, "dock bottom right portrait landscape layout 上下 左右 分屏",
        ) { shell.run(ShellCommand.DockPanel) },
        SwitcherAction(
            "toggle-inspector", ShellCommand.ToggleInspector, stringResource(if (nav.showInspector) Res.string.qa_inspector_hide else Res.string.qa_inspector_show),
            stringResource(Res.string.qa_inspector_sub),
            Icons.AutoMirrored.Outlined.ViewSidebar, c.accent, "inspector sidebar right panel files diff telemetry context",
        ) { shell.run(ShellCommand.ToggleInspector) },
        SwitcherAction(
            "browse-files", ShellCommand.BrowseFiles, stringResource(Res.string.qa_files),
            stringResource(Res.string.qa_files_sub),
            LeashIcons.folder, c.accent, "files folder explorer tree project browse",
        ) { shell.run(ShellCommand.BrowseFiles) },
        SwitcherAction(
            "team-board", ShellCommand.Team, stringResource(Res.string.qa_team),
            stringResource(Res.string.qa_team_sub),
            Icons.Rounded.Groups, c.agentTint("agy"), "team board orbit agents threads",
        ) { shell.run(ShellCommand.Team) },
        SwitcherAction(
            "quota", ShellCommand.Quota, stringResource(Res.string.qa_quota),
            stringResource(Res.string.qa_quota_sub),
            LeashIcons.effort, c.success, "quota usage capacity limit tokens",
        ) { onOpenQuota() },
        SwitcherAction(
            "usage", ShellCommand.Usage, stringResource(Res.string.qa_usage),
            stringResource(Res.string.qa_usage_sub),
            Icons.Rounded.BarChart, c.accent, "usage cost usd dollar tokens spend billing chart",
        ) { shell.run(ShellCommand.Usage) },
        SwitcherAction(
            "daily-receipt", ShellCommand.DailyReceipt, stringResource(Res.string.qa_receipt),
            stringResource(Res.string.qa_receipt_sub),
            Icons.AutoMirrored.Outlined.ReceiptLong, c.success, "receipt debrief card trophy summary share daily 战报 收据",
        ) { shell.run(ShellCommand.DailyReceipt) },
        SwitcherAction(
            "parallel-race", ShellCommand.ParallelRace, stringResource(Res.string.qa_race),
            stringResource(Res.string.qa_race_sub),
            LeashIcons.raceFlag, c.agentTint("codex"), "race arena compare parallel split multi agent 赛跑 对比",
        ) { shell.run(ShellCommand.ParallelRace) },
        SwitcherAction(
            "ambient-pill", ShellCommand.AmbientPill, stringResource(if (shell.ambientPill.alwaysShow) Res.string.qa_pill_auto else Res.string.qa_pill_pin),
            stringResource(Res.string.qa_pill_sub),
            Icons.Rounded.PushPin, c.running, "pill notch floating ambient capsule hud 胶囊 悬浮",
        ) { shell.run(ShellCommand.AmbientPill) },
        SwitcherAction(
            "replay-ignition", ShellCommand.ReplayIgnition, stringResource(Res.string.qa_ignition),
            stringResource(Res.string.qa_ignition_sub),
            LeashIcons.sparkles, c.accent, "ignition boot startup animation ritual 开机 动画",
        ) { shell.run(ShellCommand.ReplayIgnition) },
        SwitcherAction(
            "schedules", ShellCommand.Schedules, stringResource(Res.string.qa_schedules),
            stringResource(Res.string.qa_schedules_sub),
            LeashIcons.queued, c.running, "schedule cron timer automation",
        ) { shell.run(ShellCommand.Schedules) },
        SwitcherAction(
            "settings", ShellCommand.Settings, stringResource(Res.string.qa_settings),
            stringResource(Res.string.qa_settings_sub),
            LeashIcons.settings, c.textSecondary, "settings preferences pair bridge token notifications",
        ) { shell.run(ShellCommand.Settings) },
        SwitcherAction(
            "new-thread", ShellCommand.NewThread, stringResource(Res.string.qa_new_thread),
            stringResource(Res.string.qa_new_thread_sub),
            Icons.Outlined.AddComment, c.agentTint("claude"), "new thread team handoff relay",
        ) { shell.run(ShellCommand.NewThread) },
        SwitcherAction(
            "new-schedule", ShellCommand.NewSchedule, stringResource(Res.string.qa_new_schedule),
            stringResource(Res.string.qa_new_schedule_sub),
            Icons.Outlined.EditCalendar, c.agentTint("codex"), "new schedule cron recurring",
        ) { shell.run(ShellCommand.NewSchedule) },
        SwitcherAction(
            "refresh", ShellCommand.Refresh, stringResource(Res.string.qa_refresh),
            stringResource(Res.string.qa_refresh_sub),
            LeashIcons.refresh, c.textSecondary, "refresh reload sync",
        ) { shell.run(ShellCommand.Refresh) },
        SwitcherAction(
            "zoom-in", ShellCommand.BiggerText, stringResource(Res.string.qa_zoom_in),
            stringResource(Res.string.qa_zoom_in_sub),
            Icons.Rounded.TextIncrease, c.textSecondary, "zoom font bigger larger text",
        ) { shell.run(ShellCommand.BiggerText) },
        SwitcherAction(
            "zoom-reset", ShellCommand.ActualSize, stringResource(Res.string.qa_zoom_reset),
            stringResource(Res.string.qa_zoom_reset_sub),
            LeashIcons.selectText, c.textSecondary, "zoom font reset actual size",
        ) { shell.run(ShellCommand.ActualSize) },
    )
    val pending = state.pending.values.sortedBy { it.key }.firstOrNull()
    val sid = pending?.sessionId
    if (pending != null && sid != null) {
        list.add(
            0,
            SwitcherAction(
                "next-approval", ShellCommand.NextPending, stringResource(Res.string.qa_next_approval), pending.toolTitle.orEmpty(),
                LeashIcons.needsYou, c.attention, "approval attention pending permission question",
            ) { nav.select(sid) },
        )
    }
    return list
}

/** A result row (ios MacQuickSwitcher+Rows): glyph tile, title and detail, and a trailing age, tag or keycap. */
@Composable
internal fun SwitcherRow(
    entry: QuickJump.Entry,
    selected: Boolean,
    actions: List<SwitcherAction>,
    board: TeamBoard,
    state: AppState,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    val tile = ContinuousShape(6.dp)
    val rowShape = ContinuousShape(10.dp)
    val titleStyle = DeskType.of(13.5f, if (selected) FontWeight.SemiBold else FontWeight.Medium)
    val detailStyle = DeskType.of(11.5f)
    Row(
        modifier.fillMaxWidth()
            .background(if (selected) Desk.colors.selectedBg else Color.Transparent, rowShape)
            .padding(horizontal = 10.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(11.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        when (val k = entry.kind) {
            is QuickJump.Kind.Session -> {
                val s = k.session
                Box(Modifier.size(24.dp).background(c.bgSunken, tile), contentAlignment = Alignment.Center) { AgentIcon(s.agent, 18.dp) }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            s.displayTitle ?: stringResource(Res.string.conversation_untitled, s.shortId),
                            style = titleStyle, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (s.pendingCount > 0) Tag(stringResource(Res.string.qs_needs_you), c.attention)
                        else if (s.running) Tag(stringResource(Res.string.qs_working), c.running)
                    }
                    Text(
                        state.agentLabel(s.agent) + " · " + state.folderShown(s),
                        style = detailStyle, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.MiddleEllipsis,
                    )
                }
                Spacer(Modifier.width(8.dp))
                s.updatedAtMs?.let { Text(relativeAgeText(it), style = DeskType.of(11f), color = c.textTertiary, maxLines = 1) }
            }
            is QuickJump.Kind.Thread -> {
                val t = k.thread
                Box(Modifier.size(24.dp).background(c.accent.copy(alpha = 0.12f), tile), contentAlignment = Alignment.Center) {
                    Icon(LeashIcons.subagent, null, Modifier.size(13.dp), tint = c.accent)
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(t.label, style = titleStyle, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Text(stringResource(Res.string.qs_team_thread, board.name(t.holder)), style = detailStyle, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Spacer(Modifier.width(8.dp))
                Text(
                    stringResource(Res.string.qs_thread),
                    style = DeskType.of(10.5f, FontWeight.Medium),
                    color = c.accent,
                    modifier = Modifier.background(c.accent.copy(alpha = 0.10f), LeashShapes.capsule).padding(horizontal = 6.dp, vertical = 2.dp),
                )
            }
            is QuickJump.Kind.Act -> {
                val a = actions.firstOrNull { it.id == k.actionId } ?: return@Row
                Box(Modifier.size(24.dp).background(a.tint.copy(alpha = 0.12f), tile), contentAlignment = Alignment.Center) {
                    Icon(a.icon, null, Modifier.size(14.dp), tint = a.tint)
                }
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(a.title, style = titleStyle, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (a.subtitle.isNotEmpty()) Text(a.subtitle, style = detailStyle, color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                Spacer(Modifier.width(8.dp))
                a.command?.shortcutLabel?.let { label ->
                    val cap = ContinuousShape(5.dp)
                    Text(
                        label,
                        style = DeskType.of(11f, FontWeight.Medium, mono = true),
                        color = c.textSecondary,
                        modifier = Modifier.background(c.bgSunken, cap).border(1.dp, Desk.colors.hairline, cap).padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun Tag(text: String, tint: Color) {
    Text(
        text,
        style = DeskType.of(10.5f, FontWeight.SemiBold),
        color = tint,
        maxLines = 1,
        modifier = Modifier.background(tint.copy(alpha = 0.14f), LeashShapes.capsule).padding(horizontal = 6.dp, vertical = 1.dp),
    )
}
