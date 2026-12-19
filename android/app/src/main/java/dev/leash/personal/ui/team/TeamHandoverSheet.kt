package dev.leash.personal.ui.team

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.team.TEAM_NEEDS_FOLDER_CODE
import dev.leash.personal.core.team.TeamController
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.Spinner
import dev.leash.personal.ui.design.rememberHaptics
import dev.leash.personal.ui.design.components.ButtonStyle
import dev.leash.personal.ui.design.components.GroupCard
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.SectionFooter
import dev.leash.personal.ui.design.components.SectionHeader
import dev.leash.personal.ui.design.components.TextArea
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import dev.leash.personal.text.res
import dev.leash.personal.text.errorText

/** What the unified hand-over sheet does (mirrors `IOSTeamHandoverMode`). */
sealed interface TeamHandoverMode {
    data class HandOver(val threadId: String, val to: String? = null) : TeamHandoverMode
    data class Assign(val threadId: String, val to: String? = null) : TeamHandoverMode
    data class Restart(val threadId: String, val agent: String) : TeamHandoverMode
    data class Escalate(val sessionId: String, val fromAgent: String, val title: String, val to: String? = null) : TeamHandoverMode

    val threadIdOrNull: String?
        get() = when (this) {
            is HandOver -> threadId
            is Assign -> threadId
            is Restart -> threadId
            is Escalate -> null
        }
}

