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
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.min

/**
 * Real-time Android voice-to-text controller backed by Google AI Studio (`gemini-transcribe-live-1`)
 * over Gemini Live API WebSocket, with character-by-character reveal pacing and in-place SMART polish
 * crystallization matching `IOSVoiceInput`.
 */
class AndroidVoiceInput(
    private val mainScope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
) {
    private val _state = MutableStateFlow(VoiceInputSnapshot())
    val state: StateFlow<VoiceInputSnapshot> = _state.asStateFlow()

    private val pcmBuffer = Pcm16ChunkBuffer(PCM_CHUNK_BYTES)
    private var audioRecord: AudioRecord? = null
    private var audioReadJob: Job? = null
    private var geminiClient: GeminiTranscribeClient? = null
    private var pacerJob: Job? = null
    private var polishCompletionJob: Job? = null

    private var lastAudioLevelPublishMs: Long = 0L
    private var basePrefix: String = ""
    private var latestWindowText: String = ""
    private var onTextUpdate: ((String) -> Unit)? = null
    private var onErrorNotice: ((String) -> Unit)? = null
    private var startGeneration: Long = 0L

    fun isRecording(ownerId: String): Boolean = _state.value.isRecording(ownerId)

    fun isActivelyCapturing(ownerId: String): Boolean = _state.value.isActivelyCapturing(ownerId)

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
        val snap = _state.value
        if (snap.isFinalizing) return
        if (snap.isShowingPolishCompletion) stop(skipFinalDecode = true)

        val current = _state.value
        if (current.isRecording && current.activeOwnerId == ownerId) {
            stop(skipFinalDecode = false)
            return
        }
        if (current.isRecording) stop(skipFinalDecode = true)

        start(context, model, ownerId, currentDraft, onDraftUpdate, onError, onMissingApiKey)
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

        val snap = _state.value
        val owner = snap.activeOwnerId
        if (snap.isRecording && context != null && owner != null) {
            val savedUpdate = onDraftUpdate ?: onTextUpdate ?: {}
            val savedError = onError ?: onErrorNotice ?: {}
            val draft = currentDraft ?: (basePrefix + snap.currentVisibleSpokenText)
            stop(skipFinalDecode = true)
            start(context, model, owner, draft, savedUpdate, savedError)
        }
        return next
    }

    fun start(
        context: Context,
        model: AppModel,
        ownerId: String,
        currentDraft: String,
        onDraftUpdate: (String) -> Unit,
        onError: (String) -> Unit = {},
        onMissingApiKey: () -> Unit = {},
    ) {
        val appState = model.state.value
        val apiKey = appState.voiceApiKey.trim()
        if (apiKey.isEmpty()) {
            _state.update { it.copy(errorMessage = VoiceStrings.missingApiKeyError()) }
            onMissingApiKey()
            return
        }
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            val msg = VoiceStrings.micPermissionRequired()
            _state.update { it.copy(errorMessage = msg) }
            onError(msg)
            return
        }

        val minBuf = AudioRecord.getMinBufferSize(SAMPLE_RATE_HZ, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (minBuf <= 0) {
            val msg = VoiceStrings.audioDeviceUnavailable()
            _state.update { it.copy(errorMessage = msg) }
            onError(msg)
            return
        }

        val recorder = try {
            createAudioRecord(maxOf(minBuf * 2, PCM_CHUNK_BYTES * 4))
        } catch (_: SecurityException) {
            failBeforeStart(VoiceStrings.micPermissionDenied(), onError)
            return
        } catch (e: IllegalArgumentException) {
            failBeforeStart(VoiceStrings.audioCaptureFailed(e.localizedMessage ?: e.javaClass.simpleName), onError)
            return
        }
        if (recorder == null || recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder?.release()
            failBeforeStart(VoiceStrings.audioDeviceUnavailable(), onError)
            return
        }

        startGeneration += 1L
        val gen = startGeneration
        pacerJob?.cancel(); pacerJob = null
        polishCompletionJob?.cancel(); polishCompletionJob = null
        pcmBuffer.reset()

        val trimmed = currentDraft.trim()
        basePrefix = when {
            trimmed.isEmpty() -> ""
            currentDraft.endsWith(" ") || currentDraft.endsWith("\n") -> currentDraft
            else -> "$currentDraft "
        }
        latestWindowText = ""
        onTextUpdate = onDraftUpdate
        onErrorNotice = onError
        lastAudioLevelPublishMs = 0L

        val client = buildClient(gen)
        try {
            recorder.startRecording()
        } catch (_: SecurityException) {
            recorder.release()
            failBeforeStart(VoiceStrings.micPermissionDenied(), onError)
            return
        } catch (e: IllegalStateException) {
            recorder.release()
            failBeforeStart(VoiceStrings.audioCaptureFailed(e.localizedMessage ?: e.javaClass.simpleName), onError)
            return
        }

        audioRecord = recorder
        geminiClient = client
        _state.value = VoiceInputSnapshot(
            isRecording = true,
            isConnecting = true,
            activeOwnerId = ownerId,
            activeBasePrefix = basePrefix,
        )

        startAudioCaptureLoop(recorder, gen)
        client.connect(
            GeminiTranscribeConfig(
                apiKey = apiKey,
                languageCodes = VoiceLocaleChoice.fromStored(appState.voiceLocale).geminiLanguageCodes,
                mode = GeminiTranscriptionMode.fromStored(appState.voiceMode),
                customVocabulary = effectiveVocabulary(appState.voiceCustomVocabulary),
            ),
        )
    }

    fun stop(skipFinalDecode: Boolean = false) {
        val snap = _state.value
        val wasRecording = snap.isRecording
        val callback = onTextUpdate
        val errorCallback = onErrorNotice
        val prefix = basePrefix
        val owner = snap.activeOwnerId
        val lastText = snap.currentVisibleSpokenText.ifEmpty { latestWindowText }
        val activeGemini = geminiClient

        startGeneration += 1L
        val stopGen = startGeneration
        pacerJob?.cancel(); pacerJob = null
        polishCompletionJob?.cancel(); polishCompletionJob = null
        stopAudioCapture()

        if (wasRecording && !skipFinalDecode && activeGemini != null) {
            val trailing = pcmBuffer.drainRemainder()
            _state.update {
                it.copy(
                    isRecording = false,
                    isConnecting = false,
                    isFinalizing = true,
                    isShowingPolishCompletion = false,
                    audioLevel = 0f,
                    activeOwnerId = owner,
                )
            }
            attachFinalizingCallbacks(activeGemini, stopGen, prefix, owner, lastText, callback, errorCallback)
            activeGemini.finish(trailing)
            return
        }

        activeGemini?.disconnect(graceful = false)
        geminiClient = null
        pcmBuffer.drainRemainder()
        resetTransientState()
    }

    private fun failBeforeStart(message: String, onError: (String) -> Unit) {
        resetTransientState(errorMessage = message)
        onError(message)
    }

    private fun buildClient(generation: Long): GeminiTranscribeClient = GeminiTranscribeClient(scope = mainScope).apply {
        onReady = {
            if (_state.value.isRecording && startGeneration == generation) {
                _state.update { it.copy(isConnecting = false) }
            }
        }
        onTranscript = { update ->
            if (_state.value.isRecording && startGeneration == generation) {
                if (update.didFinalize) {
                    applySmartPolish(update.committed, basePrefix, onTextUpdate)
                } else {
                    if (update.committed.isNotEmpty() && _state.value.liveSettledText != update.committed) {
                        _state.update { it.copy(liveSettledText = update.committed) }
                    }
                    val tail = GeminiTranscribeClient.extractInterimTail(_state.value.liveSettledText, update.interim)
                    if (tail.isNotEmpty()) scheduleSmoothReveal(tail, generation)
                }
            }
        }
        onError = { message ->
            if (startGeneration == generation) {
                val preserved = _state.value.currentVisibleSpokenText
                if (preserved.isNotEmpty()) onTextUpdate?.invoke(basePrefix + preserved)
                val notify = onErrorNotice
                stop(skipFinalDecode = true)
                _state.update { it.copy(errorMessage = message) }
                notify?.invoke(message)
            }
        }
    }

    private fun attachFinalizingCallbacks(
        client: GeminiTranscribeClient,
        stopGen: Long,
        prefix: String,
        owner: String?,
        lastText: String,
        callback: ((String) -> Unit)?,
        errorCallback: ((String) -> Unit)?,
    ) {
        client.onTranscript = { update ->
            if (startGeneration == stopGen) {
                if (update.didFinalize) {
                    applySmartPolish(update.committed, prefix, callback)
                } else {
                    val tail = GeminiTranscribeClient.extractInterimTail(_state.value.liveSettledText, update.interim)
                    if (tail.isNotEmpty()) {
                        _state.update { it.copy(liveRevealedText = tail) }
                        callback?.invoke(prefix + GeminiTranscribeClient.combineTranscript(_state.value.liveSettledText, tail))
                    }
                }
            }
        }
        client.onFinalized = { finalText ->
            if (startGeneration == stopGen) {
                val chosen = finalText.trim().ifEmpty { lastText }
                geminiClient = null
                _state.update { it.copy(isFinalizing = false) }
                if (chosen.isNotEmpty()) {
                    applySmartPolish(chosen, prefix, callback)
                    _state.update { it.copy(isShowingPolishCompletion = true, activeOwnerId = owner) }
                    polishCompletionJob = mainScope.launch {
                        delay(POLISH_COMPLETION_HOLD_MS)
                        if (startGeneration == stopGen) resetTransientState()
                    }
                } else {
                    resetTransientState()
                }
            }
        }
        client.onError = { message ->
            if (startGeneration == stopGen) {
                if (lastText.isNotEmpty()) callback?.invoke(prefix + lastText) else errorCallback?.invoke(message)
                geminiClient = null
                resetTransientState(errorMessage = if (lastText.isEmpty()) message else null)
            }
        }
    }

    /** Caller MUST verify `Manifest.permission.RECORD_AUDIO` is granted before calling this. */
    @SuppressLint("MissingPermission")
    private fun createAudioRecord(bufferSize: Int): AudioRecord? {
        for (source in intArrayOf(MediaRecorder.AudioSource.VOICE_RECOGNITION, MediaRecorder.AudioSource.MIC)) {
            val rec = runCatching {
                AudioRecord(source, SAMPLE_RATE_HZ, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, bufferSize)
            }.getOrNull()
            if (rec != null && rec.state == AudioRecord.STATE_INITIALIZED) return rec
            rec?.release()
        }
        return null
    }

    private fun startAudioCaptureLoop(recorder: AudioRecord, generation: Long) {
        audioReadJob?.cancel()
        audioReadJob = mainScope.launch(Dispatchers.IO) {
            val readBuf = ByteArray(PCM_CHUNK_BYTES)
            while (isActive) {
                val readCount = try {
                    recorder.read(readBuf, 0, readBuf.size)
                } catch (e: Exception) {
                    reportCaptureError(generation, VoiceStrings.audioCaptureFailed(e.localizedMessage ?: e.javaClass.simpleName))
                    break
                }
                if (readCount < 0) {
                    if (readCount == AudioRecord.ERROR_INVALID_OPERATION ||
                        readCount == AudioRecord.ERROR_BAD_VALUE ||
                        readCount == AudioRecord.ERROR_DEAD_OBJECT
                    ) {
                        reportCaptureError(generation, VoiceStrings.audioDeviceUnavailable())
                        break
                    }
                    continue
                }
                if (readCount == 0) continue

                val rmsLevel = VoiceAudioMath.computePcm16Rms(readBuf, readCount)
                val readyChunks = pcmBuffer.append(readBuf, readCount)
                mainScope.launch {
                    if (!_state.value.isRecording || startGeneration != generation) return@launch
                    publishAudioLevel(rmsLevel)
                    val activeClient = geminiClient ?: return@launch
                    for (chunk in readyChunks) activeClient.sendAudio(chunk)
                }
            }
        }
    }

    private fun reportCaptureError(generation: Long, msg: String) {
        mainScope.launch {
            if (_state.value.isRecording && startGeneration == generation) {
                val notify = onErrorNotice
                stop(skipFinalDecode = true)
                _state.update { it.copy(errorMessage = msg) }
                notify?.invoke(msg)
            }
        }
    }

    private fun stopAudioCapture() {
        audioReadJob?.cancel()
        audioReadJob = null
        val rec = audioRecord
        audioRecord = null
        if (rec != null) {
            runCatching { if (rec.recordingState == AudioRecord.RECORDSTATE_RECORDING) rec.stop() }
            runCatching { rec.release() }
        }
    }

    private fun publishAudioLevel(level: Float) {
        val now = SystemClock.elapsedRealtime()
        if (now - lastAudioLevelPublishMs < AUDIO_LEVEL_INTERVAL_MS) return
        val prev = _state.value.audioLevel
        val smoothed = prev * 0.55f + level * 0.45f
        val next = if (smoothed < 0.01f) 0f else smoothed
        if (abs(next - prev) >= 0.015f || (next == 0f && prev != 0f)) {
            lastAudioLevelPublishMs = now
            _state.update { it.copy(audioLevel = next) }
        }
    }

    private fun applySmartPolish(settled: String, prefix: String, onUpdate: ((String) -> Unit)?) {
        val clean = settled.trim()
        if (clean.isEmpty()) return

        pacerJob?.cancel(); pacerJob = null
        val snap = _state.value
        val changed = VoiceAudioMath.computeChangedIndices(snap.currentVisibleSpokenText, clean)

        var lockedPrefix = 0
        val limit = min(snap.liveSettledText.length, clean.length)
        while (lockedPrefix < limit && snap.liveSettledText[lockedPrefix] == clean[lockedPrefix]) lockedPrefix++

        latestWindowText = ""
        _state.update {
            it.copy(
                liveSettledText = clean,
                liveRevealedText = "",
                polishedChangedIndices = changed,
                polishCascadeStartIndex = lockedPrefix,
                polishSweepTick = it.polishSweepTick + 1L,
            )
        }
        onUpdate?.invoke(prefix + clean)
    }

    private fun scheduleSmoothReveal(target: String, generation: Long) {
        latestWindowText = target
        pacerJob?.cancel()

        val current = _state.value.liveRevealedText
        var common = 0
        val limit = min(current.length, target.length)
        while (common < limit && current[common] == target[common]) common++

        var shownCount = common
        if (shownCount < current.length) {
            _state.update { it.copy(liveRevealedText = target.substring(0, shownCount)) }
            emitCombinedDraft()
        }
        if (shownCount >= target.length) {
            if (_state.value.liveRevealedText != target) {
                _state.update { it.copy(liveRevealedText = target) }
                emitCombinedDraft()
            }
            return
        }

        pacerJob = mainScope.launch {
            while (isActive) {
                if (!_state.value.isRecording || startGeneration != generation) break
                val latest = latestWindowText
                if (shownCount >= latest.length) break
                shownCount += 1
                _state.update { it.copy(liveRevealedText = latest.substring(0, shownCount)) }
                emitCombinedDraft()
                val backlog = latest.length - shownCount
                if (backlog <= 0) break
                delay(when { backlog > 12 -> 16L; backlog > 5 -> 26L; else -> 38L })
            }
        }
    }

    private fun emitCombinedDraft() {
        onTextUpdate?.invoke(basePrefix + _state.value.currentVisibleSpokenText)
    }

    private fun resetTransientState(errorMessage: String? = null) {
        pacerJob?.cancel(); pacerJob = null
        polishCompletionJob?.cancel(); polishCompletionJob = null
        latestWindowText = ""
        basePrefix = ""
        onTextUpdate = null
        onErrorNotice = null
        _state.value = VoiceInputSnapshot(errorMessage = errorMessage)
    }

    companion object {
        val shared = AndroidVoiceInput()

        const val SAMPLE_RATE_HZ = VoiceAudioConstants.PCM_SAMPLE_RATE
        /** 100 ms of 16 kHz mono Int16 PCM = 1600 samples * 2 bytes = 3200 bytes. */
        const val PCM_CHUNK_BYTES = VoiceAudioConstants.PCM_CHUNK_BYTES
        const val EXPLICITLY_CLEARED_VOCAB = VoiceVocabulary.EXPLICITLY_CLEARED
        private const val AUDIO_LEVEL_INTERVAL_MS = 40L
        private const val POLISH_COMPLETION_HOLD_MS = 520L

        val defaultGeminiVocabulary: List<String> get() = VoiceVocabulary.defaultTerms
        val defaultVocabularyText: String get() = VoiceVocabulary.defaultText

        fun parseVocabulary(raw: String): List<String> = VoiceVocabulary.parse(raw)
        fun resolveVocabularyRaw(raw: String): String = VoiceVocabulary.resolveRaw(raw)
        fun effectiveVocabulary(raw: String): List<String> = VoiceVocabulary.effective(raw)
        fun appendVocabularyTerms(existingRaw: String, incomingInput: String): String =
            VoiceVocabulary.appendTerms(existingRaw, incomingInput)
    }
}
