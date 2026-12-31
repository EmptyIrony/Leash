package dev.leash.personal.desktop.screens

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import dev.leash.personal.core.voice.VoiceInputSnapshot
import dev.leash.personal.desktop.app.DesktopRoot
import dev.leash.personal.desktop.app.DesktopShell
import dev.leash.personal.ui.design.LocalReduceMotion

/** The voice screens: a dictation frozen in the composer. */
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
}
