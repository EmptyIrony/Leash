package dev.leash.personal.ui.components

import androidx.compose.runtime.Composable
import dev.leash.personal.core.protocol.AgentUpdateFailure
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.agent_update_failed
import dev.leash.personal.ui.res.agent_update_failed_cli_not_found
import dev.leash.personal.ui.res.agent_update_failed_restart
import dev.leash.personal.ui.res.agent_update_failed_restart_timed_out
import dev.leash.personal.ui.res.agent_update_failed_timed_out
import org.jetbrains.compose.resources.stringResource

/** Why a native agent update failed, in words (its `detail`, the CLI's own words, goes under it). */
@Composable
fun agentUpdateFailureText(f: AgentUpdateFailure?): String = stringResource(
    when (f) {
        AgentUpdateFailure.CliNotFound -> Res.string.agent_update_failed_cli_not_found
        AgentUpdateFailure.TimedOut -> Res.string.agent_update_failed_timed_out
        AgentUpdateFailure.RestartFailed -> Res.string.agent_update_failed_restart
        AgentUpdateFailure.RestartTimedOut -> Res.string.agent_update_failed_restart_timed_out
        AgentUpdateFailure.CommandFailed, AgentUpdateFailure.Error, null -> Res.string.agent_update_failed
    },
)
