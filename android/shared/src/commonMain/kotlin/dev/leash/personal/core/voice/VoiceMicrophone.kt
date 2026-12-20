package dev.leash.personal.core.voice

/**
 * The platform's microphone for [VoiceDictation]: opens the default input and streams 16 kHz mono 16-bit little-endian PCM
 * (ios AudioEngineWorker). Nothing may touch the audio hardware before [start].
 */
interface VoiceMicrophone {
    /**
     * Opens the default input, off the caller's thread when that can block (a Bluetooth input waking up). The listener may be
     * called on any thread: first [Listener.onDevice] when the input has a name, then [Listener.onReady] or
     * [Listener.onFailure], then [Listener.onAudio] until [stop] or [Listener.onInterrupted].
     */
    fun start(listener: Listener)

    /** Stops capturing and releases the input; safe at any time, also while it is still opening. */
    fun stop()

    interface Listener {
        fun onDevice(name: String?)
        fun onReady()
        fun onFailure(failure: MicrophoneFailure)
        /** [length] bytes of [pcm]; the buffer may be reused once this returns. */
        fun onAudio(pcm: ByteArray, length: Int)
        /** Capture ended on its own: the input changed ([MicrophoneFailure.DeviceChanged]) or failed. */
        fun onInterrupted(failure: MicrophoneFailure)
    }
}

/** Why the microphone could not start or stopped (kinds: each app words them). */
sealed interface MicrophoneFailure {
    /** The system does not let Leash use the microphone. */
    data object PermissionDenied : MicrophoneFailure
    /** No input device. */
    data object NoInputDevice : MicrophoneFailure
    /** The input offers no format Leash can record. */
    data class InvalidFormat(val deviceName: String?) : MicrophoneFailure
    /** Opening the input failed ([detail]: the platform's own message, for the user). */
    data class StartFailed(val deviceName: String?, val detail: String) : MicrophoneFailure
    /** Reading from the input failed mid-capture ([detail] null: the device went away). */
    data class CaptureFailed(val detail: String?) : MicrophoneFailure
    /** The input or its format changed mid-capture. */
    data object DeviceChanged : MicrophoneFailure
}

/** What a dictation tells the user about (kinds: each app words them, as a toast or a snackbar). */
sealed interface VoiceNotice {
    /** AI Studio needs an API key and none is set. */
    data object MissingApiKey : VoiceNotice
    data class Microphone(val failure: MicrophoneFailure) : VoiceNotice
    /** The input did not open within 15 s. */
    data class MicrophoneTimeout(val deviceName: String?) : VoiceNotice
    /** The transcription service failed ([message]: already worded by [GeminiTranscribeClient]). */
    data class Transcription(val message: String) : VoiceNotice
}

/** A live transcription session ([GeminiTranscribeClient]): audio in, interim and final text out. */
interface VoiceTranscriber {
    var onReady: (() -> Unit)?
    /** Interim speech or a finalized segment. */
    var onTranscript: ((GeminiTranscribeUpdate) -> Unit)?
    /** Finalization after [finish] completed with this text. */
    var onFinalized: ((String) -> Unit)?
    var onError: ((String) -> Unit)?

    fun connect(config: GeminiTranscribeConfig)
    /** One chunk of 16 kHz mono PCM16. */
    fun sendAudio(pcm16Data: ByteArray)
    /** Ends the audio so the service flushes its last words, then closes. */
    fun finish(trailingAudio: ByteArray = ByteArray(0))
    fun disconnect(graceful: Boolean = true)
}
