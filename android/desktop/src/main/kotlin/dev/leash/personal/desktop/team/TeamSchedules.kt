package dev.leash.personal.desktop.team

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CalendarMonth
import androidx.compose.material.icons.outlined.PauseCircle
import androidx.compose.material.icons.outlined.PlayCircle
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.intl.Locale
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Clock
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamRepeat
import dev.leash.personal.core.team.TeamSchedule
import dev.leash.personal.core.team.TeamScheduleEditor
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.team_desk_ahead_days
import dev.leash.personal.desktop.res.team_desk_ahead_hours
import dev.leash.personal.desktop.res.team_desk_ahead_minutes
import dev.leash.personal.desktop.res.team_desk_ahead_now
import dev.leash.personal.desktop.res.team_desk_ahead_tomorrow
import dev.leash.personal.desktop.res.team_desk_ahead_weeks
import dev.leash.personal.desktop.res.team_desk_delete_ellipsis
import dev.leash.personal.desktop.res.team_desk_edit_ellipsis
import dev.leash.personal.desktop.res.team_desk_last_dot
import dev.leash.personal.desktop.res.team_desk_last_thread
import dev.leash.personal.desktop.res.team_desk_never
import dev.leash.personal.desktop.res.team_desk_no_runs_for
import dev.leash.personal.desktop.res.team_desk_schedule_action
import dev.leash.personal.desktop.res.team_desk_schedule_footer
import dev.leash.personal.desktop.res.team_desk_schedules_empty_desc
import dev.leash.personal.desktop.res.team_desk_title_hint
import dev.leash.personal.desktop.ui.DeskRadius
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.desktop.ui.SheetSectionLabel
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.sheetSunken
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.LocalErrorText
import dev.leash.personal.ui.design.ContinuousShape
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.tabular
import dev.leash.personal.ui.list.RelativeAhead
import dev.leash.personal.ui.team.TeamStrings
import dev.leash.personal.ui.team.teamDefaultFolder
import dev.leash.personal.ui.team.teamFirstLine
import dev.leash.personal.ui.team.teamScheduleEditableTitle
import java.text.DateFormatSymbols
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.pluralStringResource
import org.jetbrains.compose.resources.stringResource

// Schedules (ios LeashMac Team/TeamSchedules): a thread one agent starts on its own at a time of day, kept and run by the
// bridge on its computer's clock. The Schedules tab lists them per agent; the sheet makes or changes one.

@Composable
private fun repeatText(r: TeamRepeat): String = when (r) {
    TeamRepeat.EveryDay -> TeamStrings.everyDay
    TeamRepeat.Weekdays -> TeamStrings.weekdays
    TeamRepeat.Weekends -> TeamStrings.weekends
    is TeamRepeat.Custom -> {
        val names = DateFormatSymbols.getInstance(java.util.Locale.forLanguageTag(Locale.current.toLanguageTag())).shortWeekdays // 1..7 (Sun..Sat)
        r.daysList.mapNotNull { names.getOrNull(it + 1)?.takeIf { n -> n.isNotEmpty() } }.joinToString(", ")
    }
}

@Composable
private fun whenText(s: TeamSchedule): String = repeatText(s.repeatRule) + " " + s.timeText(Locale.current.toLanguageTag())

/** A date and time the way the Mac's `.formatted(date: .abbreviated, time: .shortened)` says it. */
@Composable
internal fun deskDateTime(atMs: Long): String =
    DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).withLocale(java.util.Locale.forLanguageTag(Locale.current.toLanguageTag()))
        .format(Instant.ofEpochMilli(atMs).atZone(ZoneId.systemDefault()))

/** "in 5 min", "tomorrow" … for a schedule's next run. */
@Composable
internal fun relativeAheadText(atMs: Long, nowMs: Long = Clock.now()): String = when (val a = RelativeAhead.of(atMs, nowMs)) {
    RelativeAhead.Now -> stringResource(Res.string.team_desk_ahead_now)
    is RelativeAhead.Minutes -> pluralStringResource(Res.plurals.team_desk_ahead_minutes, a.n, a.n)
    is RelativeAhead.Hours -> pluralStringResource(Res.plurals.team_desk_ahead_hours, a.n, a.n)
    RelativeAhead.Tomorrow -> stringResource(Res.string.team_desk_ahead_tomorrow)
    is RelativeAhead.Days -> pluralStringResource(Res.plurals.team_desk_ahead_days, a.n, a.n)
    is RelativeAhead.Weeks -> pluralStringResource(Res.plurals.team_desk_ahead_weeks, a.n, a.n)
}

