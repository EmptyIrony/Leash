package dev.leash.personal.desktop.projects

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.handOffProjectTask
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.Project
import dev.leash.personal.core.protocol.ProjectTask
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.proj_cancel
import dev.leash.personal.desktop.res.proj_hand_folder
import dev.leash.personal.desktop.res.proj_hand_folder_hint
import dev.leash.personal.desktop.res.proj_hand_no_agent
import dev.leash.personal.desktop.res.proj_hand_note_first
import dev.leash.personal.desktop.res.proj_hand_over
import dev.leash.personal.desktop.res.proj_hand_question
import dev.leash.personal.desktop.res.proj_task_gone
import dev.leash.personal.desktop.team.TeamErrorLine
import dev.leash.personal.desktop.team.TeamField
import dev.leash.personal.desktop.ui.DeskButton
import dev.leash.personal.desktop.ui.DeskButtonStyle
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.deskHover
import dev.leash.personal.desktop.ui.desktopErrorText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.pressable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

/** What the user has chosen and written to give [taskId] to another agent. Kept in [ProjectDrafts]: leaving the page loses nothing. */
@Stable
internal class ProjectHandoffDraft(val taskId: String) {
    var target by mutableStateOf<String?>(null)
        private set
    var question by mutableStateOf("")
    var folder by mutableStateOf("")

    /** The bridge does not know where [target] has the project: it works on another computer. */
    var needsFolder by mutableStateOf(false)
        private set
    var busy by mutableStateOf(false)
        private set
    var error by mutableStateOf<String?>(null)
        private set

    val canGo: Boolean get() = !busy && target != null && !(needsFolder && folder.isBlank())

    /** What was said about one agent's folder is nothing to the next one; the question stays. */
    fun choose(agent: String?) {
        if (agent == target) return
        target = agent
        folder = ""
        needsFolder = false
        error = null
    }

    /** Hands it over; [drafts] then lets this go. A refusal is shown in the sheet and leaves everything in it. */
    fun go(shell: DesktopShell, drafts: ProjectDrafts, projectId: String) {
        val to = target ?: return
        if (!canGo) return
        busy = true
        error = null
        val named = folder.takeIf { needsFolder }
        shell.scope.launch {
            try {
                shell.model.handOffProjectTask(projectId, taskId, to, question, named)
                if (drafts.handoff === this@ProjectHandoffDraft) drafts.handoff = null
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if ((e as? BridgeError)?.problem?.kind == CallFailure.NeedsFolder) needsFolder = true else error = desktopErrorText(e)
            } finally {
                busy = false
            }
        }
    }
}

/**
 * Gives a task to another agent: who, and what it should do (ios `ProjectHandoffSheet.swift`). The one that has it writes a
 * note first. An agent on another computer whose folder the bridge does not know is asked about once.
 */
@Composable
internal fun ProjectHandoffSheet(project: Project, drafts: ProjectDrafts) {
    val draft = drafts.handoff
    // what it shows while it fades out
    var last by remember(project.id) { mutableStateOf(draft) }
    if (draft != null) last = draft
    DesktopSheet(draft != null, onDismiss = { if (draft?.busy != true) drafts.handoff = null }, maxWidth = SHEET_WIDTH) {
        val shown = last ?: return@DesktopSheet
        Column(Modifier.width(SHEET_WIDTH).animateContentSize(Motion.layout()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            val task = project.tasks.firstOrNull { it.id == shown.taskId }
            if (task != null) HandoffForm(project, task, shown, drafts) else TaskGone { drafts.handoff = null }
        }
    }
}

@Composable
private fun HandoffForm(project: Project, task: ProjectTask, draft: ProjectHandoffDraft, drafts: ProjectDrafts) {
    val shell = LocalDesktopShell.current
    val state by shell.model.state.collectAsState()
    val c = Leash.colors
    val reduced = LocalReduceMotion.current
    val sixDp = with(LocalDensity.current) { 6.dp.roundToPx() }
    val focus = remember { FocusRequester() }
    // ready ones besides the one that has it
    val agents = state.agents.filter { it.isReady && it.id != task.agent }.map { it.id }
    val targetName = draft.target?.let(state::agentLabel).orEmpty()
    val go = { draft.go(shell, drafts, project.id) }

    LaunchedEffect(draft, agents, draft.busy) { if (!draft.busy && draft.target !in agents) draft.choose(agents.firstOrNull()) }
    LaunchedEffect(draft) { runCatching { focus.requestFocus() } }

    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(stringResource(Res.string.proj_hand_over), style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary)
        Text(task.title, style = DeskType.trayDetail, color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
    if (agents.isEmpty()) {
        Text(stringResource(Res.string.proj_hand_no_agent), style = DeskType.trayBody, color = c.textSecondary)
    } else {
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            for (id in agents) HandoffAgentRow(id, state.agentLabel(id), chosen = id == draft.target, enabled = !draft.busy) { draft.choose(id) }
        }
    }
    TeamField(draft.question, { draft.question = it }, stringResource(Res.string.proj_hand_question), singleLine = false, minLines = 2, maxLines = 5, focus = focus, onSubmit = go)
    AnimatedVisibility(draft.needsFolder, enter = Motion.revealEnter(reduced, sixDp), exit = Motion.revealExit(reduced)) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            TeamField(draft.folder, { draft.folder = it }, stringResource(Res.string.proj_hand_folder, targetName), onSubmit = go)
            Text(stringResource(Res.string.proj_hand_folder_hint, targetName), style = DeskType.trayDetail, color = c.textSecondary)
        }
    }
    Text(stringResource(Res.string.proj_hand_note_first, state.agentLabel(task.agent)), style = DeskType.trayDetail, color = c.textSecondary)
    AnimatedVisibility(draft.error != null, enter = Motion.revealEnter(reduced, sixDp), exit = Motion.revealExit(reduced)) {
        draft.error?.let { TeamErrorLine(it) }
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (draft.busy) Spinner(size = 14.dp)
        Spacer(Modifier.weight(1f))
        DeskButton(stringResource(Res.string.proj_cancel), { drafts.handoff = null }, enabled = !draft.busy)
        DeskButton(stringResource(Res.string.proj_hand_over), go, style = DeskButtonStyle.Prominent, enabled = draft.canGo)
    }
}

@Composable
private fun HandoffAgentRow(agent: String, name: String, chosen: Boolean, enabled: Boolean, onChoose: () -> Unit) {
    val c = Leash.colors
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 32.dp)
            .deskHover(6.dp, active = chosen)
            .pressable(enabled, PressScale.Row, onClick = onChoose)
            .semantics { selected = chosen }
            .padding(horizontal = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        AgentIcon(agent, 18.dp)
        Text(name, style = DeskType.trayBody, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        if (chosen) Icon(LeashIcons.check, null, Modifier.size(14.dp), tint = c.accent)
    }
}

/** The task went away while the sheet was open (ios `ProjectTaskGoneView`). */
@Composable
private fun TaskGone(close: () -> Unit) {
    Text(stringResource(Res.string.proj_task_gone), style = DeskType.trayBody, color = Leash.colors.textSecondary)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) { DeskButton(stringResource(Res.string.proj_cancel), close) }
}

private val SHEET_WIDTH = 360.dp
