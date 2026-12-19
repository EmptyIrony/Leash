package dev.leash.personal.ui.team

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Groups
import androidx.compose.material.icons.rounded.SwapHoriz
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.PressScale
import dev.leash.personal.ui.design.glass
import dev.leash.personal.ui.design.pressable
import dev.leash.personal.ui.design.semibold
import dev.leash.personal.ui.design.components.GroupCard
import dev.leash.personal.ui.design.components.LeashMenuDivider
import dev.leash.personal.ui.design.components.LeashMenuItem
import dev.leash.personal.ui.design.components.SectionFooter
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.ToggleRow

/** Banner shown above `ChatScreen` when the conversation belongs to a Team thread. */
@Composable
fun ChatTeamStrip(
    model: AppModel,
    team: TeamController,
    sessionId: String,
    onOpenThread: ((String) -> Unit)?,
    modifier: Modifier = Modifier,
) {
    if (onOpenThread == null) return
    val state by model.state.collectAsStateWithLifecycle()
    val sample by team.sampleState.collectAsStateWithLifecycle()
    val board = remember(state, sample) { team.board(state, sample) }
    val sessionThreadTitle = remember(state.sessions, sessionId) { state.sessions.firstOrNull { it.id == sessionId }?.thread }
    val thread = remember(board, sessionId, sessionThreadTitle) {
        board.threadForSession(sessionId) ?: sessionThreadTitle?.let { title -> board.threads.firstOrNull { it.title == title } ?: board.thread(title) }
    } ?: return
    val c = Leash.colors
    Row(
        modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp)
            .heightIn(min = 44.dp)
            .pressable(scale = PressScale.Row) { onOpenThread(thread.id) }
            .glass(LeashShapes.capsule, interactive = true, frosted = true)
            .padding(horizontal = 14.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Rounded.Groups, null, Modifier.size(16.dp), tint = c.accent)
        Text(thread.label, style = Leash.type.footnote.semibold(), color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        TeamRelayChain(thread = thread, board = board, compact = true)
        Text(TeamStrings.openInTeam, style = Leash.type.footnote.semibold(), color = c.accent, maxLines = 1)
        Icon(LeashIcons.chevronRight, null, Modifier.size(14.dp), tint = c.textTertiary)
    }
}

/** Menu item for `ChatScreen`'s overflow menu: "Hand Over to Team…" for standalone conversations. */
@Composable
fun ChatTeamMenuItem(
    model: AppModel,
    team: TeamController,
    sessionId: String,
    agent: String,
    title: String,
    onEscalate: (TeamHandoverMode) -> Unit,
) {
    val state by model.state.collectAsStateWithLifecycle()
    val sample by team.sampleState.collectAsStateWithLifecycle()
    val board = remember(state, sample) { team.board(state, sample) }
    val inThread = board.threadForSession(sessionId) != null || state.sessions.firstOrNull { it.id == sessionId }?.thread != null
    val available = (state.teamSupported || state.teamSampleBoard) && !inThread && board.members.any { it.id != agent }
    if (!available) return
    LeashMenuDivider()
    LeashMenuItem(
        text = TeamStrings.handOverToTeam,
        onClick = { onEscalate(TeamHandoverMode.Escalate(sessionId = sessionId, fromAgent = agent, title = title, to = null)) },
        icon = Icons.Rounded.SwapHoriz,
    )
}

/** Settings section for `SettingsScreen`: Show Active Thread Chats + Sample Team Board toggles. */
@Composable
fun TeamSettingsSection(model: AppModel, modifier: Modifier = Modifier) {
    val state by model.state.collectAsStateWithLifecycle()
    Column(modifier.fillMaxWidth()) {
        SectionHeader(TeamStrings.team)
        GroupCard {
            ToggleRow(
                label = TeamStrings.showActiveThreadChats,
                checked = state.showThreadSessions,
                onCheckedChange = model::setShowThreadSessions,
            )
            ToggleRow(
                label = TeamStrings.sampleTeamBoard,
                checked = state.teamSampleBoard,
                onCheckedChange = model::setTeamSampleBoard,
                last = true,
            )
        }
        SectionFooter(TeamStrings.teamSettingsFooter)
    }
}
