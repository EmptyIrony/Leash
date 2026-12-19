package dev.leash.personal.desktop.team

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.team.TEAM_NEEDS_FOLDER_CODE
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.team_desk_continue_in_new_of
import dev.leash.personal.desktop.res.team_desk_give_to
import dev.leash.personal.desktop.res.team_desk_hand_to_title
import dev.leash.personal.desktop.res.team_desk_remote_folder_hint
import dev.leash.personal.desktop.res.team_desk_role_for
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.desktop.ui.DesktopSheet
import dev.leash.personal.desktop.ui.SheetFooter
import dev.leash.personal.desktop.ui.SheetHeader
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LocalReduceMotion
import dev.leash.personal.ui.design.Motion
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.team.TeamApprovalFolderRequest
import dev.leash.personal.ui.team.TeamStrings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.stringResource

// Hand-over confirmations (ios TeamApprovalCards.swift TeamHandoverPopover, TeamCardComponents.swift TeamMemberRolePopover).

/**
 * Confirms a hand-over: who gets it, what it should work on, and that the one holding it writes a note first. When the agent
 * works on another computer the bridge may not know the folder there yet: then it asks for one. [confirm] throws to say why not.
 */
@Composable
internal fun TeamHandoverPopoverContent(
    thread: TeamThread,
    to: TeamMember,
    fromName: String?,
    fresh: Boolean,
    errorText: (Throwable) -> String,
    initialQuestion: String? = null,
    confirm: suspend (question: String, folder: String?) -> Unit,
    cancel: () -> Unit,
) {
    val c = Leash.colors
    val scope = LocalDesktopShell.current.scope
    val reduced = LocalReduceMotion.current
    val restart = fresh && thread.holder == to.id
    var question by remember(thread.id, to.id) { mutableStateOf(initialQuestion ?: thread.ask.orEmpty()) }
    var folder by remember(thread.id, to.id) { mutableStateOf(to.home.orEmpty()) }
    var needsFolder by remember(thread.id, to.id) { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }

    fun go() {
        if (busy || (needsFolder && folder.isBlank())) return
        busy = true
        error = null
        scope.launch {
            try {
                confirm(question, if (needsFolder) folder.trim() else null)
            } catch (e: CancellationException) {
                throw e
            } catch (e: BridgeError) {
                if (e.code == TEAM_NEEDS_FOLDER_CODE) needsFolder = true else error = errorText(e)
            } catch (e: Exception) {
                error = errorText(e)
            } finally {
                busy = false
            }
        }
    }

    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        AgentIcon(to.id, 18.dp)
        val title = when {
            restart -> stringResource(Res.string.team_desk_continue_in_new_of, thread.label, to.name)
            fromName == null -> stringResource(Res.string.team_desk_give_to, thread.label, to.name)
            else -> stringResource(Res.string.team_desk_hand_to_title, thread.label, to.name)
        }
        Text(title, style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary)
    }
    TeamField(question, { question = it }, TeamStrings.whatShouldItWorkOn, singleLine = false, minLines = 2, maxLines = 5, focus = focus, onSubmit = ::go)
    AnimatedVisibility(needsFolder, enter = Motion.revealEnter(reduced, 6), exit = Motion.revealExit(reduced)) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            TeamField(folder, { folder = it }, TeamStrings.folderOnComputer(to.name), onSubmit = ::go)
            Text(stringResource(Res.string.team_desk_remote_folder_hint, to.name), style = DeskType.of(11.5f), color = c.textSecondary)
        }
    }
    val explain = when {
        restart -> TeamStrings.restartExplain(to.name)
        fromName != null -> TeamStrings.handOverShortExplain(fromName)
        else -> null
    }
    if (explain != null) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Top) {
            Icon(Icons.Outlined.Description, null, Modifier.padding(top = 1.dp).size(12.dp), tint = c.textSecondary)
            Text(explain, style = DeskType.of(11.5f), color = c.textSecondary)
        }
    }
    error?.let { TeamErrorLine(it) }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (busy) Spinner(size = 14.dp)
        Spacer(Modifier.weight(1f))
        TeamButton(TeamStrings.cancel, cancel)
        val action = when {
            restart -> TeamStrings.continueAction
            fromName == null -> TeamStrings.start
            else -> TeamStrings.handOver
        }
        TeamButton(action, ::go, kind = TeamButtonKind.Prominent, enabled = !busy && !(needsFolder && folder.isBlank()))
    }
}

