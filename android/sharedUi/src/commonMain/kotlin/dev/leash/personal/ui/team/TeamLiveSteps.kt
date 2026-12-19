package dev.leash.personal.ui.team

import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.ui.chat.liveText

/** Extracts the current live step line from a running [ChatStore]. */
@Composable
fun rememberLiveStepLine(store: ChatStore?): String? {
    val version = store?.version?.collectAsStateWithLifecycle()?.value ?: 0L
    val step = remember(store, version) {
        if (store == null || !store.running) null
        else teamLiveStep(store.displayItems(), store.thoughtTranslator?.state?.value?.enabled == true)
    }
    return when (step) {
        is TeamLiveStep.Action -> liveText(step.action)
        is TeamLiveStep.Line -> step.text
        null -> null
    }
}

/** Live running status line inside a thread card: follows the holder's session and shows its current step. */
@Composable
fun TeamCardLiveLine(
    model: AppModel,
    team: TeamController,
    sessionId: String?,
    agent: String,
    fallback: String,
    modifier: Modifier = Modifier,
) {
    FollowLiveSession(model, team, sessionId, agent)
    val store = sessionId?.let { model.existingStore(it) }
    val live = rememberLiveStepLine(store)
    val started = sessionId?.let { model.turnStartedAtMs(it) } ?: store?.turnStartedAtMs
    TeamLiveLine(live ?: fallback, agent, started, modifier)
}

