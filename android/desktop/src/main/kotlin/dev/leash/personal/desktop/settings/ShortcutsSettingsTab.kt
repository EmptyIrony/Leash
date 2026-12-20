package dev.leash.personal.desktop.settings

import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import org.jetbrains.compose.resources.StringResource
import org.jetbrains.compose.resources.stringResource
import dev.leash.personal.desktop.app.ShellCommand
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.set_sc_back_forward
import dev.leash.personal.desktop.res.set_sc_browse
import dev.leash.personal.desktop.res.set_sc_composer
import dev.leash.personal.desktop.res.set_sc_dual
import dev.leash.personal.desktop.res.set_sc_nav
import dev.leash.personal.desktop.res.set_sc_new_conv
import dev.leash.personal.desktop.res.set_sc_new_schedule
import dev.leash.personal.desktop.res.set_sc_new_thread
import dev.leash.personal.desktop.res.set_sc_newline
import dev.leash.personal.desktop.res.set_sc_next_pending
import dev.leash.personal.desktop.res.set_sc_paste
import dev.leash.personal.desktop.res.set_sc_quick_jump
import dev.leash.personal.desktop.res.set_sc_quota
import dev.leash.personal.desktop.res.set_sc_refresh
import dev.leash.personal.desktop.res.set_sc_schedules
import dev.leash.personal.desktop.res.set_sc_send
import dev.leash.personal.desktop.res.set_sc_stop
import dev.leash.personal.desktop.res.set_sc_switch_split
import dev.leash.personal.desktop.res.set_sc_team
import dev.leash.personal.desktop.res.set_sc_text_size
import dev.leash.personal.desktop.res.set_sc_toggle_split
import dev.leash.personal.desktop.res.set_sc_voice
import dev.leash.personal.desktop.ui.Keycap

private const val OR = "  /  "

/** The keys of [cmds] as Windows prints them, "Ctrl+[  /  Ctrl+]". */
private fun keys(vararg cmds: ShellCommand): String = cmds.mapNotNull { it.shortcutLabel }.joinToString(OR)

/** The shortcut list (ios MacShortcutsSettingsTab), keyed from the menu's own shortcuts so the two cannot drift. */
private val navigation: List<Pair<String, StringResource>> = listOf(
    keys(ShellCommand.QuickJump) to Res.string.set_sc_quick_jump,
    keys(ShellCommand.ToggleInspector) to Res.string.set_sc_toggle_split,
    keys(ShellCommand.DockPanel) to Res.string.set_sc_switch_split,
    keys(ShellCommand.SplitView) to Res.string.set_sc_dual,
    keys(ShellCommand.BrowseFiles) to Res.string.set_sc_browse,
    keys(ShellCommand.NewConversation) to Res.string.set_sc_new_conv,
    keys(ShellCommand.NewThread) to Res.string.set_sc_new_thread,
    keys(ShellCommand.NewSchedule) to Res.string.set_sc_new_schedule,
    keys(ShellCommand.Back, ShellCommand.Forward) to Res.string.set_sc_back_forward,
    keys(ShellCommand.NextPending) to Res.string.set_sc_next_pending,
    keys(ShellCommand.Team) to Res.string.set_sc_team,
    keys(ShellCommand.Schedules) to Res.string.set_sc_schedules,
    keys(ShellCommand.Quota) to Res.string.set_sc_quota,
    keys(ShellCommand.Refresh) to Res.string.set_sc_refresh,
)

// The composer's keys are its own (DesktopComposer), not menu commands.
private val composer: List<Pair<String, StringResource>> = listOf(
    "Enter" to Res.string.set_sc_send,
    "Shift+Enter" + OR + "Alt+Enter" to Res.string.set_sc_newline,
    keys(ShellCommand.VoiceInput) to Res.string.set_sc_voice,
    "Ctrl+." to Res.string.set_sc_stop,
    "Ctrl+V" to Res.string.set_sc_paste,
    keys(ShellCommand.BiggerText, ShellCommand.SmallerText, ShellCommand.ActualSize) to Res.string.set_sc_text_size,
)

@Composable
internal fun ShortcutsSettingsTab() {
    ShortcutSection(stringResource(Res.string.set_sc_nav), navigation)
    ShortcutSection(stringResource(Res.string.set_sc_composer), composer)
}

@Composable
private fun ShortcutSection(title: String, rows: List<Pair<String, StringResource>>) {
    FormSection(title) {
        rows.forEachIndexed { i, (key, label) ->
            if (i > 0) FormDivider()
            FormRow(stringResource(label)) { Keycap(key) }
        }
    }
}
