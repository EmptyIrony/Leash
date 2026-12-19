package dev.leash.personal.ui.team

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowForward
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TEAM_NEEDS_FOLDER_CODE
import dev.leash.personal.core.team.TeamApproval
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamPrompt
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.core.team.heldText
import dev.leash.personal.ui.chat.LocalOpenFile
import dev.leash.personal.ui.chat.MessageMenu
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.medium
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashMenu
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.markdown.MarkdownView
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import dev.leash.personal.text.res
import dev.leash.personal.text.errorText

/** Remote folder request hoisted out of a LazyColumn row so recycling never drops the sheet. */
data class TeamApprovalFolderRequest(
    val threadId: String,
    val member: TeamMember,
    val overrideTarget: String?,
)

/** Attention card for a permission prompt or elicitation waiting on the user. */
@Composable
fun TeamPromptCard(
    prompt: TeamPrompt,
    board: TeamBoard,
    team: TeamController,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
    docked: Boolean = false,
) {
    val c = Leash.colors
    val haptics = rememberHaptics()
    val now = rememberNowTick(true, 30_000L)
    val surface = if (docked) Modifier.teamDockedTray(border = c.attention.copy(alpha = 0.45f)) else Modifier.teamCard(attention = true)
    Column(modifier.fillMaxWidth().then(surface).padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(
            Modifier.fillMaxWidth().pressable(scale = PressScale.Row, onClick = onOpen),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(32.dp).clip(CircleShape).background(c.bgSunken), contentAlignment = Alignment.Center) {
                AgentIcon(prompt.agent, size = 18.dp)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(board.name(prompt.agent), style = Leash.type.subheadline.semibold(), color = c.textPrimary, maxLines = 1)
                val prefix = board.thread(prompt.thread)?.label ?: prompt.conversation
                val meta = listOfNotNull(prefix, TeamStrings.waitingFor(heldText(prompt.sinceMs, now))).joinToString(" · ")
                Text(meta, style = Leash.type.caption, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Icon(LeashIcons.chevronRight, null, Modifier.size(16.dp), tint = c.textTertiary)
        }

        Text(
            prompt.text,
            style = Leash.type.subheadline,
            color = c.textPrimary,
            maxLines = 3,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.fillMaxWidth().clip(LeashShapes.inset).background(c.bgSunken).padding(horizontal = 10.dp, vertical = 8.dp),
        )

        if (prompt.isPermission) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                LeashButton(
                    TeamStrings.deny,
                    { haptics.touch(Haptic.Soft); team.answerPrompt(prompt.id, allow = false) },
                    Modifier.weight(1f),
                    style = ButtonStyle.Tinted,
                )
                LeashButton(
                    TeamStrings.allow,
                    { haptics.touch(Haptic.Medium); team.answerPrompt(prompt.id, allow = true) },
                    Modifier.weight(1f),
                    style = ButtonStyle.Prominent,
                )
            }
        } else {
            LeashButton(TeamStrings.open, onOpen, Modifier.fillMaxWidth())
        }
    }
}

