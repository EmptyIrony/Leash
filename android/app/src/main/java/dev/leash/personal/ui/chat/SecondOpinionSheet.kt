package dev.leash.personal.ui.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.leash.personal.R
import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.Haptic
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.Problem
import dev.leash.personal.core.toProblem
import dev.leash.personal.text.problemText
import dev.leash.personal.text.res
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
import dev.leash.personal.ui.design.components.LeashButton
import dev.leash.personal.ui.design.components.LeashSheet
import dev.leash.personal.ui.design.components.TextArea
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

enum class ReviewFocus { FullReview, BugsAndEdges, DesignAndSimplicity }

/** Cross-agent peer review helper mirroring iOS `IOSSecondOpinion`. */
object SecondOpinion {
    data class Exchange(
        val userPrompt: String,
        val assistantReply: String,
        val changedFiles: List<String>,
    )

    fun peerAgents(state: AppState, currentAgent: String): List<AgentInfo> =
        state.agents.filter { it.id != currentAgent && it.isReady }

    fun canReview(state: AppState, store: ChatStore): Boolean {
        if (!state.isConnected || peerAgents(state, store.agent).isEmpty()) return false
        return store.entries.any { it is ChatEntry.Message && it.item.role == MessageItem.Role.Agent && it.item.hasVisibleContent }
    }

    fun extractLatestExchange(store: ChatStore): Exchange? {
        var lastAnswerIdx = -1
        for (i in store.entries.indices.reversed()) {
            val e = store.entries[i]
            if (e is ChatEntry.Message && e.item.role == MessageItem.Role.Agent && e.item.hasVisibleContent) {
                lastAnswerIdx = i
                break
            }
        }
        if (lastAnswerIdx < 0) return null

        var userIdx = -1
        for (i in lastAnswerIdx downTo 0) {
            val e = store.entries[i]
            if (e is ChatEntry.Message && e.item.role == MessageItem.Role.User && e.item.hasVisibleContent) {
                userIdx = i
                break
            }
        }

        val userPrompt = if (userIdx >= 0) (store.entries[userIdx] as ChatEntry.Message).item.text.trim() else ""
        val replyParts = mutableListOf<String>()
        val changed = linkedSetOf<String>()
        val start = if (userIdx >= 0) userIdx + 1 else 0
        for (i in start until store.entries.size) {
            when (val e = store.entries[i]) {
                is ChatEntry.Message -> {
                    if (e.item.role == MessageItem.Role.User && i > userIdx) break
                    if (e.item.role == MessageItem.Role.Agent && e.item.hasVisibleContent) replyParts += e.item.text.trim()
                }
                is ChatEntry.Tool -> {
                    val t = e.item
                    if (t.kind in listOf("edit", "delete", "move") && t.status !in listOf("failed", "pending", "in_progress")) {
                        t.editedPath?.let { changed += it }
                    }
                }
                else -> {}
            }
        }
        val reply = replyParts.joinToString("\n\n").trim()
        if (reply.isEmpty()) return null
        return Exchange(
            userPrompt = truncateHeadTail(userPrompt, 2500),
            assistantReply = truncateHeadTail(reply, 6000),
            changedFiles = changed.toList(),
        )
    }

    fun resolveWorkspace(sourceCwd: String?, sourceAgent: String, targetAgent: String, state: AppState): String {
        val targetHome = state.home(targetAgent) ?: state.bridgeHome ?: "/"
        if (sourceCwd.isNullOrEmpty()) return targetHome
        val sourceHome = state.home(sourceAgent)
        if (!sourceHome.isNullOrEmpty() && sourceCwd.startsWith(sourceHome)) {
            return targetHome.trimEnd('/') + sourceCwd.substring(sourceHome.length)
        }
        if (sourceCwd.startsWith("/config/workspace")) {
            return targetHome.trimEnd('/') + "/workspace" + sourceCwd.removePrefix("/config/workspace")
        }
        return sourceCwd
    }

