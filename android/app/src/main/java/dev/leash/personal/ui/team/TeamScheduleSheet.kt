package dev.leash.personal.ui.team

import android.app.TimePickerDialog
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamRepeat
import dev.leash.personal.core.team.TeamSchedule
import dev.leash.personal.core.team.TeamScheduleEditor
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.GroupCard
import dev.leash.personal.ui.design.components.GroupRow
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashDialog
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.TextArea
import dev.leash.personal.ui.design.components.ToggleRow
import dev.leash.personal.ui.design.components.ValueRow
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import dev.leash.personal.text.res
import dev.leash.personal.text.errorText

/** Create or edit a Team schedule. Mirrors `IOSTeamScheduleSheet`. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TeamScheduleSheet(
    model: AppModel,
    team: TeamController,
    editor: TeamScheduleEditor,
    members: List<TeamMember>,
    onDismiss: () -> Unit,
) {
    val words = res()
    val state by model.state.collectAsStateWithLifecycle()
    val sample by team.sampleState.collectAsStateWithLifecycle()
    val board = remember(state, sample) { team.board(state, sample) }
    val isSample = team.isSample(state)
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()
    val c = Leash.colors

    val existing = when (editor) {
        is TeamScheduleEditor.Edit -> board.schedules.firstOrNull { it.id == editor.schedule.id } ?: editor.schedule
        is TeamScheduleEditor.New -> null
    }

    fun defaultFolder(a: String): String =
        state.sessions.firstOrNull { it.agent == a && it.cwd.isNotEmpty() }?.cwd
            ?: members.firstOrNull { it.id == a }?.home.orEmpty()

    var agent by remember(editor.key) {
        mutableStateOf(
            when (editor) {
                is TeamScheduleEditor.New -> editor.agent ?: members.firstOrNull()?.id.orEmpty()
                is TeamScheduleEditor.Edit -> editor.schedule.agent
            },
        )
    }
    var hour by remember(editor.key) { mutableIntStateOf(existing?.hour ?: 8) }
    var minute by remember(editor.key) { mutableIntStateOf(existing?.minute ?: 30) }
    var rule by remember(editor.key) { mutableStateOf<TeamRepeat>(existing?.repeatRule ?: TeamRepeat.EveryDay) }
    var folder by remember(editor.key) { mutableStateOf(existing?.folder ?: defaultFolder(agent)) }
    var title by remember(editor.key) {
        val initialTitle = existing?.let { s ->
            val auto = s.text.lineSequence().firstOrNull()?.take(60).orEmpty()
            if (s.title == auto) "" else s.title
        }.orEmpty()
        mutableStateOf(initialTitle)
    }
    var text by remember(editor.key) { mutableStateOf(existing?.text.orEmpty()) }
    var enabled by remember(editor.key) { mutableStateOf(existing?.enabled ?: true) }
    var busy by remember(editor.key) { mutableStateOf(false) }
    var error by remember(editor.key) { mutableStateOf<String?>(null) }
    var browsing by remember(editor.key) { mutableStateOf(false) }
    var confirmDelete by remember(editor.key) { mutableStateOf(false) }
    var repeatMenu by remember(editor.key) { mutableStateOf(false) }

    val ready = agent.isNotEmpty() && !busy && text.isNotBlank()
    val rules = remember(rule) {
        buildList {
            add(TeamRepeat.EveryDay)
            add(TeamRepeat.Weekdays)
            add(TeamRepeat.Weekends)
            if (rule is TeamRepeat.Custom) add(rule)
        }
    }
    val formattedTime = remember(hour, minute) {
        LocalDateTime.now().withHour(hour).withMinute(minute).withSecond(0)
            .format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(Locale.getDefault()))
    }
    val titlePlaceholder = text.trim().lineSequence().firstOrNull()?.take(60)?.ifEmpty { null } ?: TeamStrings.optional

    fun save() {
        if (!ready) return
        val draft = TeamSchedule(
            id = existing?.id.orEmpty(),
            agent = agent,
            title = title.trim(),
            text = text.trim(),
            folder = folder.trim(),
            hour = hour,
            minute = minute,
            days = rule.days,
            enabled = enabled,
        )
        busy = true
        error = null
        scope.launch {
            try {
                team.saveSchedule(draft)
                haptics.touch(Haptic.Success)
                onDismiss()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = words.errorText(e)
                haptics.touch(Haptic.Error)
            } finally {
                busy = false
            }
        }
    }

    LeashSheet(
        onDismiss = onDismiss,
        title = if (existing == null) TeamStrings.newSchedule else TeamStrings.editSchedule,
        doneLabel = TeamStrings.cancel,
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier.fillMaxWidth().navigationBarsPadding().verticalScroll(rememberScrollState()).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            SectionHeader(TeamStrings.agent)
            TeamAgentPods(
                members = members,
                board = board,
                team = team,
                state = state,
                selected = agent,
                onSelect = { next ->
                    val changed = next != agent
                    agent = next
                    if (changed && existing == null) folder = defaultFolder(next)
                },
            )

            GroupCard {
                ValueRow(
                    label = TeamStrings.time,
                    value = formattedTime,
                    chevron = true,
                    onClick = { TimePickerDialog(context, { _, h, m -> hour = h; minute = m }, hour, minute, false).show() },
                )
                Box {
                    ValueRow(
                        label = TeamStrings.repeat,
                        value = TeamScheduleText.repeatText(rule),
                        chevron = true,
                        last = existing == null,
                        onClick = { repeatMenu = true },
                    )
                    LeashMenu(repeatMenu, { repeatMenu = false }) {
                        rules.forEach { r ->
                            LeashMenuItem(TeamScheduleText.repeatText(r), { repeatMenu = false; rule = r }, checkable = true, checked = rule == r)
                        }
                    }
                }
                if (existing != null) ToggleRow(TeamStrings.enabled, checked = enabled, onCheckedChange = { enabled = it }, last = true)
            }

            SectionHeader(TeamStrings.message)
            GroupCard {
                TextArea(value = text, onValueChange = { text = it }, placeholder = TeamStrings.whatEachTime, maxLines = 8, modifier = Modifier.padding(12.dp))
            }

            SectionHeader(TeamStrings.folder)
            GroupCard {
                TeamFolderField(state = state, isSample = isSample, agent = agent, folder = folder, onFolderChange = { folder = it }, onBrowse = { browsing = true }, modifier = Modifier.padding(12.dp))
            }

            SectionHeader(TeamStrings.title)
            GroupCard {
                TextArea(value = title, onValueChange = { title = it }, placeholder = titlePlaceholder, singleLine = true, modifier = Modifier.padding(12.dp))
            }

            if (existing != null) {
                GroupCard {
                    existing.nextMs?.let { ValueRow(TeamStrings.nextRun, value = TeamScheduleText.weekdayTime(it)) }
                    existing.lastRunMs?.let { ValueRow(TeamStrings.lastRun, value = TeamScheduleText.weekdayTime(it)) }
                    existing.error?.let { GroupRow { TeamFormError(it) } }
                    ValueRow(
                        label = TeamStrings.runNow,
                        icon = Icons.Rounded.PlayArrow,
                        labelColor = c.accent,
                        onClick = if (!busy && !existing.starting) ({
                            busy = true; error = null
                            scope.launch {
                                try { team.runSchedule(existing.id); haptics.touch(Haptic.Success) }
                                catch (e: CancellationException) { throw e }
                                catch (e: Exception) { error = words.errorText(e); haptics.touch(Haptic.Error) }
                                finally { busy = false }
                            }
                        }) else null,
                    )
                    ValueRow(TeamStrings.deleteScheduleEllipsis, icon = LeashIcons.delete, labelColor = c.danger, last = true, onClick = { confirmDelete = true })
                }
            }

            error?.let { GroupCard { TeamFormError(it, Modifier.padding(14.dp)) } }

            Spacer(Modifier.height(6.dp))
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                LeashButton(TeamStrings.cancel, onDismiss, Modifier.weight(1f), style = ButtonStyle.Tinted)
                if (busy) Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { Spinner(size = 20.dp, color = c.accent) }
                else LeashButton(TeamStrings.save, ::save, Modifier.weight(1f), enabled = ready)
            }
        }
    }

    if (browsing && agent.isNotEmpty()) {
        TeamFolderBrowserSheet(model = model, agent = agent, onPick = { folder = it; browsing = false }, onDismiss = { browsing = false })
    }

    if (confirmDelete && existing != null) {
        LeashDialog(
            onDismiss = { confirmDelete = false },
            title = TeamStrings.deleteConfirmTitle(existing.title),
            message = TeamStrings.deleteConfirmMsg,
            confirmLabel = TeamStrings.deleteSchedule,
            onConfirm = {
                confirmDelete = false
                busy = true; error = null
                scope.launch {
                    try { team.deleteSchedule(existing.id); onDismiss() }
                    catch (e: CancellationException) { throw e }
                    catch (e: Exception) { error = words.errorText(e); haptics.touch(Haptic.Error) }
                    finally { busy = false }
                }
            },
            dismissLabel = TeamStrings.cancel,
            destructive = true,
        )
    }
}
