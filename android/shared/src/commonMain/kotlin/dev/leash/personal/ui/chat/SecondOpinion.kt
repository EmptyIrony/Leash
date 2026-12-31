package dev.leash.personal.ui.chat

import dev.leash.personal.core.AgentInfo
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.protocol.SessionWorkspaceRef
import dev.leash.personal.core.workspaceOf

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

    /** Where the review runs: a conversation in a desktop's folder is reviewed right there, on that desktop. */
    data class Place(val cwd: String, val workspace: SessionWorkspaceRef?)

    fun placeFor(store: ChatStore, targetAgent: String, state: AppState): Place {
        val workspace = state.workspaceOf(store.sessionId)
        if (workspace != null) return Place(workspace.root, workspace)
        return Place(resolveWorkspace(store.cwd, store.agent, targetAgent, state), null)
    }

    /** For a folder on the bridge's computer: the same one as [targetAgent] sees it. */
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