    fun buildReviewPrompt(
        sourceAgentLabel: String,
        exchange: Exchange,
        focus: ReviewFocus,
        note: String,
    ): String = buildString {
        append("Please give an independent, candid peer review of the latest response from ")
        append(sourceAgentLabel)
        append(".\n\n")
        when (focus) {
            ReviewFocus.FullReview -> append("Focus: Full technical review — check correctness, edge cases, design trade-offs, and missed risks.\n")
            ReviewFocus.BugsAndEdges -> append("Focus: Bugs & edge cases — hunt for subtle defects, race conditions, failure modes, and invalid assumptions.\n")
            ReviewFocus.DesignAndSimplicity -> append("Focus: Design & simplicity — critique architecture, unnecessary complexity, and cleaner alternatives.\n")
        }
        val trimmedNote = note.trim()
        if (trimmedNote.isNotEmpty()) {
            append("Additional instructions: ").append(trimmedNote).append("\n")
        }
        if (exchange.changedFiles.isNotEmpty()) {
            append("\nFiles modified in this turn:\n")
            exchange.changedFiles.take(15).forEach { append("- ").append(it).append("\n") }
        }
        if (exchange.userPrompt.isNotEmpty()) {
            append("\n### Original Prompt\n").append(exchange.userPrompt).append("\n")
        }
        append("\n### ").append(sourceAgentLabel).append("'s Response\n").append(exchange.assistantReply)
    }

    private fun truncateHeadTail(text: String, maxChars: Int): String {
        if (text.length <= maxChars) return text
        val head = (maxChars * 0.65).toInt()
        val tail = maxChars - head - 24
        return text.take(head) + "\n… [truncated] …\n" + text.takeLast(tail.coerceAtLeast(100))
    }
}