/** An error said in red with its warning glyph. */
@Composable
internal fun TeamErrorLine(message: String, modifier: Modifier = Modifier) {
    val c = Leash.colors
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Top) {
        Icon(LeashIcons.warning, null, Modifier.padding(top = 1.dp).size(12.dp), tint = c.danger)
        Text(message, style = DeskType.of(11.5f), color = c.danger)
    }
}

/** A local role label for an agent ("Backend & API"), shown on its node and in the pickers. */
@Composable
internal fun TeamRolePopoverContent(shell: DesktopShell, member: TeamMember, dismiss: () -> Unit) {
    val c = Leash.colors
    val state = shell.model.state.value
    var text by remember(member.id) { mutableStateOf(shell.team.role(member, state)) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    fun save() {
        shell.team.setRole(text, member.id)
        dismiss()
    }
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        AgentIcon(member.id, 16.dp)
        Text(stringResource(Res.string.team_desk_role_for, member.name), style = DeskType.of(13.5f, FontWeight.SemiBold), color = c.textPrimary)
    }
    TeamField(text, { text = it }, TeamStrings.rolePlaceholder, focus = focus, onSubmit = ::save)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (!state.teamCustomRoles[member.id].isNullOrEmpty()) {
            TeamButton(TeamStrings.clear, { shell.team.setRole("", member.id); dismiss() })
        }
        Spacer(Modifier.weight(1f))
        TeamButton(TeamStrings.cancel, dismiss)
        TeamButton(TeamStrings.save, ::save, kind = TeamButtonKind.Prominent)
    }
}

/**
 * The folder on a remote agent's computer for an approval the bridge could not place (ios TeamApprovalCard folderPrompt):
 * Approve sends it once; Leash remembers it.
 */
@Composable
internal fun TeamApprovalFolderDialog(shell: DesktopShell, board: TeamBoard, request: TeamApprovalFolderRequest?, errorText: (Throwable) -> String, onDismiss: () -> Unit) {
    val c = Leash.colors
    DesktopSheet(request != null, onDismiss, maxWidth = 400.dp) {
        val r = request ?: return@DesktopSheet
        var folder by remember(r) { mutableStateOf(r.member.home.orEmpty()) }
        var busy by remember(r) { mutableStateOf(false) }
        var error by remember(r) { mutableStateOf<String?>(null) }
        fun approve() {
            if (busy || folder.isBlank()) return
            busy = true
            error = null
            shell.scope.launch {
                try {
                    shell.team.approve(r.threadId, to = r.overrideTarget, folder = folder.trim())
                    onDismiss()
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    error = errorText(e)
                } finally {
                    busy = false
                }
            }
        }
        SheetHeader(board.thread(r.threadId)?.label ?: r.member.name, close = onDismiss)
        Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            TeamField(folder, { folder = it }, TeamStrings.folderOnComputer(r.member.name), onSubmit = ::approve)
            Text(stringResource(Res.string.team_desk_remote_folder_hint, r.member.name), style = DeskType.of(11.5f), color = c.textSecondary)
            error?.let { TeamErrorLine(it) }
        }
        SheetFooter(leading = { if (busy) Spinner(size = 14.dp) }) {
            TeamButton(TeamStrings.cancel, onDismiss, large = true)
            TeamButton(TeamStrings.approve, ::approve, kind = TeamButtonKind.Prominent, large = true, enabled = !busy && folder.isNotBlank())
        }
    }
}