/**
 * Unified modal sheet for Hand Over, Assign, Restart Clean Context, and Escalate standalone chat.
 * Mirrors `ios/Leash/Views/Team/IOSTeamHandoverSheet.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TeamHandoverSheet(
    model: AppModel,
    team: TeamController,
    mode: TeamHandoverMode,
    onDismiss: () -> Unit,
    onDone: (String) -> Unit = {},
) {
    val words = res()
    val state by model.state.collectAsStateWithLifecycle()
    val sample by team.sampleState.collectAsStateWithLifecycle()
    val board = remember(state, sample) { team.board(state, sample) }
    val thread = mode.threadIdOrNull?.let { board.thread(it) }
    val isRestart = mode is TeamHandoverMode.Restart
    val isAssign = mode is TeamHandoverMode.Assign
    val from = when (mode) {
        is TeamHandoverMode.Escalate -> mode.fromAgent
        else -> thread?.holder
    }
    val candidates = remember(board.members, from, isRestart) {
        board.members.filter { it.id != from || isRestart }
    }

    var target by remember(mode) { mutableStateOf("") }
    var question by remember(mode) { mutableStateOf("") }
    var folder by remember(mode) { mutableStateOf("") }
    var needsFolder by remember(mode) { mutableStateOf(false) }
    var busy by remember(mode) { mutableStateOf(false) }
    var error by remember(mode) { mutableStateOf<String?>(null) }
    var browsing by remember(mode) { mutableStateOf(false) }
    var loaded by remember(mode) { mutableStateOf(false) }

    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()

    LaunchedEffect(mode, loaded) {
        if (loaded) return@LaunchedEffect
        loaded = true
        when (mode) {
            is TeamHandoverMode.HandOver -> {
                target = mode.to ?: thread?.usual?.takeIf { it != from } ?: board.members.firstOrNull { it.id != from }?.id.orEmpty()
                question = thread?.ask.orEmpty()
            }
            is TeamHandoverMode.Assign -> {
                target = mode.to ?: thread?.usual?.takeIf { it != from } ?: board.members.firstOrNull { it.id != from }?.id.orEmpty()
                question = thread?.ask.orEmpty()
            }
            is TeamHandoverMode.Restart -> {
                target = mode.agent
                question = thread?.ask.orEmpty()
            }
            is TeamHandoverMode.Escalate -> {
                target = mode.to ?: board.members.firstOrNull { it.id != from }?.id.orEmpty()
            }
        }
        folder = board.member(target)?.home.orEmpty()
    }

    val targetName = board.name(target)
    val sheetTitle = when (mode) {
        is TeamHandoverMode.HandOver -> TeamStrings.handOver
        is TeamHandoverMode.Assign -> TeamStrings.assignThread
        is TeamHandoverMode.Restart -> TeamStrings.newConversation
        is TeamHandoverMode.Escalate -> TeamStrings.handTitleOver(mode.title)
    }
    val confirmLabel = when (mode) {
        is TeamHandoverMode.Restart -> TeamStrings.continueAction
        is TeamHandoverMode.Assign -> TeamStrings.start
        is TeamHandoverMode.HandOver -> if (from == null) TeamStrings.start else TeamStrings.handOver
        is TeamHandoverMode.Escalate -> TeamStrings.handOver
    }
    val explanation = when (mode) {
        is TeamHandoverMode.Restart -> TeamStrings.restartExplain(targetName)
        is TeamHandoverMode.Escalate -> TeamStrings.escalateExplain(from?.let { board.name(it) }.orEmpty(), targetName)
        else -> if (from != null) TeamStrings.handOverShortExplain(board.name(from)) else TeamStrings.assignExplain(targetName)
    }
    val canConfirm = !busy && target.isNotEmpty() && (!needsFolder || folder.isNotBlank()) && (thread != null || mode.threadIdOrNull == null)

    fun submit() {
        if (!canConfirm) return
        busy = true
        error = null
        val namedFolder = if (needsFolder) folder.trim() else null
        val toAgent = target
        val q = question
        scope.launch {
            try {
                val tid = when (mode) {
                    is TeamHandoverMode.HandOver -> {
                        team.handOver(mode.threadId, to = toAgent, question = q, folder = namedFolder)
                        mode.threadId
                    }
                    is TeamHandoverMode.Assign -> {
                        team.handOver(mode.threadId, to = toAgent, question = q, folder = namedFolder)
                        mode.threadId
                    }
                    is TeamHandoverMode.Restart -> {
                        team.handOver(mode.threadId, to = mode.agent, question = q, fresh = true)
                        mode.threadId
                    }
                    is TeamHandoverMode.Escalate -> {
                        team.promoteAndHandOver(mode.sessionId, mode.fromAgent, toAgent, q, namedFolder)
                    }
                }
                haptics.touch(Haptic.Success)
                onDismiss()
                onDone(tid)
            } catch (e: CancellationException) {
                throw e
            } catch (e: BridgeError) {
                if (e.code == TEAM_NEEDS_FOLDER_CODE) {
                    needsFolder = true
                    haptics.touch(Haptic.Warning)
                } else {
                    error = words.errorText(e)
                    haptics.touch(Haptic.Error)
                }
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
        title = sheetTitle,
        doneLabel = TeamStrings.cancel,
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .navigationBarsPadding()
                .verticalScroll(rememberScrollState())
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (!isRestart) {
                SectionHeader(if (isAssign) TeamStrings.giveToHeader else TeamStrings.handToHeader)
                TeamAgentPods(
                    members = candidates,
                    board = board,
                    team = team,
                    state = state,
                    selected = target,
                    onSelect = { next ->
                        target = next
                        needsFolder = false
                        error = null
                        folder = board.member(next)?.home.orEmpty()
                    },
                    usual = thread?.usual,
                )
            }
            SectionHeader(TeamStrings.instruction)
            GroupCard {
                TextArea(
                    value = question,
                    onValueChange = { question = it },
                    placeholder = TeamStrings.whatShouldWorkOn(targetName),
                    maxLines = 6,
                    modifier = Modifier.padding(12.dp),
                )
            }
            SectionFooter(explanation)

            AnimatedVisibility(needsFolder) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    SectionHeader(TeamStrings.folderOnComputer(targetName))
                    GroupCard {
                        TeamFolderField(
                            state = state,
                            isSample = team.isSample(state),
                            agent = target,
                            folder = folder,
                            onFolderChange = { folder = it },
                            placeholder = TeamStrings.folderOnComputer(targetName),
                            onBrowse = { browsing = true },
                            modifier = Modifier.padding(12.dp),
                        )
                    }
                    SectionFooter(TeamStrings.remoteFolderHint(targetName))
                }
            }

            error?.let { err ->
                GroupCard { TeamFormError(err, Modifier.padding(14.dp)) }
            }

            Spacer(Modifier.height(8.dp))
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                LeashButton(TeamStrings.cancel, onDismiss, Modifier.weight(1f), style = ButtonStyle.Tinted)
                if (busy) {
                    Row(Modifier.weight(1f), horizontalArrangement = Arrangement.Center) { Spinner(size = 20.dp, color = Leash.colors.accent) }
                } else {
                    LeashButton(confirmLabel, ::submit, Modifier.weight(1f), enabled = canConfirm)
                }
            }
        }
    }

    if (browsing && target.isNotEmpty()) {
        TeamFolderBrowserSheet(
            model = model,
            agent = target,
            onPick = { picked -> folder = picked; browsing = false },
            onDismiss = { browsing = false },
        )
    }
}