/**
 * Cross-agent peer review modal sheet mirroring iOS `IOSSecondOpinionSheet.swift`.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SecondOpinionSheet(
    model: AppModel,
    store: ChatStore,
    onDismiss: () -> Unit,
    onCreated: (String) -> Unit,
) {
    val state by model.state.collectAsStateWithLifecycle()
    val c = Leash.colors
    val scope = rememberCoroutineScope()
    val haptics = rememberHaptics()

    val peers = remember(state.agents, store.agent) { SecondOpinion.peerAgents(state, store.agent) }
    val exchange = remember(store.entries.size) { SecondOpinion.extractLatestExchange(store) }
    var selectedPeer by remember(peers) { mutableStateOf(peers.firstOrNull()?.id ?: "") }
    var focus by remember { mutableStateOf(ReviewFocus.FullReview) }
    var note by remember { mutableStateOf("") }
    var submitting by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<Problem?>(null) }

    fun launchReview() {
        val ex = exchange ?: return
        val targetId = selectedPeer.takeIf { it.isNotEmpty() } ?: return
        if (submitting) return
        submitting = true
        error = null
        scope.launch {
            try {
                val cwd = SecondOpinion.resolveWorkspace(store.cwd, store.agent, targetId, state)
                val newId = model.newSession(cwd, targetId)
                val targetStore = model.store(newId)
                val prompt = SecondOpinion.buildReviewPrompt(state.agentLabel(store.agent), ex, focus, note)
                model.send(targetStore, prompt)
                haptics.touch(Haptic.Medium)
                onCreated(newId)
            } catch (e: CancellationException) {
                submitting = false
                throw e
            } catch (e: Exception) {
                error = e.toProblem()
                submitting = false
                haptics.touch(Haptic.Error)
            }
        }
    }

    LeashSheet(
        onDismiss = onDismiss,
        title = stringResource(R.string.second_opinion),
        doneLabel = stringResource(R.string.cancel),
        onDone = onDismiss,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(horizontal = 16.dp)
                .padding(top = 4.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text(stringResource(R.string.second_opinion_subtitle, state.agentLabel(store.agent)), style = Leash.type.footnote, color = c.textSecondary)

            // Reviewer agent selector
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(stringResource(R.string.second_opinion_reviewer), style = Leash.type.footnote.semibold(), color = c.textSecondary)
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    peers.forEach { peer ->
                        val on = peer.id == selectedPeer
                        val tint = c.agentTint(peer.id)
                        Row(
                            Modifier
                                .pressable(scale = PressScale.Compact) { haptics.touch(Haptic.Selection); selectedPeer = peer.id }
                                .clip(LeashShapes.capsule)
                                .background(if (on) tint.copy(alpha = 0.16f) else c.bgRaised)
                                .border(1.2.dp, if (on) tint.copy(alpha = 0.60f) else c.hairline, LeashShapes.capsule)
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            AgentIcon(peer.id, 15.dp)
                            Text(peer.label, style = if (on) Leash.type.footnote.semibold() else Leash.type.footnote, color = c.textPrimary)
                        }
                    }
                }
            }

            // Focus selector
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(stringResource(R.string.second_opinion_focus), style = Leash.type.footnote.semibold(), color = c.textSecondary)
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf(
                        ReviewFocus.FullReview to R.string.review_focus_full,
                        ReviewFocus.BugsAndEdges to R.string.review_focus_bugs,
                        ReviewFocus.DesignAndSimplicity to R.string.review_focus_design,
                    ).forEach { (f, labelRes) ->
                        val on = focus == f
                        Box(
                            Modifier
                                .pressable(scale = PressScale.Compact) { haptics.touch(Haptic.Selection); focus = f }
                                .clip(LeashShapes.capsule)
                                .background(if (on) c.accent.copy(alpha = 0.16f) else c.bgRaised)
                                .border(1.dp, if (on) c.accent.copy(alpha = 0.55f) else c.hairline, LeashShapes.capsule)
                                .padding(horizontal = 12.dp, vertical = 7.dp),
                        ) {
                            Text(stringResource(labelRes), style = if (on) Leash.type.footnote.semibold() else Leash.type.footnote, color = if (on) c.accent else c.textSecondary)
                        }
                    }
                }
            }

            // Optional note
            TextArea(
                value = note,
                onValueChange = { note = it },
                placeholder = stringResource(R.string.second_opinion_note_placeholder),
                maxLines = 3,
            )

            // Extracted exchange preview
            exchange?.let { ex ->
                Column(
                    Modifier
                        .fillMaxWidth()
                        .clip(LeashShapes.row)
                        .background(c.bgSunken)
                        .border(1.dp, c.hairline, LeashShapes.row)
                        .padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Text(stringResource(R.string.second_opinion_excerpt), style = Leash.type.caption.semibold(), color = c.textSecondary, modifier = Modifier.weight(1f))
                        if (ex.changedFiles.isNotEmpty()) {
                            Text(
                                pluralStringResource(R.plurals.files_changed, ex.changedFiles.size, ex.changedFiles.size),
                                style = Leash.type.caption2.medium(),
                                color = c.accent,
                            )
                        }
                    }
                    Text(
                        ex.assistantReply.replace("\n", " "),
                        style = Leash.type.footnote,
                        color = c.textSecondary,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            error?.let { e ->
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(LeashIcons.failed, null, Modifier.size(16.dp), tint = c.danger)
                    Text(res().problemText(e), style = Leash.type.footnote, color = c.danger)
                }
            }

            LeashButton(
                text = if (submitting) stringResource(R.string.starting) else stringResource(R.string.second_opinion_ask, state.agentLabel(selectedPeer)),
                onClick = ::launchReview,
                modifier = Modifier.fillMaxWidth(),
                icon = LeashIcons.secondOpinion,
                enabled = !submitting && selectedPeer.isNotEmpty() && exchange != null,
            )
        }
    }
}
