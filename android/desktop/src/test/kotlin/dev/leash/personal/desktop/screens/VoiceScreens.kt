package dev.leash.personal.desktop.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.PendingRequest
import dev.leash.personal.core.voice.VoiceInputSnapshot
import dev.leash.personal.desktop.ambient.AmbientPillActions
import dev.leash.personal.desktop.ambient.AmbientPillSurface
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.ambient.AmbientActivity
import dev.leash.personal.ui.ambient.AmbientBadge
import dev.leash.personal.ui.ambient.AmbientOption
import dev.leash.personal.ui.ambient.AmbientPillContent
import dev.leash.personal.ui.ambient.AmbientSubtitle
import dev.leash.personal.ui.ambient.AmbientTitle
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalReduceMotion
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject

/** The voice and ambient-pill screens: a dictation frozen in the composer, and the pill's states drawn without a window. */
internal object VoiceScreens {
    const val CHAT = "demo-refactor"

    /** demo-refactor's composer dictating: typed text, settled speech, words still appearing, a fixed input level (no microphone). */
    val recording = VoiceInputSnapshot(
        isRecording = true,
        audioLevel = 0.62f,
        activeOwnerId = "chat.$CHAT",
        activeBasePrefix = "Before the release, ",
        liveSettledText = "move the voice field into the composer card so it keeps its height, and",
        liveRevealedText = " check the 中文 punctuation",
        // everything said so far has settled (a cascade still running would wait on real time, which a render doesn't have)
        polishCascadeStartIndex = "move the voice field into the composer card so it keeps its height, and".length,
    )

    /** The microphone still opening, nothing typed: the spinner and "Connecting to the microphone…" in the field. */
    val connecting = VoiceInputSnapshot(isPreparingMicrophone = true, activeOwnerId = "chat.$CHAT")

    /** The microphone slow to open under typed text: no caret, the waiting line under the text. */
    val waiting = VoiceInputSnapshot(
        isPreparingMicrophone = true, isSlowMicrophoneHandshake = true, activeOwnerId = "chat.$CHAT",
        activeBasePrefix = "Before the release, ",
    )

    /** demo-refactor's composer frozen on [snapshot]. */
    @Composable
    fun Dictating(shell: DesktopShell, snapshot: VoiceInputSnapshot) {
        // each render is a new composition, and leaving the chat stops the dictation: freeze it again before the window composes
        remember { shell.voice.showForSnapshot(snapshot) }
        // the words still appearing are drawn where their reveal ends: the chat screens' renders lose their running
        // animations (DesktopTranscript's follow-the-end scroll throws during the first frames' measure)
        CompositionLocalProvider(LocalReduceMotion provides true) { DesktopRoot(shell) }
    }

    private val permission = PendingRequest(
        key = "p1", agentId = "claude", method = "session/request_permission", sessionId = CHAT,
        params = buildJsonObject {
            putJsonObject("toolCall") {
                put("title", "Run tests")
                putJsonObject("rawInput") { put("command", "./gradlew :desktop:test --continue") }
            }
        },
    )

    private val question = PendingRequest(
        key = "q1", agentId = "codex", method = "session/elicitation", sessionId = "demo-changes",
        params = buildJsonObject { put("message", "Which branch should the release notes cover?") },
    )

    private fun base(mode: AmbientPillContent.Mode) = AmbientPillContent(
        connected = true, pending = null, pendingCount = 0, runningCount = 0, runningAgents = emptyList(), activeAgent = "agy",
        targetSessionId = null, title = AmbientTitle.Leash, subtitle = null, badge = null, activity = AmbientActivity.Working,
        tokensPerSecond = null, elapsedSeconds = null, readyAgents = 3, commandPreview = null, allow = null, deny = null,
    ).let {
        when (mode) {
            AmbientPillContent.Mode.Idle -> it
            AmbientPillContent.Mode.Running -> it.copy(
                runningCount = 2, runningAgents = listOf("claude", "codex"), activeAgent = "claude", targetSessionId = CHAT,
                title = AmbientTitle.Conversation("Refactor the composer"), subtitle = AmbientSubtitle.Folder("Leash"),
                badge = AmbientBadge.Active(2), activity = AmbientActivity.Streaming(12_400), tokensPerSecond = 46.0,
            )
            AmbientPillContent.Mode.Pending -> it.copy(
                pending = permission, pendingCount = 2, activeAgent = "claude", targetSessionId = CHAT,
                title = AmbientTitle.Conversation("Refactor the composer"), subtitle = AmbientSubtitle.Folder("Leash"),
                badge = AmbientBadge.MorePending(1), commandPreview = "./gradlew :desktop:test --continue",
                allow = AmbientOption("allow", "allow_once"), deny = AmbientOption("reject", "reject_once"),
            )
        }
    }

    private val pills: List<Pair<AmbientPillContent, Boolean>> = listOf(
        base(AmbientPillContent.Mode.Idle) to false,
        base(AmbientPillContent.Mode.Idle).copy(connected = false, subtitle = AmbientSubtitle.Disconnected, readyAgents = 0) to false,
        base(AmbientPillContent.Mode.Running) to false,
        base(AmbientPillContent.Mode.Running).copy(runningCount = 1, badge = null, tokensPerSecond = null) to false,
        base(AmbientPillContent.Mode.Pending) to false,
        base(AmbientPillContent.Mode.Pending).copy(pending = question, pendingCount = 1, activeAgent = "codex", badge = null, commandPreview = null, allow = null, deny = null) to false,
        base(AmbientPillContent.Mode.Pending) to true,
        base(AmbientPillContent.Mode.Pending).copy(
            pending = question, pendingCount = 1, activeAgent = "codex", targetSessionId = "demo-changes",
            title = AmbientTitle.ApprovalRequested, subtitle = null, badge = null, commandPreview = null, allow = null, deny = null,
        ) to true,
        base(AmbientPillContent.Mode.Running) to true,
        base(AmbientPillContent.Mode.Running).copy(activity = AmbientActivity.Subagent("Explore the voice files"), tokensPerSecond = null, elapsedSeconds = 95.0, badge = null, runningCount = 1) to true,
        base(AmbientPillContent.Mode.Idle) to true,
        base(AmbientPillContent.Mode.Idle).copy(connected = false, subtitle = AmbientSubtitle.Disconnected, readyAgents = 0) to true,
    )

    /** Every pill state over the page colour: compact ones in a row, then the hover cards in two columns. */
    @Composable
    fun Pills(shell: DesktopShell) {
        val c = Leash.colors
        val state = shell.model.state.value
        Box(Modifier.fillMaxSize().background(Brush.linearGradient(listOf(c.bgBase, c.accent.copy(alpha = 0.25f), c.bgBase)))) {
            DesktopTheme(dark = true) {
                Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    val (compact, cards) = pills.partition { !it.second }
                    compact.chunked(3).forEach { row ->
                        Row(horizontalArrangement = Arrangement.spacedBy(18.dp), verticalAlignment = Alignment.Top) {
                            row.forEach { (content, _) -> AmbientPillSurface(content, expanded = false, pinned = false, live = false, agentLabel = state::agentLabel, actions = AmbientPillActions()) }
                        }
                    }
                    cards.chunked(2).forEach { row ->
                        Row(horizontalArrangement = Arrangement.spacedBy(28.dp), verticalAlignment = Alignment.Top) {
                            row.forEachIndexed { i, (content, _) -> AmbientPillSurface(content, expanded = true, pinned = i == 0, live = false, agentLabel = state::agentLabel, actions = AmbientPillActions()) }
                        }
                    }
                }
            }
        }
    }
}
