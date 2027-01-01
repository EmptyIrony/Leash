package dev.leash.personal.desktop.app

import androidx.compose.runtime.Composable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.key.KeyEvent
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.unit.dp
import dev.leash.personal.desktop.res.shell_more_help
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.ToolbarIconButton
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.input.key.Key
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.cmd_actual_size
import dev.leash.personal.desktop.res.cmd_bigger_text
import dev.leash.personal.desktop.res.cmd_new_conversation
import dev.leash.personal.desktop.res.cmd_new_schedule
import dev.leash.personal.desktop.res.cmd_new_thread
import dev.leash.personal.desktop.res.cmd_parallel_race
import dev.leash.personal.desktop.res.cmd_quick_jump
import dev.leash.personal.desktop.res.cmd_quit
import dev.leash.personal.desktop.res.cmd_sample_team
import dev.leash.personal.desktop.res.cmd_settings
import dev.leash.personal.desktop.res.cmd_smaller_text
import dev.leash.personal.desktop.res.toast_all_caught_up
import dev.leash.personal.desktop.res.toast_synced
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.ui.design.LeashIcons
import androidx.compose.material.icons.Icons
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString
import org.jetbrains.compose.resources.stringResource

/**
 * The app's commands and their shortcuts (ios LeashCommands, ⌘ → Ctrl): one table for the window's shortcuts, the "…"
 * menu, the quick switcher's action rows and the keycaps that teach them. [key] null: no shortcut. No Ctrl+Alt: on Windows that is AltGr, which types
 * letters on many layouts, so the Mac's ⌥⌘ shortcuts take Windows' own conventions instead (Ctrl+B for the sidebar).
 */
enum class ShellCommand(val key: Key?, val keyLabel: String = "", val shift: Boolean = false) {
    NewConversation(Key.N, "N"),
    ParallelRace(Key.E, "E", shift = true),
    NewThread(Key.N, "N", shift = true),
    NewSchedule(Key.O, "O", shift = true),
    QuickJump(Key.K, "K"),
    VoiceInput(Key.M, "M", shift = true),
    Settings(Key.Comma, ","),
    Quit(Key.Q, "Q"),
    ToggleSidebar(Key.B, "B"),
    ToggleInspector(Key.B, "B", shift = true),
    DockPanel(Key.L, "L", shift = true),
    SplitView(Key.Backslash, "\\", shift = true),
    // not Ctrl+Shift+F: Microsoft Pinyin keeps that for its simplified/traditional switch
    BrowseFiles(Key.P, "P"),
    Back(Key.LeftBracket, "["),
    Forward(Key.RightBracket, "]"),
    NextPending(Key.U, "U", shift = true),
    Quota(Key.Q, "Q", shift = true),
    Usage(Key.Y, "Y", shift = true),
    DailyReceipt(Key.D, "D", shift = true),
    Refresh(Key.R, "R"),
    // not the Mac's Ctrl+Shift+0: Windows keeps that for switching keyboard layouts
    Team(Key.T, "T", shift = true),
    Schedules(Key.Nine, "9", shift = true),
    Home(null),
    SampleTeamBoard(null),
    BiggerText(Key.Equals, "="),
    SmallerText(Key.Minus, "-"),
    ActualSize(Key.Zero, "0"),
    ReplayIgnition(null);

    /** Every shortcut holds Ctrl. */
    val shortcut: androidx.compose.ui.input.key.KeyShortcut?
        get() = key?.let { androidx.compose.ui.input.key.KeyShortcut(it, ctrl = true, shift = shift) }

    /** "Ctrl+Shift+E": key names as Windows prints them. */
    val shortcutLabel: String?
        get() = if (key == null) null else buildString {
            append("Ctrl+")
            if (shift) append("Shift+")
            append(keyLabel)
        }

    companion object {
        /**
         * The command a shortcut names: Ctrl held, Shift as the table says, never Alt (Ctrl+Alt is AltGr, which types
         * letters). Null when no command takes it.
         */
        fun forShortcut(key: Key, ctrl: Boolean, shift: Boolean, alt: Boolean): ShellCommand? =
            if (!ctrl || alt) null else entries.firstOrNull { it.key == key && it.shift == shift }
    }
}

