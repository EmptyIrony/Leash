package dev.leash.personal.desktop.voice

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.MicOff
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.voice.GeminiTranscribeClient
import dev.leash.personal.core.voice.GeminiTranscribeConfig
import dev.leash.personal.core.voice.GeminiTranscriptionMode
import dev.leash.personal.core.voice.MicrophoneFailure
import dev.leash.personal.core.voice.VoiceDictation
import dev.leash.personal.core.voice.VoiceInputSnapshot
import dev.leash.personal.core.voice.VoiceLocaleChoice
import dev.leash.personal.core.voice.VoiceMicrophone
import dev.leash.personal.core.voice.VoiceNotice
import dev.leash.personal.core.voice.VoiceTranscriber
import dev.leash.personal.core.voice.VoiceVocabulary
import dev.leash.personal.desktop.res.Res
import dev.leash.personal.desktop.res.voice_capture_failed
import dev.leash.personal.desktop.res.voice_capture_lost
import dev.leash.personal.desktop.res.voice_device_changed
import dev.leash.personal.desktop.res.voice_mic_denied
import dev.leash.personal.desktop.res.voice_mic_failed
import dev.leash.personal.desktop.res.voice_mic_failed_device
import dev.leash.personal.desktop.res.voice_mic_format
import dev.leash.personal.desktop.res.voice_mic_format_device
import dev.leash.personal.desktop.res.voice_mic_timeout
import dev.leash.personal.desktop.res.voice_mic_timeout_device
import dev.leash.personal.desktop.res.voice_missing_key
import dev.leash.personal.desktop.res.voice_no_mic
import dev.leash.personal.desktop.ui.DesktopToasts
import dev.leash.personal.desktop.ui.ToastTint
import dev.leash.personal.ui.design.LeashIcons
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import org.jetbrains.compose.resources.getString

/**
 * Voice input for the window's composers (ios MacVoiceInput.shared): the shared [VoiceDictation] streaming the PC's
 * microphone to Google AI Studio (`gemini-transcribe-live-1`) with the key, mode, language and vocabulary from Settings.
 * What goes wrong shows as a toast. One per window ([dev.leash.personal.desktop.app.DesktopShell.voice]); [scope] runs on
 * the model's thread. On-device SenseVoice is not offered on Windows.
 */
class DesktopVoiceInput(
    private val scope: CoroutineScope,
    microphone: () -> VoiceMicrophone = ::JavaSoundMicrophone,
    transcriber: () -> VoiceTranscriber = { GeminiTranscribeClient(scope) },
) {
    private val dictation = VoiceDictation(scope, microphone, transcriber, nowMs = { System.nanoTime() / 1_000_000 })

    val state: StateFlow<VoiceInputSnapshot> = dictation.state

    fun isRecording(ownerId: String): Boolean = dictation.isRecording(ownerId)

    fun isActivelyCapturing(ownerId: String): Boolean = dictation.isActivelyCapturing(ownerId)

    /** Starts dictating into [ownerId]'s composer onto [currentDraft], or stops (finalizing) when it already dictates there. */
    fun toggle(model: AppModel, ownerId: String, currentDraft: String, onUpdate: (String) -> Unit) =
        dictation.toggle(ownerId, currentDraft, config(model), onUpdate, ::notify)

    /** Auto → 中 → EN → Auto; a running dictation starts over in the new language, keeping what was said. */
    fun switchLocale(model: AppModel, currentDraft: String, onUpdate: (String) -> Unit) {
        model.setVoiceLocale(VoiceLocaleChoice.fromStored(model.state.value.voiceLocale).next.storedValue)
        dictation.restart(config(model), currentDraft, onUpdate, ::notify)
    }

    /** Stops dictating; [skipFinalDecode] drops the words still in flight (a send, leaving the conversation). */
    fun stop(skipFinalDecode: Boolean = false) = dictation.stop(skipFinalDecode)

    /** Stops [ownerId]'s dictation, if it has one. */
    fun stopIfRecording(ownerId: String, skipFinalDecode: Boolean = false) {
        if (isRecording(ownerId)) stop(skipFinalDecode)
    }

    /** Shows [snapshot] as a dictation with no microphone or service (off-screen renders). */
    fun showForSnapshot(snapshot: VoiceInputSnapshot) = dictation.showForSnapshot(snapshot)

    private fun config(model: AppModel): GeminiTranscribeConfig {
        val s = model.state.value
        return GeminiTranscribeConfig(
            apiKey = s.voiceApiKey.trim(),
            languageCodes = VoiceLocaleChoice.fromStored(s.voiceLocale).geminiLanguageCodes,
            mode = GeminiTranscriptionMode.fromStored(s.voiceMode),
            customVocabulary = VoiceVocabulary.effective(s.voiceCustomVocabulary),
        )
    }

    private fun notify(notice: VoiceNotice) {
        scope.launch {
            val mic = Icons.Rounded.MicOff
            when (notice) {
                VoiceNotice.MissingApiKey -> DesktopToasts.show(getString(Res.string.voice_missing_key), Icons.Rounded.Key, ToastTint.Attention)
                is VoiceNotice.Transcription -> DesktopToasts.show(notice.message, LeashIcons.warning, ToastTint.Danger)
                is VoiceNotice.MicrophoneTimeout -> DesktopToasts.show(
                    notice.deviceName?.takeIf { it.isNotEmpty() }?.let { getString(Res.string.voice_mic_timeout_device, it) } ?: getString(Res.string.voice_mic_timeout),
                    mic, ToastTint.Attention,
                )
                is VoiceNotice.Microphone -> when (val f = notice.failure) {
                    MicrophoneFailure.PermissionDenied -> DesktopToasts.show(getString(Res.string.voice_mic_denied), mic, ToastTint.Attention)
                    MicrophoneFailure.NoInputDevice -> DesktopToasts.show(getString(Res.string.voice_no_mic), mic, ToastTint.Attention)
                    is MicrophoneFailure.InvalidFormat -> DesktopToasts.show(
                        f.deviceName?.takeIf { it.isNotEmpty() }?.let { getString(Res.string.voice_mic_format_device, it) } ?: getString(Res.string.voice_mic_format),
                        mic, ToastTint.Attention,
                    )
                    is MicrophoneFailure.StartFailed -> DesktopToasts.show(
                        f.deviceName?.takeIf { it.isNotEmpty() }?.let { getString(Res.string.voice_mic_failed_device, it, f.detail) } ?: getString(Res.string.voice_mic_failed, f.detail),
                        mic, ToastTint.Danger,
                    )
                    is MicrophoneFailure.CaptureFailed -> DesktopToasts.show(
                        f.detail?.let { getString(Res.string.voice_capture_failed, it) } ?: getString(Res.string.voice_capture_lost),
                        mic, ToastTint.Danger,
                    )
                    MicrophoneFailure.DeviceChanged -> DesktopToasts.show(getString(Res.string.voice_device_changed), mic, ToastTint.Attention)
                }
            }
        }
    }
}