/** Attention card for an automatic hand-over waiting for user approval. */
@Composable
fun TeamApprovalCard(
    thread: TeamThread,
    board: TeamBoard,
    model: AppModel,
    team: TeamController,
    onOpenThread: (() -> Unit)? = null,
    docked: Boolean = false,
    onRequestRemoteFolder: ((TeamApprovalFolderRequest) -> Unit)? = null,
    modifier: Modifier = Modifier,
) {
    val words = res()
    val approval = thread.approval ?: return
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()
    val openFile = LocalOpenFile.current
    var busy by remember(thread.id) { mutableStateOf(false) }
    var error by remember(thread.id) { mutableStateOf<String?>(null) }
    var showNote by remember(thread.id) { mutableStateOf(false) }
    var otherMenu by remember(thread.id) { mutableStateOf(false) }
    var localFolderMember by remember(thread.id) { mutableStateOf<TeamMember?>(null) }

    fun runAction(work: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        scope.launch {
            try {
                work()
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

    fun approveFor(agentId: String) {
        val overrideTarget = if (agentId == approval.to) null else agentId
        runAction {
            try {
                team.approve(thread.id, to = overrideTarget)
                haptics.touch(Haptic.Success)
            } catch (e: BridgeError) {
                if (e.code == TEAM_NEEDS_FOLDER_CODE) {
                    val member = board.member(agentId)
                    if (member != null) {
                        if (onRequestRemoteFolder != null) {
                            onRequestRemoteFolder(TeamApprovalFolderRequest(thread.id, member, overrideTarget))
                        } else {
                            localFolderMember = member
                        }
                    }
                } else throw e
            }
        }
    }

    val reasonText = when (approval.reason) {
        TeamApproval.Reason.Limit -> TeamStrings.reasonLimit(board.autoLimit)
        TeamApproval.Reason.Offline -> TeamStrings.reasonOffline(board.name(approval.to))
        TeamApproval.Reason.Folder -> TeamStrings.reasonFolder(board.name(approval.to))
    }
    val others = remember(board.members, approval.to) { board.members.filter { it.id != approval.to } }
    val surface = if (docked) Modifier.teamDockedTray(border = c.attention.copy(alpha = 0.45f)) else Modifier.teamCard(attention = true)

    Column(modifier.fillMaxWidth().then(surface).padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top) {
            Row(Modifier.padding(top = 2.dp), horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
                AgentIcon(approval.from, size = 18.dp)
                Icon(Icons.AutoMirrored.Rounded.ArrowForward, null, Modifier.size(12.dp), tint = c.attention)
                AgentIcon(approval.to, size = 18.dp)
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                val titleMod = if (onOpenThread != null) Modifier.pressable(scale = PressScale.Row, onClick = onOpenThread) else Modifier
                Text(thread.label, style = Leash.type.subheadline.semibold(), color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = titleMod)
                Text(reasonText, style = Leash.type.caption, color = c.textSecondary, maxLines = 2)
            }
        }

        if (approval.question.isNotEmpty()) {
            Text(approval.question, style = Leash.type.subheadline, color = c.textSecondary, maxLines = 3, overflow = TextOverflow.Ellipsis)
        }

        if (approval.note.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Row(
                    Modifier.fillMaxWidth().pressable(scale = PressScale.Text) { showNote = !showNote }.heightIn(min = 32.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(TeamStrings.handoffNote, style = Leash.type.footnote.medium(), color = c.textSecondary, modifier = Modifier.weight(1f))
                    Icon(LeashIcons.chevronDown, null, Modifier.size(16.dp).rotate(if (showNote) 0f else -90f), tint = c.textSecondary)
                }
                AnimatedVisibility(showNote) {
                    Box(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(max = 240.dp)
                            .clip(LeashShapes.inset)
                            .background(c.bgSunken)
                            .verticalScroll(rememberScrollState())
                            .padding(10.dp),
                    ) {
                        MessageMenu(approval.note, markdown = true) { MarkdownView(approval.note, onOpenFile = openFile) }
                    }
                }
            }
        }

        error?.let { TeamFormError(it) }

        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            LeashButton(TeamStrings.keep, { runAction { team.decline(thread.id) } }, Modifier.weight(1f), style = ButtonStyle.Tinted, enabled = !busy)
            if (busy) {
                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { Spinner(size = 18.dp, color = c.accent) }
            } else {
                LeashButton(TeamStrings.approve, { approveFor(approval.to) }, Modifier.weight(1f), enabled = !busy)
            }
            if (others.isNotEmpty()) {
                Box {
                    LeashButton("⋯", { otherMenu = true }, style = ButtonStyle.Tinted, enabled = !busy)
                    LeashMenu(otherMenu, { otherMenu = false }) {
                        others.forEach { m ->
                            LeashMenuItem(TeamStrings.handToInstead(m.name), { otherMenu = false; approveFor(m.id) }, icon = Icons.Rounded.SwapHoriz)
                        }
                    }
                }
            }
        }
    }

    localFolderMember?.let { member ->
        TeamRemoteFolderSheet(
            model = model,
            team = team,
            member = member,
            confirmTitle = TeamStrings.approve,
            onDismiss = { localFolderMember = null },
            onConfirm = { folder ->
                val other = if (member.id == approval.to) null else member.id
                team.approve(thread.id, to = other, folder = folder)
            },
        )
    }
}

/** Attention card for a thread whose holder stopped while nobody drives it. */
@Composable
fun TeamStoppedCard(
    thread: TeamThread,
    board: TeamBoard,
    onOpen: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    Row(
        modifier.fillMaxWidth().pressable(scale = PressScale.Row, onClick = onOpen).teamCard(attention = true).padding(12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        thread.holder?.let { h ->
            Box(Modifier.size(32.dp).clip(CircleShape).background(c.bgSunken), contentAlignment = Alignment.Center) {
                AgentIcon(h, size = 18.dp)
            }
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(thread.label, style = Leash.type.subheadline.semibold(), color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(TeamStrings.stoppedAndWaits(board.name(thread.holder)), style = Leash.type.caption, color = c.textSecondary, maxLines = 2)
        }
        LeashButton(TeamStrings.inspect, onOpen, size = ButtonSize.Small)
    }
}

/** Attention card for an unassigned thread waiting for an owner. */
@Composable
fun TeamUnassignedCard(
    thread: TeamThread,
    board: TeamBoard,
    onOpen: () -> Unit,
    onAssign: (to: String?) -> Unit,
    modifier: Modifier = Modifier,
) {
    val c = Leash.colors
    Row(
        modifier.fillMaxWidth().pressable(scale = PressScale.Row, onClick = onOpen).teamCard(attention = true).padding(12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(32.dp).clip(CircleShape).background(c.bgSunken), contentAlignment = Alignment.Center) {
            Icon(LeashIcons.general, null, Modifier.size(18.dp), tint = c.textSecondary)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(thread.label, style = Leash.type.subheadline.semibold(), color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
            val sub = thread.usual?.let { TeamStrings.unassignedSuggested(board.name(it)) } ?: TeamStrings.unassigned
            Text(sub, style = Leash.type.caption, color = c.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        val btnLabel = thread.usual?.let { TeamStrings.giveTo(board.name(it)) } ?: TeamStrings.assign
        LeashButton(btnLabel, { onAssign(thread.usual) }, size = ButtonSize.Small)
    }
}
