package dev.leash.personal.ui.team

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.protocol.BrowseResult
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.text.liveText
import dev.leash.personal.text.res
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashIcons
import dev.leash.personal.ui.design.LeashShapes
import dev.leash.personal.ui.design.components.ButtonSize
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.GroupRow
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.LoadingState
import dev.leash.personal.text.errorText

/** Extracts the current live step line from a running [ChatStore]. */
@Composable
internal fun rememberLiveStepLine(store: ChatStore?): String? {
    val version = store?.version?.collectAsStateWithLifecycle()?.value ?: 0L
    val resources = res()
    return remember(store, version) {
        if (store == null || !store.running) return@remember null
        for (item in store.displayItems().asReversed()) {
            when (item) {
                is DisplayItem.Segment -> item.segment.liveLine?.let { return@remember resources.liveText(it) }
                is DisplayItem.Activity -> if (item.group.live) return@remember resources.liveText(item.group.liveAction)
                is DisplayItem.Answer -> {
                    val line = item.item.text.lineSequence().lastOrNull { it.isNotBlank() }?.trim()
                    if (!line.isNullOrEmpty()) return@remember line
                }
                is DisplayItem.Thought -> {
                    val src = item.item.displayedThoughtText(store.thoughtTranslator?.state?.value?.enabled == true)
                    val line = src.lineSequence().lastOrNull { it.isNotBlank() }?.trim()
                    if (!line.isNullOrEmpty()) return@remember line
                }
                is DisplayItem.User -> return@remember null
                else -> continue
            }
        }
        null
    }
}

/** Watches & attaches a holder's session while visible on screen. */
@Composable
internal fun FollowLiveSession(model: AppModel, team: TeamController, sessionId: String?, agent: String) {
    val state by model.state.collectAsStateWithLifecycle()
    val sample = team.isSample(state)
    DisposableEffect(sessionId, sample) {
        if (sessionId == null || sample) return@DisposableEffect onDispose {}
        val store = model.store(sessionId)
        if (!store.attached && store.entries.isEmpty() && state.sessions.none { it.id == sessionId }) {
            store.agent = agent
        }
        model.watch(store)
        onDispose { model.unwatch(store) }
    }
    LaunchedEffect(sessionId, sample) {
        if (sessionId == null || sample) return@LaunchedEffect
        val store = model.store(sessionId)
        if (!store.attached) model.attach(store)
    }
}

/** Live running status line inside a thread card: follows the holder's session and shows its current step. */
@Composable
internal fun TeamCardLiveLine(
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

/** In-sheet remote folder browser using `model.browse(path, agent)`. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun TeamFolderBrowserSheet(
    model: AppModel,
    agent: String,
    onPick: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val words = res()
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    var path by remember { mutableStateOf<String?>(null) }
    var result by remember { mutableStateOf<BrowseResult?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(path, agent) {
        error = null
        result = null
        try {
            result = model.browse(path, agent)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            error = words.errorText(e)
        }
    }
    LeashSheet(
        onDismiss = onDismiss,
        title = result?.path?.trimEnd('/')?.substringAfterLast('/')?.ifEmpty { "/" } ?: state.agentLabel(agent),
        doneLabel = TeamStrings.cancel,
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            val r = result
            if (r != null) {
                Text(state.shortPath(r.path, agent), style = Leash.type.footnote, color = c.textSecondary, modifier = Modifier.padding(horizontal = 20.dp))
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (r.parent != null) {
                        LeashButton("..", { path = r.parent }, style = ButtonStyle.Tinted, size = ButtonSize.Regular, icon = LeashIcons.back)
                    }
                    LeashButton(TeamStrings.useThisFolder, { onPick(r.path) }, Modifier.weight(1f), icon = LeashIcons.doneFilled)
                }
                LazyColumn(Modifier.fillMaxWidth().height(340.dp), contentPadding = PaddingValues(vertical = 8.dp)) {
                    itemsIndexed(r.dirs, key = { _, d -> d }) { i, d ->
                        GroupRow(
                            Modifier.padding(horizontal = 16.dp).clip(LeashShapes.row).background(c.bgRaised),
                            last = i == r.dirs.lastIndex,
                            onClick = { path = r.path.trimEnd('/') + "/" + d },
                        ) {
                            Icon(LeashIcons.folder, null, Modifier.size(20.dp), tint = c.accent)
                            Text(d, style = Leash.type.body, color = c.textPrimary, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                            Icon(LeashIcons.chevronRight, null, Modifier.size(16.dp), tint = c.textTertiary)
                        }
                    }
                }
            } else if (error != null) {
                Box(Modifier.padding(16.dp)) { TeamFormError(error.orEmpty()) }
            } else {
                LoadingState(TeamStrings.connecting)
            }
        }
    }
}