/** Runs [cmd] for a shortcut, the "…" menu and the quick switcher. */
fun DesktopShell.run(cmd: ShellCommand) {
    val nav = navigation
    when (cmd) {
        ShellCommand.NewConversation -> { showWindow(); nav.showNew = true }
        ShellCommand.ParallelRace -> { showWindow(); nav.parallelRacePrompt = ""; nav.showParallelRace = true }
        ShellCommand.NewThread -> { showWindow(); nav.openTeamNew(TeamNewRequest.Thread) }
        ShellCommand.NewSchedule -> { showWindow(); nav.openTeamNew(TeamNewRequest.Schedule) }
        ShellCommand.QuickJump -> { showWindow(); nav.showQuickSwitcher = !nav.showQuickSwitcher }
        ShellCommand.VoiceInput -> { showWindow(); nav.voiceToggleTick++ }
        ShellCommand.Settings -> openSettings()
        ShellCommand.Quit -> quit()
        ShellCommand.ToggleSidebar -> sidebarHidden = !sidebarHidden
        ShellCommand.ToggleInspector -> nav.showInspector = !nav.showInspector
        ShellCommand.DockPanel -> nav.toggleInspectorDockPosition()
        ShellCommand.SplitView -> nav.openSplitView()
        ShellCommand.BrowseFiles -> nav.browseFiles()
        ShellCommand.Back -> goBack()
        ShellCommand.Forward -> nav.goForward()
        ShellCommand.NextPending -> {
            showWindow()
            val board = team.board(model.state.value)
            if (nav.jumpToNextPending(model.state.value, board) { pid, tid -> projectDrafts(pid).openTask(tid) } == PendingJump.Nothing) {
                scope.launch { DesktopToasts.show(getString(Res.string.toast_all_caught_up), LeashIcons.doneFilled, ToastTint.Success) }
            } else {
                leaveReport()
            }
        }
        ShellCommand.Quota -> { showWindow(); nav.showQuota = true }
        ShellCommand.Usage -> { showWindow(); nav.openUsage() }
        ShellCommand.DailyReceipt -> { showWindow(); nav.showDailyReceipt = true }
        ShellCommand.Refresh -> scope.launch {
            model.refreshSessions()
            model.refreshQuota(force = true)
            DesktopToasts.show(getString(Res.string.toast_synced), LeashIcons.refresh)
        }
        ShellCommand.Team -> { showWindow(); nav.openTeam(TeamTab.Board) }
        ShellCommand.Schedules -> { showWindow(); nav.openTeam(TeamTab.Schedules) }
        ShellCommand.Home -> { showWindow(); nav.select(null) }
        ShellCommand.SampleTeamBoard -> {
            val on = !model.state.value.teamSampleBoard
            model.setTeamSampleBoard(on)
            if (on) { showWindow(); nav.selection = DesktopNavigation.TEAM_TAG }
        }
        ShellCommand.BiggerText -> textScale.zoomIn()
        ShellCommand.SmallerText -> textScale.zoomOut()
        ShellCommand.ActualSize -> textScale.reset()
        ShellCommand.ReplayIgnition -> nav.ignitionReplayTick++
    }
}

/**
 * The main window's shortcuts (ios LeashCommands' key equivalents): it runs after the focused view, so a field or list
 * that handles the key keeps it. Back and Forward only when there is somewhere to go.
 */
fun DesktopShell.runShortcut(e: KeyEvent): Boolean {
    if (e.type != KeyEventType.KeyDown || e.isMetaPressed) return false
    if (leavesReport(e)) return true
    val cmd = ShellCommand.forShortcut(e.key, e.isCtrlPressed, e.isShiftPressed, e.isAltPressed) ?: return false
    if (cmd == ShellCommand.Back && closeOverProject()) return true
    if (cmd == ShellCommand.Back && !canGoBack || cmd == ShellCommand.Forward && !navigation.canGoForward) return false
    run(cmd)
    return true
}

/**
 * Alt+Left closes what lies over a project, the topmost alone. Esc leaves its report, unless a file is shown over it: then the
 * key is the file's, as it is a sheet's.
 */
internal fun DesktopShell.leavesReport(e: KeyEvent): Boolean {
    if (e.type != KeyEventType.KeyDown || e.isCtrlPressed || e.isShiftPressed || e.isMetaPressed) return false
    return when {
        e.isAltPressed -> e.key == Key.DirectionLeft && closeOverProject()
        else -> e.key == Key.Escape && !fileOverProject && leaveReport()
    }
}

/**
 * The sidebar's "…" menu, where a Windows app keeps what the Mac's menu bar holds: creating, the switcher, Settings, the
 * sample board, text size and Quit. Every other command is in the quick switcher (Ctrl+K) and has its keycap there.
 */
@Composable
fun DesktopAppMenuButton(shell: DesktopShell) {
    val state by shell.model.state.collectAsState()
    var open by remember { mutableStateOf(false) }
    Box {
        ToolbarIconButton(Icons.Rounded.MoreHoriz, stringResource(Res.string.shell_more_help)) { open = true }
        LeashMenu(open, { open = false }) {
            val run = { cmd: ShellCommand -> open = false; shell.run(cmd) }
            CommandItem(ShellCommand.NewConversation, stringResource(Res.string.cmd_new_conversation), run)
            CommandItem(ShellCommand.ParallelRace, stringResource(Res.string.cmd_parallel_race), run)
            CommandItem(ShellCommand.NewThread, stringResource(Res.string.cmd_new_thread), run)
            CommandItem(ShellCommand.NewSchedule, stringResource(Res.string.cmd_new_schedule), run)
            LeashMenuDivider()
            CommandItem(ShellCommand.QuickJump, stringResource(Res.string.cmd_quick_jump), run)
            CommandItem(ShellCommand.Settings, stringResource(Res.string.cmd_settings), run)
            LeashMenuDivider()
            LeashMenuItem(stringResource(Res.string.cmd_sample_team), { run(ShellCommand.SampleTeamBoard) }, checkable = true, checked = state.teamSampleBoard)
            LeashMenuDivider()
            CommandItem(ShellCommand.BiggerText, stringResource(Res.string.cmd_bigger_text), run)
            CommandItem(ShellCommand.SmallerText, stringResource(Res.string.cmd_smaller_text), run)
            CommandItem(ShellCommand.ActualSize, stringResource(Res.string.cmd_actual_size), run)
            LeashMenuDivider()
            CommandItem(ShellCommand.Quit, stringResource(Res.string.cmd_quit), run)
        }
    }
}

/** A menu row with the command's keycap at its end, as a Windows menu prints it. */
@Composable
private fun CommandItem(cmd: ShellCommand, text: String, run: (ShellCommand) -> Unit) {
    val c = Leash.colors
    DropdownMenuItem(
        text = { Text(text, style = Leash.type.body, color = c.textPrimary) },
        onClick = { run(cmd) },
        trailingIcon = cmd.shortcutLabel?.let { label -> { Text(label, style = DeskType.of(11.5f), color = c.textTertiary, maxLines = 1) } },
        modifier = Modifier.padding(horizontal = 4.dp),
    )
}
