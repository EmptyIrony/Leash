package dev.leash.personal.desktop.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.protocol.AgentUpdate
import dev.leash.personal.core.protocol.AgentUpdateFailure
import dev.leash.personal.core.protocol.AgentUpdateStage
import dev.leash.personal.desktop.app.LocalDesktopShell
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.set_agent
import dev.leash.personal.desktop.res.set_agent_down
import dev.leash.personal.desktop.res.set_agent_ready
import dev.leash.personal.desktop.res.set_agent_starting
import dev.leash.personal.desktop.res.set_connected_agents
import dev.leash.personal.desktop.res.set_orch_off
import dev.leash.personal.desktop.res.set_orch_on
import dev.leash.personal.desktop.res.set_orchestrator
import dev.leash.personal.desktop.res.set_restart
import dev.leash.personal.desktop.res.set_restarting
import dev.leash.personal.desktop.res.set_restarting_after
import dev.leash.personal.desktop.res.set_up_to_date
import dev.leash.personal.desktop.res.set_up_to_date_version
import dev.leash.personal.desktop.res.set_update
import dev.leash.personal.desktop.res.set_update_failed
import dev.leash.personal.desktop.res.set_update_failed_cli_not_found
import dev.leash.personal.desktop.res.set_update_failed_restart
import dev.leash.personal.desktop.res.set_update_failed_restart_timed_out
import dev.leash.personal.desktop.res.set_update_failed_timed_out
import dev.leash.personal.desktop.res.set_updated
import dev.leash.personal.desktop.res.set_updated_to
import dev.leash.personal.desktop.res.set_updating
import dev.leash.personal.desktop.ui.DeskType
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.errorWords
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSwitch
import org.jetbrains.compose.resources.stringResource

/** Agents (ios MacAgentsSettingsTab): each agent the bridge runs, its state, Update and Restart, and the Orchestrator toggle. */
@Composable
internal fun AgentsSettingsTab() {
    val c = Leash.colors
    val model = LocalDesktopShell.current.model
    val state by model.state.collectAsState()
    FormSection(stringResource(Res.string.set_connected_agents)) {
        if (state.agents.isEmpty()) {
            FormRow(stringResource(Res.string.set_agent)) { Text(stateWord(state.agentState), style = DeskType.of(13f), color = c.textSecondary) }
            state.agentError?.let { e ->
                FormBlock { Text(errorWords().agentProblemText(e), style = DeskType.of(11.5f), color = c.danger) }
            }
        } else {
            state.agents.forEachIndexed { i, a ->
                if (i > 0) FormDivider()
                AgentRow(a, state.isConnected)
                a.orchestrator?.let { orch ->
                    FormDivider()
                    FormRow(
                        stringResource(Res.string.set_orchestrator),
                        detail = stringResource(if (orch) Res.string.set_orch_on else Res.string.set_orch_off),
                    ) { LeashSwitch(orch, { model.setOrchestrator(it, a.id) }, enabled = state.isConnected) }
                }
            }
        }
    }
}

@Composable
private fun AgentRow(a: AgentInfo, connected: Boolean) {
    val c = Leash.colors
    val model = LocalDesktopShell.current.model
    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 9.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            AgentIcon(a.id, 20.dp)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(1.dp)) {
                Text(a.label, style = DeskType.of(13f, FontWeight.SemiBold), color = c.textPrimary, maxLines = 1)
                a.name?.let { Text(it, style = DeskType.of(11.5f), color = c.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                val tint = if (a.isReady) c.success else c.attention
                FormDot(tint)
                Text(stateWord(a.state), style = DeskType.of(11.5f, FontWeight.Medium), color = tint)
            }
            if (a.canUpdate) {
                val label = when {
                    !a.isUpdating -> stringResource(Res.string.set_update)
                    a.update?.state == AgentUpdateStage.Restarting -> stringResource(Res.string.set_restarting)
                    else -> stringResource(Res.string.set_updating)
                }
                LeashButton(label, { model.updateAgent(a.id) }, style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = connected && !a.isUpdating)
            }
            LeashButton(stringResource(Res.string.set_restart), { model.restartAgent(a.id) }, style = ButtonStyle.Tinted, size = ButtonSize.Small, enabled = connected && !a.isUpdating)
        }
        a.error?.let { e -> Text(errorWords().agentProblemText(e), style = DeskType.of(11.5f), color = c.danger, maxLines = 3, overflow = TextOverflow.Ellipsis) }
        a.update?.let { UpdateStatus(it) }
    }
}

/** How the agent's last native update went (ios macAgentUpdateStatusRow). */
@Composable
private fun UpdateStatus(u: AgentUpdate) {
    val c = Leash.colors
    val small = DeskType.of(11.5f)
    when (u.state) {
        AgentUpdateStage.Updating, AgentUpdateStage.Restarting -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Spinner(size = 11.dp)
            Text(stringResource(if (u.state == AgentUpdateStage.Updating) Res.string.set_updating else Res.string.set_restarting_after), style = small, color = c.textSecondary)
        }
        AgentUpdateStage.Updated -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Icon(LeashIcons.doneFilled, null, Modifier.size(12.dp), tint = c.success)
            val v = u.version?.takeIf { it.isNotEmpty() }
            Text(if (v != null) stringResource(Res.string.set_updated_to, v) else stringResource(Res.string.set_updated), style = small, color = c.success)
        }
        AgentUpdateStage.UpToDate -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Icon(LeashIcons.doneFilled, null, Modifier.size(12.dp), tint = c.success)
            val v = u.version?.takeIf { it.isNotEmpty() }
            Text(if (v != null) stringResource(Res.string.set_up_to_date_version, v) else stringResource(Res.string.set_up_to_date), style = small, color = c.textSecondary)
        }
        AgentUpdateStage.Failed -> Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                Icon(LeashIcons.warning, null, Modifier.size(12.dp), tint = c.danger)
                Text(failureText(u.failure), style = DeskType.of(11.5f, FontWeight.Medium), color = c.danger)
            }
            u.detail?.takeIf { it.isNotEmpty() }?.let { Text(it, style = DeskType.of(11f), color = c.textSecondary, maxLines = 3, overflow = TextOverflow.Ellipsis) }
        }
    }
}

@Composable
private fun failureText(f: AgentUpdateFailure?): String = stringResource(
    when (f) {
        AgentUpdateFailure.CliNotFound -> Res.string.set_update_failed_cli_not_found
        AgentUpdateFailure.TimedOut -> Res.string.set_update_failed_timed_out
        AgentUpdateFailure.RestartFailed -> Res.string.set_update_failed_restart
        AgentUpdateFailure.RestartTimedOut -> Res.string.set_update_failed_restart_timed_out
        AgentUpdateFailure.CommandFailed, AgentUpdateFailure.Error, null -> Res.string.set_update_failed
    },
)

/** ready / starting / down in words; anything else as the bridge says it. */
@Composable
private fun stateWord(raw: String): String = when (raw) {
    "ready" -> stringResource(Res.string.set_agent_ready)
    "starting" -> stringResource(Res.string.set_agent_starting)
    "down" -> stringResource(Res.string.set_agent_down)
    else -> raw
}
