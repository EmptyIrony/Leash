package dev.leash.personal.core.voice

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.SystemClock
import androidx.core.content.ContextCompat
import dev.leash.personal.core.AppModel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Android voice-to-text into a composer: the shared [VoiceDictation] (Google AI Studio `gemini-transcribe-live-1` over the
 * Gemini Live API, paced reveal and in-place SMART polish, as `IOSVoiceInput`) on the phone's microphone ([AudioRecord]),
 * with its notices worded by [VoiceStrings].
 */
class AndroidVoiceInput(
    private val mainScope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
) {
    private val dictation = VoiceDictation(
        scope = mainScope,
        microphone = { AudioRecordMicrophone(mainScope) },
        transcriber = { GeminiTranscribeClient(scope = mainScope) },
        nowMs = SystemClock::elapsedRealtime,
    )

    val state: StateFlow<VoiceInputSnapshot> = dictation.state

    fun isRecording(ownerId: String): Boolean = dictation.isRecording(ownerId)

    fun isActivelyCapturing(ownerId: String): Boolean = dictation.isActivelyCapturing(ownerId)

    /** Toggles voice dictation for [ownerId], appending spoken text cleanly onto [currentDraft]. */
    fun toggle(
        context: Context,
        model: AppModel,
        ownerId: String,
        currentDraft: String,
        onDraftUpdate: (String) -> Unit,
        onError: (String) -> Unit = {},
        onMissingApiKey: () -> Unit = {},
    ) {
        val snap = state.value
        val stopping = snap.isFinalizing || ((snap.isRecording || snap.isPreparingMicrophone) && snap.activeOwnerId == ownerId)
        val config = config(model)
        if (!stopping && config.apiKey.isNotBlank() && !hasMicPermission(context)) {
            onError(VoiceStrings.micPermissionRequired())
            return
        }
        dictation.toggle(ownerId, currentDraft, config, onDraftUpdate, notices(onError, onMissingApiKey))
    }

    /** Cycles `Auto -> Chinese -> English -> Auto`; if actively capturing and [context] is given, restarts cleanly. */
    fun cycleLocale(
        model: AppModel,
        context: Context? = null,
        currentDraft: String? = null,
        onDraftUpdate: ((String) -> Unit)? = null,
        onError: ((String) -> Unit)? = null,
    ): VoiceLocaleChoice {
        val next = VoiceLocaleChoice.fromStored(model.state.value.voiceLocale).next
        model.setVoiceLocale(next.storedValue)
        if (context != null) {
            dictation.restart(config(model), currentDraft, onDraftUpdate, onError?.let { notices(it) {} })
        }
        return next
    }

    fun stop(skipFinalDecode: Boolean = false) = dictation.stop(skipFinalDecode)

    private fun config(model: AppModel): GeminiTranscribeConfig {
        val s = model.state.value
        return GeminiTranscribeConfig(
            apiKey = s.voiceApiKey.trim(),
            languageCodes = VoiceLocaleChoice.fromStored(s.voiceLocale).geminiLanguageCodes,
            mode = GeminiTranscriptionMode.fromStored(s.voiceMode),
            customVocabulary = VoiceVocabulary.effective(s.voiceCustomVocabulary),
        )
    }

    private fun hasMicPermission(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun notices(onError: (String) -> Unit, onMissingApiKey: () -> Unit): (VoiceNotice) -> Unit = { notice ->
        when (notice) {
            VoiceNotice.MissingApiKey -> onMissingApiKey()
            is VoiceNotice.Transcription -> onError(notice.message)
            is VoiceNotice.MicrophoneTimeout -> onError(VoiceStrings.audioDeviceUnavailable())
            is VoiceNotice.Microphone -> onError(
                when (val f = notice.failure) {
                    MicrophoneFailure.PermissionDenied -> VoiceStrings.micPermissionDenied()
                    is MicrophoneFailure.StartFailed -> VoiceStrings.audioCaptureFailed(f.detail)
                    is MicrophoneFailure.CaptureFailed -> f.detail?.let(VoiceStrings::audioCaptureFailed) ?: VoiceStrings.audioDeviceUnavailable()
                    MicrophoneFailure.NoInputDevice, is MicrophoneFailure.InvalidFormat, MicrophoneFailure.DeviceChanged ->
                        VoiceStrings.audioDeviceUnavailable()
                },
            )
        }
    }

    companion object {
        val shared = AndroidVoiceInput()

        const val EXPLICITLY_CLEARED_VOCAB = VoiceVocabulary.EXPLICITLY_CLEARED

        val defaultVocabularyText: String get() = VoiceVocabulary.defaultText

        fun parseVocabulary(raw: String): List<String> = VoiceVocabulary.parse(raw)
        fun resolveVocabularyRaw(raw: String): String = VoiceVocabulary.resolveRaw(raw)
        fun effectiveVocabulary(raw: String): List<String> = VoiceVocabulary.effective(raw)
        fun appendVocabularyTerms(existingRaw: String, incomingInput: String): String =
            VoiceVocabulary.appendTerms(existingRaw, incomingInput)
    }
}

/**
 * The phone's microphone at 16 kHz mono PCM16 ([MediaRecorder.AudioSource.VOICE_RECOGNITION], else MIC). Opening is quick on
 * Android, so it is ready (or failed) before [start] returns; reads run on IO. The caller checks RECORD_AUDIO first.
 */
private class AudioRecordMicrophone(private val scope: CoroutineScope) : VoiceMicrophone {
    private var recorder: AudioRecord? = null
    private var readJob: Job? = null

    override fun start(listener: VoiceMicrophone.Listener) {
        val minBuf = AudioRecord.getMinBufferSize(SAMPLE_RATE_HZ, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (minBuf <= 0) {
            listener.onFailure(MicrophoneFailure.NoInputDevice)
            return
        }
        val rec = try {
            create(maxOf(minBuf * 2, CHUNK_BYTES * 4))
        } catch (_: SecurityException) {
            listener.onFailure(MicrophoneFailure.PermissionDenied)
            return
        } catch (e: IllegalArgumentException) {
            listener.onFailure(MicrophoneFailure.StartFailed(null, e.localizedMessage ?: e.javaClass.simpleName))
            return
        }
        if (rec == null) {
            listener.onFailure(MicrophoneFailure.NoInputDevice)
            return
        }
        try {
            rec.startRecording()
        } catch (_: SecurityException) {
            rec.release()
            listener.onFailure(MicrophoneFailure.PermissionDenied)
            return
        } catch (e: IllegalStateException) {
            rec.release()
            listener.onFailure(MicrophoneFailure.StartFailed(null, e.localizedMessage ?: e.javaClass.simpleName))
            return
        }
        recorder = rec
        listener.onReady()
        readJob = scope.launch(Dispatchers.IO) {
            val buf = ByteArray(CHUNK_BYTES)
            while (isActive) {
                val n = try {
                    rec.read(buf, 0, buf.size)
                } catch (e: Exception) {
                    listener.onInterrupted(MicrophoneFailure.CaptureFailed(e.localizedMessage ?: e.javaClass.simpleName))
                    break
                }
                if (n == AudioRecord.ERROR_INVALID_OPERATION || n == AudioRecord.ERROR_BAD_VALUE || n == AudioRecord.ERROR_DEAD_OBJECT) {
                    listener.onInterrupted(MicrophoneFailure.CaptureFailed(null))
                    break
                }
                if (n > 0) listener.onAudio(buf, n)
            }
        }
    }

    override fun stop() {
        readJob?.cancel()
        readJob = null
        val rec = recorder ?: return
        recorder = null
        runCatching { if (rec.recordingState == AudioRecord.RECORDSTATE_RECORDING) rec.stop() }
        runCatching { rec.release() }
    }

    /** Only after RECORD_AUDIO is granted (the caller checks). */
    @SuppressLint("MissingPermission")
    private fun create(bufferSize: Int): AudioRecord? {
        for (source in intArrayOf(MediaRecorder.AudioSource.VOICE_RECOGNITION, MediaRecorder.AudioSource.MIC)) {
            val rec = runCatching {
                AudioRecord(source, SAMPLE_RATE_HZ, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, bufferSize)
            }.getOrNull()
            if (rec != null && rec.state == AudioRecord.STATE_INITIALIZED) return rec
            rec?.release()
        }
        return null
    }

    private companion object {
        const val SAMPLE_RATE_HZ = VoiceAudioConstants.PCM_SAMPLE_RATE
        /** 100 ms of 16 kHz mono PCM16. */
        const val CHUNK_BYTES = VoiceAudioConstants.PCM_CHUNK_BYTES
    }
}
