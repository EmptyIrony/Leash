package dev.leash.personal.core.voice

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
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
 * Live dictation into a composer (ios MacVoiceInput / IOSVoiceInput with the AI Studio backend), shared by the Android
 * and desktop apps: opens the [VoiceMicrophone], streams its audio to a [VoiceTranscriber], paces the interim words in
 * character by character and settles SMART polish in place, then finalizes on stop. Each app supplies its microphone
 * and words the [VoiceNotice]s.
 *
 * [scope] must run on one thread (Main): the microphone's callbacks hop onto it. [nowMs] paces the level meter.
 */
class VoiceDictation(
    private val scope: CoroutineScope,
    private val microphone: () -> VoiceMicrophone,
    private val transcriber: () -> VoiceTranscriber,
    private val nowMs: () -> Long,
) {
    private val _state = MutableStateFlow(VoiceInputSnapshot())
    val state: StateFlow<VoiceInputSnapshot> = _state.asStateFlow()

    private val pcmBuffer = Pcm16ChunkBuffer(VoiceAudioConstants.PCM_CHUNK_BYTES)
    private var mic: VoiceMicrophone? = null
    private var client: VoiceTranscriber? = null
    private var micWatchdog: Job? = null
    private var pacerJob: Job? = null
    private var polishCompletionJob: Job? = null

    private var lastLevelPublishMs = Long.MIN_VALUE / 2
    private var basePrefix = ""
    private var latestWindowText = ""
    private var onTextUpdate: ((String) -> Unit)? = null
    private var onNotice: ((VoiceNotice) -> Unit)? = null
    private var generation = 0L

    fun isRecording(ownerId: String): Boolean = _state.value.isRecording(ownerId)

    fun isActivelyCapturing(ownerId: String): Boolean = _state.value.isActivelyCapturing(ownerId)

    /** Starts dictating for [ownerId] onto [currentDraft], or stops it (finalizing) when it already dictates there. */
    fun toggle(
        ownerId: String,
        currentDraft: String,
        config: GeminiTranscribeConfig,
        onUpdate: (String) -> Unit,
        onNotice: (VoiceNotice) -> Unit,
    ) {
        val snap = _state.value
        if (snap.isFinalizing) return
        if (snap.isShowingPolishCompletion) stop(skipFinalDecode = true)
        val current = _state.value
        if (current.isPreparingMicrophone && current.activeOwnerId == ownerId) {
            stop(skipFinalDecode = true)
            return
        }
        if (current.isRecording && current.activeOwnerId == ownerId) {
            stop()
            return
        }
        if (current.isRecording || current.isPreparingMicrophone) stop(skipFinalDecode = true)
        start(ownerId, currentDraft, config, onUpdate, onNotice)
    }

    /**
     * Starts over with [config] (another language) when dictating: what was said so far stays in the draft. [currentDraft]
     * and the callbacks default to the running session's.
     */
    fun restart(
        config: GeminiTranscribeConfig,
        currentDraft: String? = null,
        onUpdate: ((String) -> Unit)? = null,
        onNotice: ((VoiceNotice) -> Unit)? = null,
    ) {
        val snap = _state.value
        val owner = snap.activeOwnerId ?: return
        if (!snap.isRecording && !snap.isPreparingMicrophone) return
        val update = onUpdate ?: onTextUpdate ?: {}
        val notice = onNotice ?: this.onNotice ?: {}
        val draft = currentDraft ?: (basePrefix + snap.currentVisibleSpokenText)
        stop(skipFinalDecode = true)
        start(owner, draft, config, update, notice)
    }

    fun start(
        ownerId: String,
        currentDraft: String,
        config: GeminiTranscribeConfig,
        onUpdate: (String) -> Unit,
        onNotice: (VoiceNotice) -> Unit,
    ) {
        if (config.apiKey.isBlank()) {
            onNotice(VoiceNotice.MissingApiKey)
            return
        }
        generation += 1L
        val gen = generation
        stopMicrophone()
        client?.disconnect(graceful = false)
        client = null
        micWatchdog?.cancel(); micWatchdog = null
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
        onTextUpdate = onUpdate
        this.onNotice = onNotice
        lastLevelPublishMs = Long.MIN_VALUE / 2
        _state.value = VoiceInputSnapshot(isPreparingMicrophone = true, activeOwnerId = ownerId, activeBasePrefix = basePrefix)

        micWatchdog = scope.launch {
            delay(SLOW_HANDSHAKE_MS)
            if (generation != gen || !_state.value.isPreparingMicrophone) return@launch
            _state.update { it.copy(isSlowMicrophoneHandshake = true) }
            delay(HANDSHAKE_TIMEOUT_MS - SLOW_HANDSHAKE_MS)
            if (generation != gen || !_state.value.isPreparingMicrophone) return@launch
            val device = _state.value.connectingDeviceName
            val notify = this@VoiceDictation.onNotice
            stop(skipFinalDecode = true)
            notify?.invoke(VoiceNotice.MicrophoneTimeout(device))
        }

        val m = microphone()
        mic = m
        m.start(MicListener(gen, config))
    }

    /** Stops dictating: with [skipFinalDecode] false the service still delivers its last words (and SMART polish). */
    fun stop(skipFinalDecode: Boolean = false) {
        val snap = _state.value
        val wasRecording = snap.isRecording
        val callback = onTextUpdate
        val noticeCallback = onNotice
        val prefix = basePrefix
        val owner = snap.activeOwnerId
        val lastText = snap.currentVisibleSpokenText.ifEmpty { latestWindowText }
        val active = client

        generation += 1L
        val stopGen = generation
        micWatchdog?.cancel(); micWatchdog = null
        pacerJob?.cancel(); pacerJob = null
        polishCompletionJob?.cancel(); polishCompletionJob = null
        stopMicrophone()

        if (wasRecording && !skipFinalDecode && active != null) {
            val trailing = pcmBuffer.drainRemainder()
            _state.update {
                it.copy(
                    isPreparingMicrophone = false,
                    isSlowMicrophoneHandshake = false,
                    connectingDeviceName = null,
                    isRecording = false,
                    isConnecting = false,
                    isFinalizing = true,
                    isShowingPolishCompletion = false,
                    audioLevel = 0f,
                    activeOwnerId = owner,
                )
            }
            attachFinalizingCallbacks(active, stopGen, prefix, owner, lastText, callback, noticeCallback)
            active.finish(trailing)
            return
        }

        active?.disconnect(graceful = false)
        client = null
        pcmBuffer.drainRemainder()
        resetTransientState()
    }

    /** Freezes a dictation on screen without a microphone or a service, for screenshots of the composer while recording. */
    fun showForSnapshot(snapshot: VoiceInputSnapshot) {
        generation += 1L
        stopMicrophone()
        client?.disconnect(graceful = false)
        client = null
        _state.value = snapshot
    }

    private inner class MicListener(private val gen: Long, private val config: GeminiTranscribeConfig) : VoiceMicrophone.Listener {
        override fun onDevice(name: String?) {
            scope.launch {
                if (generation == gen && _state.value.isPreparingMicrophone) _state.update { it.copy(connectingDeviceName = name) }
            }
        }

        override fun onReady() {
            scope.launch {
                if (generation != gen) return@launch
                micWatchdog?.cancel(); micWatchdog = null
                val t = transcriber()
                bindLiveCallbacks(t, gen)
                client = t
                _state.update {
                    it.copy(
                        isPreparingMicrophone = false, isSlowMicrophoneHandshake = false, connectingDeviceName = null,
                        isRecording = true, isConnecting = true,
                    )
                }
                t.connect(config)
            }
        }

        override fun onFailure(failure: MicrophoneFailure) {
            scope.launch {
                if (generation != gen) return@launch
                val notify = onNotice
                stop(skipFinalDecode = true)
                notify?.invoke(VoiceNotice.Microphone(failure))
            }
        }

        override fun onAudio(pcm: ByteArray, length: Int) {
            val level = VoiceAudioMath.computePcm16Rms(pcm, length)
            val chunks = pcmBuffer.append(pcm, length)
            scope.launch {
                if (!_state.value.isRecording || generation != gen) return@launch
                publishAudioLevel(level)
                val c = client ?: return@launch
                for (chunk in chunks) c.sendAudio(chunk)
            }
        }

        override fun onInterrupted(failure: MicrophoneFailure) {
            scope.launch {
                if (generation != gen || !_state.value.isRecording) return@launch
                val notify = onNotice
                // a changed input keeps what was said (the service still finalizes it); a failed one stops at once
                stop(skipFinalDecode = failure != MicrophoneFailure.DeviceChanged)
                notify?.invoke(VoiceNotice.Microphone(failure))
            }
        }
    }

    private fun bindLiveCallbacks(t: VoiceTranscriber, gen: Long) {
        t.onReady = {
            if (_state.value.isRecording && generation == gen) _state.update { it.copy(isConnecting = false) }
        }
        t.onTranscript = { update ->
            if (_state.value.isRecording && generation == gen) {
                if (update.didFinalize) {
                    applySmartPolish(update.committed, basePrefix, onTextUpdate)
                } else {
                    if (update.committed.isNotEmpty() && _state.value.liveSettledText != update.committed) {
                        _state.update { it.copy(liveSettledText = update.committed) }
                    }
                    val tail = TranscriptText.extractInterimTail(_state.value.liveSettledText, update.interim)
                    if (tail.isNotEmpty()) scheduleSmoothReveal(tail, gen)
                }
            }
        }
        t.onError = { message ->
            if (generation == gen) {
                // keep what was already transcribed before saying what went wrong
                val preserved = _state.value.currentVisibleSpokenText
                if (preserved.isNotEmpty()) onTextUpdate?.invoke(basePrefix + preserved)
                val notify = onNotice
                stop(skipFinalDecode = true)
                notify?.invoke(VoiceNotice.Transcription(message))
            }
        }
    }

    private fun attachFinalizingCallbacks(
        t: VoiceTranscriber,
        stopGen: Long,
        prefix: String,
        owner: String?,
        lastText: String,
        callback: ((String) -> Unit)?,
        noticeCallback: ((VoiceNotice) -> Unit)?,
    ) {
        t.onTranscript = { update ->
            if (generation == stopGen) {
                if (update.didFinalize) {
                    applySmartPolish(update.committed, prefix, callback)
                } else {
                    val tail = TranscriptText.extractInterimTail(_state.value.liveSettledText, update.interim)
                    if (tail.isNotEmpty()) {
                        _state.update { it.copy(liveRevealedText = tail) }
                        callback?.invoke(prefix + TranscriptText.combine(_state.value.liveSettledText, tail))
                    }
                }
            }
        }
        t.onFinalized = { finalText ->
            if (generation == stopGen) {
                val chosen = finalText.trim().ifEmpty { lastText }
                client = null
                _state.update { it.copy(isFinalizing = false) }
                if (chosen.isNotEmpty()) {
                    applySmartPolish(chosen, prefix, callback)
                    _state.update { it.copy(isShowingPolishCompletion = true, activeOwnerId = owner) }
                    polishCompletionJob = scope.launch {
                        delay(POLISH_COMPLETION_HOLD_MS)
                        if (generation == stopGen) resetTransientState()
                    }
                } else {
                    resetTransientState()
                }
            }
        }
        t.onError = { message ->
            if (generation == stopGen) {
                if (lastText.isNotEmpty()) callback?.invoke(prefix + lastText) else noticeCallback?.invoke(VoiceNotice.Transcription(message))
                client = null
                resetTransientState()
            }
        }
    }

    private fun stopMicrophone() {
        val m = mic ?: return
        mic = null
        runCatching { m.stop() }
    }

    private fun publishAudioLevel(level: Float) {
        val now = nowMs()
        if (now - lastLevelPublishMs < AUDIO_LEVEL_INTERVAL_MS) return
        val prev = _state.value.audioLevel
        val smoothed = prev * 0.55f + level * 0.45f
        val next = if (smoothed < 0.01f) 0f else smoothed
        if (abs(next - prev) >= 0.015f || (next == 0f && prev != 0f)) {
            lastLevelPublishMs = now
            _state.update { it.copy(audioLevel = next) }
        }
    }

    /**
     * Commits a finalized (polished) transcript in place without erasing or re-typing: the characters that changed and
     * where the newly settled text starts drive the settle animation (ios MacVoiceInput+Polish).
     */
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

    /** Paces interim text in character by character after what is already shown, faster the further it lags. */
    private fun scheduleSmoothReveal(target: String, gen: Long) {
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

        pacerJob = scope.launch {
            while (isActive) {
                if (!_state.value.isRecording || generation != gen) break
                val latest = latestWindowText
                if (shownCount >= latest.length) break
                shownCount += 1
                _state.update { it.copy(liveRevealedText = latest.substring(0, shownCount)) }
                emitCombinedDraft()
                val backlog = latest.length - shownCount
                if (backlog <= 0) break
                delay(revealDelayMs(backlog))
            }
        }
    }

    private fun emitCombinedDraft() {
        onTextUpdate?.invoke(basePrefix + _state.value.currentVisibleSpokenText)
    }

    private fun resetTransientState() {
        micWatchdog?.cancel(); micWatchdog = null
        pacerJob?.cancel(); pacerJob = null
        polishCompletionJob?.cancel(); polishCompletionJob = null
        latestWindowText = ""
        basePrefix = ""
        onTextUpdate = null
        onNotice = null
        _state.value = VoiceInputSnapshot()
    }

    companion object {
        /** Opening the microphone this long shows "waiting for …, click to cancel". */
        const val SLOW_HANDSHAKE_MS = 2_500L
        /** Opening it this long gives up. */
        const val HANDSHAKE_TIMEOUT_MS = 15_000L
        /** The finished, polished text stays on screen this long before the field becomes editable again. */
        const val POLISH_COMPLETION_HOLD_MS = 520L
        private const val AUDIO_LEVEL_INTERVAL_MS = 40L

        /** Delay before the next revealed character with [backlog] still to show. */
        fun revealDelayMs(backlog: Int): Long = when {
            backlog > 12 -> 16L
            backlog > 5 -> 26L
            else -> 38L
        }
    }
}