/** The Schedules tab: every agent's schedules in one overview, with Run Now, Pause / Resume, Edit and Delete. */
@Composable
internal fun TeamSchedulesTab(shell: DesktopShell, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String) {
    val c = Leash.colors
    var deleting by remember { mutableStateOf<TeamSchedule?>(null) }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp), verticalArrangement = Arrangement.spacedBy(18.dp)) {
        if (board.schedules.isEmpty()) {
            Column(Modifier.fillMaxWidth().padding(vertical = 64.dp), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Icon(Icons.Rounded.Schedule, null, Modifier.size(28.dp), tint = c.textTertiary)
                Text(TeamStrings.noSchedulesYet, style = DeskType.title3, color = c.textPrimary)
                Text(stringResource(Res.string.team_desk_schedules_empty_desc), style = DeskType.of(12.5f), color = c.textSecondary, modifier = Modifier.width(420.dp))
                Spacer(Modifier.height(4.dp))
                TeamButton(TeamStrings.newScheduleEllipsis, { ui.scheduleEditor = TeamScheduleEditor.New(board.members.firstOrNull()?.id) }, kind = TeamButtonKind.Prominent, large = true)
            }
        } else {
            for (m in board.members) {
                val items = board.schedulesOf(m.id)
                val shape = ContinuousShape(DeskRadius.card)
                Column(
                    Modifier.fillMaxWidth().background(c.bgSunken.copy(alpha = 0.55f), shape).border(1.dp, c.hairline, shape).padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                        AgentIcon(m.id, size = 18.dp)
                        Text(m.name, style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary)
                        if (items.isNotEmpty()) TeamCountPill(items.size, c.textSecondary, c.bgSunken)
                        Spacer(Modifier.weight(1f))
                        TeamButton(TeamStrings.add, { ui.scheduleEditor = TeamScheduleEditor.New(m.id) }, icon = LeashIcons.plus)
                    }
                    if (items.isEmpty()) {
                        Text(stringResource(Res.string.team_desk_no_runs_for, m.name), style = DeskType.of(12.5f), color = c.textTertiary, modifier = Modifier.padding(vertical = 6.dp, horizontal = 4.dp))
                    } else {
                        AdaptiveGrid(items.map { s -> @Composable { ScheduleCard(shell, s, board, ui, errorText, onDelete = { deleting = s }) } }, minimum = 320f, spacing = 10f)
                    }
                }
            }
        }
    }
    val d = deleting
    TeamConfirmDialog(
        visible = d != null,
        title = TeamStrings.deleteConfirmTitle(d?.title.orEmpty()),
        message = TeamStrings.deleteConfirmMsg,
        confirm = TeamStrings.deleteSchedule,
        destructive = true,
        onConfirm = { d?.let { s -> ui.act(shell, errorText) { deleteSchedule(s.id) } } },
        onDismiss = { deleting = null },
    )
}

