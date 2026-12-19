package dev.leash.personal.ui.team

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.core.team.TeamPrompt
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.core.team.heldText
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton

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
