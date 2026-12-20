package dev.leash.personal.desktop.app

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.window.FrameWindowScope
import androidx.compose.ui.window.MenuBar
import androidx.compose.ui.window.MenuScope
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.cmd_actual_size
import dev.leash.personal.desktop.res.cmd_back
import dev.leash.personal.desktop.res.cmd_bigger_text
import dev.leash.personal.desktop.res.cmd_browse_files
import dev.leash.personal.desktop.res.cmd_daily_receipt
import dev.leash.personal.desktop.res.cmd_dock_bottom
import dev.leash.personal.desktop.res.cmd_dock_right
import dev.leash.personal.desktop.res.cmd_forward
import dev.leash.personal.desktop.res.cmd_hide_sidebar
import dev.leash.personal.desktop.res.cmd_hide_split_panel
import dev.leash.personal.desktop.res.cmd_home
import dev.leash.personal.desktop.res.cmd_new_conversation
import dev.leash.personal.desktop.res.cmd_new_schedule
import dev.leash.personal.desktop.res.cmd_new_thread
import dev.leash.personal.desktop.res.cmd_next_pending
import dev.leash.personal.desktop.res.cmd_parallel_race
import dev.leash.personal.desktop.res.cmd_pin_pill
import dev.leash.personal.desktop.res.cmd_quick_jump
import dev.leash.personal.desktop.res.cmd_quit
import dev.leash.personal.desktop.res.cmd_quota
import dev.leash.personal.desktop.res.cmd_refresh
import dev.leash.personal.desktop.res.cmd_sample_team
import dev.leash.personal.desktop.res.cmd_schedules
import dev.leash.personal.desktop.res.cmd_settings
import dev.leash.personal.desktop.res.cmd_show_sidebar
import dev.leash.personal.desktop.res.cmd_show_split_panel
import dev.leash.personal.desktop.res.cmd_smaller_text
import dev.leash.personal.desktop.res.cmd_split_view
import dev.leash.personal.desktop.res.cmd_team
import dev.leash.personal.desktop.res.cmd_usage
import dev.leash.personal.desktop.res.cmd_voice_input
import dev.leash.personal.desktop.res.menu_file
import dev.leash.personal.desktop.res.menu_view
import dev.leash.personal.desktop.res.toast_all_caught_up
import dev.leash.personal.desktop.res.toast_pill_auto
import dev.leash.personal.desktop.res.toast_pill_pinned
import dev.leash.personal.desktop.res.toast_synced
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.ui.design.LeashIcons
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.PushPin
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString
import org.jetbrains.compose.resources.stringResource

/**
 * The app's commands and their shortcuts (ios LeashCommands, ⌘ → Ctrl): one table for the menu bar, the quick switcher's
 * action rows and the keycaps that teach them. [key] null: no shortcut. No Ctrl+Alt: on Windows that is AltGr, which types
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
    AmbientPill(Key.P, "P", shift = true),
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
}

/** Runs [cmd] as the menu bar and the quick switcher do. */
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
        ShellCommand.Back -> nav.goBack()
        ShellCommand.Forward -> nav.goForward()
        ShellCommand.NextPending -> {
            showWindow()
            val board = team.board(model.state.value)
            if (nav.jumpToNextPending(model.state.value, board) == PendingJump.Nothing) {
                scope.launch { DesktopToasts.show(getString(Res.string.toast_all_caught_up), LeashIcons.doneFilled, ToastTint.Success) }
            }
        }
        ShellCommand.Quota -> { showWindow(); nav.showQuota = true }
        ShellCommand.Usage -> { showWindow(); nav.openUsage() }
        ShellCommand.DailyReceipt -> { showWindow(); nav.showDailyReceipt = true }
        ShellCommand.AmbientPill -> {
            val pinned = ambientPill.togglePinned()
            scope.launch {
                DesktopToasts.show(
                    getString(if (pinned) Res.string.toast_pill_pinned else Res.string.toast_pill_auto),
                    if (pinned) Icons.Rounded.PushPin else LeashIcons.sparkles,
                )
            }
        }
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