@Composable
private fun ScheduleCard(shell: DesktopShell, s: TeamSchedule, board: TeamBoard, ui: TeamDeskUi, errorText: (Throwable) -> String, onDelete: () -> Unit) {
    val c = Leash.colors
    val shape = ContinuousShape(DeskRadius.row)
    var menu by remember { mutableStateOf(false) }
    val run = { ui.act(shell, errorText) { runSchedule(s.id) } }
    val toggle = { ui.act(shell, errorText) { setScheduleEnabled(s.id, !s.enabled) } }
    Box {
        Column(
            Modifier.fillMaxWidth()
                .pressable(scale = PressScale.Row) { ui.scheduleEditor = TeamScheduleEditor.Edit(s) }
                .onRightClick { menu = true }
                .background(c.bgRaised, shape)
                .border(1.dp, if (s.error != null) c.danger.copy(alpha = 0.45f) else c.hairline, shape)
                .deskHover(DeskRadius.row)
                .padding(12.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    if (s.error != null) LeashIcons.warning else if (s.enabled) Icons.Rounded.Schedule else Icons.Outlined.PauseCircle, null, Modifier.size(15.dp),
                    tint = if (s.error != null) c.danger else if (s.enabled) c.accent else c.textTertiary,
                )
                Text(s.title, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                if (s.starting) {
                    Spinner(size = 13.dp)
                } else {
                    Text(
                        whenText(s), style = DeskType.of(11.5f, FontWeight.Medium).tabular(), color = if (s.enabled) c.textSecondary else c.textTertiary,
                        modifier = Modifier.background(c.bgSunken, LeashShapes.capsule).padding(horizontal = 7.dp, vertical = 2.dp),
                    )
                }
            }
            if (s.text.isNotEmpty()) Text(s.text, style = DeskType.of(12f), color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
            s.error?.let { TeamErrorLine(it) }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                val next = s.nextMs
                Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (next != null && s.enabled) {
                        Icon(Icons.Outlined.CalendarMonth, null, Modifier.size(12.dp), tint = c.textTertiary)
                        Text(TeamStrings.nextRelative(relativeAheadText(next)), style = DeskType.of(11.5f), color = c.textTertiary, maxLines = 1)
                    } else if (!s.enabled) {
                        Text(TeamStrings.paused, style = DeskType.of(11.5f), color = c.textTertiary)
                    }
                    s.lastRunMs?.let { last ->
                        Text(stringResource(Res.string.team_desk_last_dot, deskDateTime(last)), style = DeskType.of(11.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
                val tid = s.lastThread
                if (tid != null && board.thread(tid) != null) TeamButton(stringResource(Res.string.team_desk_last_thread), { shell.navigation.openThread(tid) })
                TeamButton(TeamStrings.runNow, run, enabled = !s.starting)
                TeamButton(if (s.enabled) TeamStrings.pause else TeamStrings.resume, toggle)
            }
        }
        LeashMenu(menu, onDismiss = { menu = false }) {
            LeashMenuItem(TeamStrings.runNow, { menu = false; run() }, icon = Icons.Rounded.PlayArrow, enabled = !s.starting)
            LeashMenuItem(if (s.enabled) TeamStrings.pause else TeamStrings.resume, { menu = false; toggle() }, icon = if (s.enabled) Icons.Rounded.Pause else Icons.Outlined.PlayCircle)
            LeashMenuItem(stringResource(Res.string.team_desk_edit_ellipsis), { menu = false; ui.scheduleEditor = TeamScheduleEditor.Edit(s) }, icon = LeashIcons.edit)
            LeashMenuDivider()
            LeashMenuItem(stringResource(Res.string.team_desk_delete_ellipsis), { menu = false; onDelete() }, icon = LeashIcons.delete, destructive = true)
        }
    }
}

/** A dropdown button over a list of choices (the Mac's Picker in a form). */
@Composable
internal fun <T> TeamPicker(value: T, options: List<T>, label: @Composable (T) -> String, onPick: (T) -> Unit, modifier: Modifier = Modifier, leading: (@Composable (T) -> Unit)? = null) {
    val c = Leash.colors
    var open by remember { mutableStateOf(false) }
    Box(modifier) {
        Row(
            Modifier.height(30.dp).pressable(scale = PressScale.Compact) { open = true }.sheetSunken().deskHover(DeskRadius.inset).padding(horizontal = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            leading?.invoke(value)
            Text(label(value), style = DeskType.of(13f).tabular(), color = c.textPrimary, maxLines = 1)
            Icon(LeashIcons.chevronDown, null, Modifier.size(13.dp), tint = c.textSecondary)
        }
        LeashMenu(open, onDismiss = { open = false }, modifier = Modifier.heightIn(max = 320.dp)) {
            for (o in options) LeashMenuItem(label(o), { open = false; onPick(o) }, checkable = true, checked = o == value)
        }
    }
}

/** One labelled row of a sheet's form. */
@Composable
internal fun TeamFormRow(label: String, content: @Composable () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 34.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, style = DeskType.of(13f), color = Leash.colors.textSecondary, modifier = Modifier.width(96.dp))
        Box(Modifier.weight(1f)) { content() }
    }
}

/** Makes or changes a schedule (ios TeamScheduleSheet). */
@Composable
internal fun TeamScheduleSheet(editor: TeamScheduleEditor?, board: TeamBoard, onDismiss: () -> Unit) {
    DesktopSheet(editor != null, onDismiss, maxWidth = 560.dp) {
        if (editor != null) key(editor.key) { ScheduleForm(editor, board, onDismiss) }
    }
}

@Composable
private fun ScheduleForm(editor: TeamScheduleEditor, board: TeamBoard, onDismiss: () -> Unit) {
    val shell = LocalDesktopShell.current
    val c = Leash.colors
    val errorText = LocalErrorText.current
    val state by shell.model.state.collectAsState()
    val members = board.members
    val existing = (editor as? TeamScheduleEditor.Edit)?.schedule
    val live = existing?.let { e -> board.schedules.firstOrNull { it.id == e.id } }
    val initialAgent = when (editor) {
        is TeamScheduleEditor.New -> editor.agent ?: members.firstOrNull()?.id.orEmpty()
        is TeamScheduleEditor.Edit -> editor.schedule.agent
    }
    var agent by remember { mutableStateOf(initialAgent) }
    var folder by remember { mutableStateOf(existing?.folder ?: teamDefaultFolder(state.sessions, members, initialAgent)) }
    var hour by remember { mutableStateOf(existing?.hour ?: 9) }
    var minute by remember { mutableStateOf(existing?.minute ?: 0) }
    var rule by remember { mutableStateOf(existing?.repeatRule ?: TeamRepeat.EveryDay) }
    var title by remember { mutableStateOf(existing?.let(::teamScheduleEditableTitle).orEmpty()) }
    var text by remember { mutableStateOf(existing?.text.orEmpty()) }
    var enabled by remember { mutableStateOf(existing?.enabled ?: true) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var confirmDelete by remember { mutableStateOf(false) }
    val ready = agent.isNotEmpty() && !busy && text.isNotBlank()

    fun perform(close: Boolean = true, work: suspend dev.leash.personal.core.team.TeamController.() -> Unit) {
        busy = true
        error = null
        shell.scope.launch {
            try {
                shell.team.work()
                if (close) onDismiss()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = errorText(e)
            } finally {
                busy = false
            }
        }
    }

    fun save() {
        if (!ready) return
        val draft = TeamSchedule(
            id = existing?.id.orEmpty(), agent = agent, title = title.trim(), text = text.trim(), folder = folder.trim(),
            hour = hour, minute = minute, days = rule.days, enabled = enabled,
        )
        perform { saveSchedule(draft) }
    }

    SheetHeader(if (existing == null) TeamStrings.newSchedule else TeamStrings.editSchedule, onDismiss)
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        TeamFormRow(TeamStrings.agent) {
            TeamPicker(agent, members.map { it.id }, { board.name(it) }, onPick = { a ->
                if (a != agent && existing == null) folder = teamDefaultFolder(state.sessions, members, a)
                agent = a
            }, leading = { AgentIcon(it, size = 14.dp) })
        }
        TeamFormRow(TeamStrings.folder) { TeamField(folder, { folder = it }, TeamStrings.folder) }
        TeamFormRow(TeamStrings.time) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                TeamPicker(hour, (0..23).toList(), { it.toString().padStart(2, '0') }, onPick = { hour = it })
                Text(":", style = DeskType.of(13f, FontWeight.SemiBold), color = c.textSecondary)
                val minutes = ((0..55 step 5).toList() + minute).distinct().sorted()
                TeamPicker(minute, minutes, { it.toString().padStart(2, '0') }, onPick = { minute = it })
            }
        }
        TeamFormRow(TeamStrings.repeat) {
            val options = listOf(TeamRepeat.EveryDay, TeamRepeat.Weekdays, TeamRepeat.Weekends) + listOfNotNull(rule as? TeamRepeat.Custom)
            TeamPicker(rule, options, { repeatText(it) }, onPick = { rule = it })
        }
        TeamFormRow(TeamStrings.title) {
            TeamField(title, { title = it }, teamFirstLine(text).ifEmpty { stringResource(Res.string.team_desk_title_hint) })
        }
        if (existing != null) {
            TeamFormRow(TeamStrings.enabled) {
                Switch(enabled, { enabled = it }, colors = SwitchDefaults.colors(checkedTrackColor = c.accentControl))
            }
        }
        Text(stringResource(Res.string.team_desk_schedule_footer), style = DeskType.of(12f), color = c.textSecondary)
        SheetSectionLabel(TeamStrings.message)
        TeamField(text, { text = it }, TeamStrings.whatEachTime, singleLine = false, minLines = 4, maxLines = 10)
        if (live != null) {
            Column(Modifier.fillMaxWidth().sheetSunken().padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                TeamFormRow(TeamStrings.nextRun) {
                    Text(live.nextMs?.let { deskDateTime(it) } ?: TeamStrings.paused, style = DeskType.of(13f), color = c.textPrimary)
                }
                TeamFormRow(TeamStrings.lastRun) {
                    Text(live.lastRunMs?.let { deskDateTime(it) } ?: stringResource(Res.string.team_desk_never), style = DeskType.of(13f), color = c.textPrimary)
                }
                live.error?.let { TeamErrorLine(it) }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    TeamButton(TeamStrings.runNow, { perform(close = false) { runSchedule(live.id) } }, enabled = !busy && !live.starting)
                    Spacer(Modifier.weight(1f))
                    TeamButton(TeamStrings.deleteScheduleEllipsis, { confirmDelete = true }, kind = TeamButtonKind.Destructive)
                }
            }
        }
        error?.let { TeamErrorLine(it) }
    }
    SheetFooter(leading = { if (busy) Spinner(size = 14.dp) }) {
        TeamButton(TeamStrings.cancel, onDismiss, large = true)
        TeamButton(if (existing == null) stringResource(Res.string.team_desk_schedule_action) else TeamStrings.save, ::save, kind = TeamButtonKind.Prominent, enabled = ready, large = true)
    }
    TeamConfirmDialog(
        visible = confirmDelete,
        title = TeamStrings.deleteConfirmTitle(existing?.title.orEmpty()),
        message = TeamStrings.deleteConfirmMsg,
        confirm = TeamStrings.deleteSchedule,
        destructive = true,
        onConfirm = { existing?.let { s -> perform { deleteSchedule(s.id) } } },
        onDismiss = { confirmDelete = false },
    )
}