/** The window's menu bar (ios LeashCommands): File, and View with the workspace, navigation and text size. */
@Composable
fun FrameWindowScope.DesktopMenuBar(shell: DesktopShell) {
    val nav = shell.navigation
    val state by shell.model.state.collectAsState()
    MenuBar {
        Menu(stringResource(Res.string.menu_file), mnemonic = 'F') {
            item(shell, ShellCommand.NewConversation, stringResource(Res.string.cmd_new_conversation))
            item(shell, ShellCommand.ParallelRace, stringResource(Res.string.cmd_parallel_race))
            item(shell, ShellCommand.NewThread, stringResource(Res.string.cmd_new_thread))
            item(shell, ShellCommand.NewSchedule, stringResource(Res.string.cmd_new_schedule))
            Separator()
            item(shell, ShellCommand.QuickJump, stringResource(Res.string.cmd_quick_jump))
            item(shell, ShellCommand.VoiceInput, stringResource(Res.string.cmd_voice_input))
            Separator()
            item(shell, ShellCommand.Settings, stringResource(Res.string.cmd_settings))
            Separator()
            item(shell, ShellCommand.Quit, stringResource(Res.string.cmd_quit))
        }
        Menu(stringResource(Res.string.menu_view), mnemonic = 'V') {
            item(shell, ShellCommand.ToggleSidebar, stringResource(if (shell.sidebarHidden) Res.string.cmd_show_sidebar else Res.string.cmd_hide_sidebar))
            item(shell, ShellCommand.ToggleInspector, stringResource(if (nav.showInspector) Res.string.cmd_hide_split_panel else Res.string.cmd_show_split_panel))
            item(shell, ShellCommand.DockPanel, stringResource(if (nav.effectiveInspectorPlacement == InspectorPlacement.Bottom) Res.string.cmd_dock_right else Res.string.cmd_dock_bottom))
            item(shell, ShellCommand.SplitView, stringResource(Res.string.cmd_split_view))
            item(shell, ShellCommand.BrowseFiles, stringResource(Res.string.cmd_browse_files))
            Separator()
            item(shell, ShellCommand.Back, stringResource(Res.string.cmd_back), enabled = nav.canGoBack)
            item(shell, ShellCommand.Forward, stringResource(Res.string.cmd_forward), enabled = nav.canGoForward)
            Separator()
            item(shell, ShellCommand.NextPending, stringResource(Res.string.cmd_next_pending))
            item(shell, ShellCommand.Quota, stringResource(Res.string.cmd_quota))
            item(shell, ShellCommand.Usage, stringResource(Res.string.cmd_usage))
            item(shell, ShellCommand.DailyReceipt, stringResource(Res.string.cmd_daily_receipt))
            item(shell, ShellCommand.AmbientPill, stringResource(Res.string.cmd_pin_pill))
            item(shell, ShellCommand.Refresh, stringResource(Res.string.cmd_refresh))
            Separator()
            item(shell, ShellCommand.Team, stringResource(Res.string.cmd_team))
            item(shell, ShellCommand.Schedules, stringResource(Res.string.cmd_schedules))
            item(shell, ShellCommand.Home, stringResource(Res.string.cmd_home))
            CheckboxItem(stringResource(Res.string.cmd_sample_team), checked = state.teamSampleBoard, onCheckedChange = { shell.run(ShellCommand.SampleTeamBoard) })
            Separator()
            item(shell, ShellCommand.BiggerText, stringResource(Res.string.cmd_bigger_text))
            item(shell, ShellCommand.SmallerText, stringResource(Res.string.cmd_smaller_text))
            item(shell, ShellCommand.ActualSize, stringResource(Res.string.cmd_actual_size))
        }
    }
}

@Composable
private fun MenuScope.item(shell: DesktopShell, cmd: ShellCommand, text: String, enabled: Boolean = true) =
    Item(text, enabled = enabled, shortcut = cmd.shortcut, onClick = { shell.run(cmd) })
