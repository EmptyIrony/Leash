package dev.leash.personal.core.voice

import dev.leash.personal.core.array
import dev.leash.personal.core.bool
import dev.leash.personal.core.encoded
import dev.leash.personal.core.get
import dev.leash.personal.core.j
import dev.leash.personal.core.jsonObj
import dev.leash.personal.core.parseJson
import dev.leash.personal.core.platform.Base64Codec
import dev.leash.personal.core.platform.UrlEncoding
import dev.leash.personal.core.string
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import kotlin.coroutines.resume

/**
 * Real-time WebSocket client for Google AI Studio's `gemini-transcribe-live-1` model
 * over Gemini Live API (`v1beta` `BidiGenerateContent`), matching iOS `GeminiLiveTranscribeClient`.
 */
class GeminiTranscribeClient(
    private val scope: CoroutineScope,
    private val httpClient: OkHttpClient = sharedHttpClient,
    private val endpointUrl: String = ENDPOINT_URL,
) : VoiceTranscriber {
    enum class State { Idle, Connecting, Ready, Finishing, Closed }

    override var onReady: (() -> Unit)? = null
    /** Fired whenever interim speech or a finalized smart-polish segment arrives. */
    override var onTranscript: ((GeminiTranscribeUpdate) -> Unit)? = null
    /** Fired when finalization completes after [finish]. */
    override var onFinalized: ((String) -> Unit)? = null
    override var onError: ((String) -> Unit)? = null

    var state: State = State.Idle
        private set

    private var config: GeminiTranscribeConfig? = null
    private var webSocket: WebSocket? = null
    private var setupWatchdog: Job? = null
    private var finalizeWatchdog: Job? = null

    /** Audio chunks captured before `setupComplete` arrives so opening syllables are never dropped. */
    private val preReadyAudioQueue = ArrayDeque<ByteArray>()
    private var preReadyQueuedBytes = 0

    private var committedText = ""
    private var interimText = ""
    private var sentAnyAudio = false
    private var lastCloseCode: Int? = null
    private var lastCloseReason: String? = null

    val currentTranscript: String
        get() = combineTranscript(committedText, interimText)

    override fun connect(config: GeminiTranscribeConfig) {
        disconnect(graceful = false)
        val trimmedKey = config.apiKey.trim()
        if (trimmedKey.isEmpty()) {
            onError?.invoke(VoiceStrings.missingApiKeyError())
            return
        }
        val url = makeEndpointUrl(trimmedKey, endpointUrl)
        if (url == null) {
            onError?.invoke(VoiceStrings.invalidEndpointError())
            return
        }

        this.config = config
        state = State.Connecting
        committedText = ""
        interimText = ""
        sentAnyAudio = false
        lastCloseCode = null
        lastCloseReason = null
        preReadyAudioQueue.clear()
        preReadyQueuedBytes = 0

        val request = Request.Builder().url(url).build()
        val socket = httpClient.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                scope.launch {
                    if (this@GeminiTranscribeClient.webSocket !== webSocket || state != State.Connecting) return@launch
                    sendSetupMessage(config, webSocket)
                }
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                scope.launch {
                    if (this@GeminiTranscribeClient.webSocket !== webSocket) return@launch
                    handleMessage(text)
                }
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                val utf8 = bytes.utf8()
                scope.launch {
                    if (this@GeminiTranscribeClient.webSocket !== webSocket) return@launch
                    handleMessage(utf8)
                }
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(code, null)
                scope.launch {
                    if (this@GeminiTranscribeClient.webSocket !== webSocket) return@launch
                    lastCloseCode = code
                    lastCloseReason = reason.takeIf { it.isNotBlank() }
                    handleRemoteClose(code, reason)
                }
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                scope.launch {
                    if (this@GeminiTranscribeClient.webSocket !== webSocket) return@launch
                    lastCloseCode = code
                    lastCloseReason = reason.takeIf { it.isNotBlank() }
                    handleRemoteClose(code, reason)
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                val responseCode = response?.code
                val responseBody = runCatching { response?.body?.string() }.getOrNull()
                scope.launch {
                    if (this@GeminiTranscribeClient.webSocket !== webSocket) return@launch
                    handleTransportError(t, responseCode, responseBody)
                }
            }
        })
        webSocket = socket

        setupWatchdog = scope.launch {
            delay(SETUP_TIMEOUT_MS)
            if (state == State.Connecting) {
                failAndClose(VoiceStrings.connectTimeoutError())
            }
        }
    }

    /** Streams a raw 16 kHz Int16 mono PCM chunk (buffers briefly while handshake completes). */
    override fun sendAudio(pcm16Data: ByteArray) {
        if (pcm16Data.isEmpty()) return
        when (state) {
            State.Connecting -> {
                if (preReadyQueuedBytes + pcm16Data.size <= MAX_PRE_READY_BYTES) {
                    preReadyAudioQueue.addLast(pcm16Data.copyOf())
                    preReadyQueuedBytes += pcm16Data.size
                }
            }
            State.Ready -> sendRealtimeAudio(pcm16Data)
            State.Idle, State.Finishing, State.Closed -> Unit
        }
    }

    /** Signals `audioStreamEnd` so Gemini flushes its final transcript, then closes cleanly. */
    override fun finish(trailingAudio: ByteArray) {
        if (state != State.Connecting && state != State.Ready) {
            val text = currentTranscript
            disconnect(graceful = true)
            onFinalized?.invoke(text)
            return
        }

        if (state == State.Connecting) {
            val text = currentTranscript
            disconnect(graceful = false)
            onFinalized?.invoke(text)
            return
        }

        if (trailingAudio.isNotEmpty()) {
            sendRealtimeAudio(trailingAudio)
        }

        if (!sentAnyAudio) {
            val text = currentTranscript
            disconnect(graceful = true)
            onFinalized?.invoke(text)
            return
        }

        state = State.Finishing
        sendJson(jsonObj("realtimeInput" to jsonObj("audioStreamEnd" to true)).encoded())
        scheduleFinalizeWatchdog(FINALIZE_TIMEOUT_MS)
    }

    override fun disconnect(graceful: Boolean) {
        setupWatchdog?.cancel()
        setupWatchdog = null
        finalizeWatchdog?.cancel()
        finalizeWatchdog = null
        preReadyAudioQueue.clear()
        preReadyQueuedBytes = 0

        val socket = webSocket
        webSocket = null
        state = State.Closed
        if (socket != null) {
            if (graceful) socket.close(NORMAL_CLOSURE_CODE, null) else socket.cancel()
        }
    }

    private fun scheduleFinalizeWatchdog(milliseconds: Long) {
        finalizeWatchdog?.cancel()
        finalizeWatchdog = scope.launch {
            delay(milliseconds)
            if (state == State.Finishing) {
                completeFinishing()
            }
        }
    }

    private fun completeFinishing() {
        if (state != State.Finishing) return
        val finalText = currentTranscript
        disconnect(graceful = true)
        onFinalized?.invoke(finalText)
    }

    private fun sendSetupMessage(config: GeminiTranscribeConfig, socket: WebSocket) {
        val transcriptionConfig = linkedMapOf<String, Any?>(
            "mode" to config.mode.wireValue,
        )
        if (config.languageCodes.isNotEmpty()) {
            transcriptionConfig["languageCodes"] = config.languageCodes
        }
        if (config.customVocabulary.isNotEmpty()) {
            transcriptionConfig["customVocabulary"] = config.customVocabulary.take(MAX_VOCABULARY_TERMS)
        }

        val payload = jsonObj(
            "setup" to jsonObj(
                "model" to "models/$MODEL_ID",
                "generationConfig" to jsonObj(
                    "responseModalities" to listOf("TEXT"),
                ),
                "inputAudioTranscription" to j(transcriptionConfig),
            ),
        )
        sendJson(payload.encoded(), socket)
    }

    private fun sendRealtimeAudio(pcm16Data: ByteArray) {
        sentAnyAudio = true
        val payload = jsonObj(
            "realtimeInput" to jsonObj(
                "audio" to jsonObj(
                    "mimeType" to "audio/pcm;rate=16000",
                    "data" to Base64Codec.encode(pcm16Data),
                ),
            ),
        )
        sendJson(payload.encoded())
    }

    private fun sendJson(text: String, explicitSocket: WebSocket? = null) {
        val socket = explicitSocket ?: webSocket ?: return
        val enqueued = socket.send(text)
        if (!enqueued && state != State.Closed && state != State.Finishing) {
            failAndClose(VoiceStrings.connectionFailed("WebSocket queue closed"))
        }
    }

    private fun handleMessage(raw: String) {
        if (state == State.Closed) return
        val json = runCatching { parseJson(raw) }.getOrNull() ?: return

        val errMsg = json["error"]?.get("message").string
        if (!errMsg.isNullOrBlank()) {
            failAndClose(errMsg)
            return
        }

        if (json["setupComplete"] != null) {
            setupWatchdog?.cancel()
            setupWatchdog = null
            if (state != State.Connecting) return
            state = State.Ready
            while (preReadyAudioQueue.isNotEmpty()) {
                sendRealtimeAudio(preReadyAudioQueue.removeFirst())
            }
            preReadyQueuedBytes = 0
            onReady?.invoke()
            return
        }

        if (json["goAway"] != null) {
            val wasFinishing = state == State.Finishing
            val finalText = currentTranscript
            disconnect(graceful = true)
            if (wasFinishing) {
                onFinalized?.invoke(finalText)
            } else {
                onError?.invoke(VoiceStrings.sessionLimitReached())
            }
            return
        }

        val serverContent = json["serverContent"] ?: return
        var didChange = false
        var receivedFinalSegment = false

        // 1. Real-time interim hypothesis while the user is actively speaking.
        val interim = serverContent["interimInputTranscription"]?.get("text").string
        if (interim != null && interim.trim().isNotEmpty()) {
            interimText = interim
            didChange = true
        }

        // 2. Finalized authoritative transcription (SMART replaces cumulative transcript; VERBATIM appends).
        val finalized = serverContent["inputTranscription"]?.get("text").string
        if (finalized != null) {
            val trimmed = finalized.trim()
            if (trimmed.isNotEmpty()) {
                committedText = when (config?.mode ?: GeminiTranscriptionMode.Smart) {
                    GeminiTranscriptionMode.Smart -> trimmed
                    GeminiTranscriptionMode.Verbatim -> joinSegments(committedText, trimmed)
                }
                interimText = ""
                didChange = true
                receivedFinalSegment = true
            }
        }

        // 3. Fallback: plain text parts in `modelTurn` if `inputTranscription` was not emitted.
        if (!didChange) {
            val parts = serverContent["modelTurn"]?.get("parts").array
            if (parts != null) {
                val joined = parts.mapNotNull { it["text"].string }.joinToString("")
                if (joined.trim().isNotEmpty()) {
                    committedText = joinSegments(committedText, joined)
                    interimText = ""
                    didChange = true
                }
            }
        }

        if (didChange) {
            onTranscript?.invoke(
                GeminiTranscribeUpdate(
                    committed = committedText,
                    interim = interimText,
                    didFinalize = receivedFinalSegment,
                ),
            )
        }

        if (state == State.Finishing) {
            val turnComplete = serverContent["turnComplete"].bool == true
            val generationComplete = serverContent["generationComplete"].bool == true
            if (turnComplete || generationComplete) {
                completeFinishing()
            } else if (receivedFinalSegment) {
                scheduleFinalizeWatchdog(FINALIZE_DRAIN_MS)
            }
        }
    }

    private fun handleRemoteClose(code: Int, reason: String) {
        if (state == State.Closed) return
        if (state == State.Finishing) {
            completeFinishing()
            return
        }
        val cleanReason = reason.trim()
        val message = when {
            cleanReason.isNotEmpty() -> "AI Studio: $cleanReason"
            code != NORMAL_CLOSURE_CODE -> VoiceStrings.connectionClosedCode(code)
            else -> VoiceStrings.connectionClosedCode(code)
        }
        failAndClose(message)
    }

    private fun handleTransportError(error: Throwable, responseCode: Int?, responseBody: String?) {
        if (state == State.Closed) return
        if (state == State.Finishing) {
            val finalText = currentTranscript
            disconnect(graceful = false)
            onFinalized?.invoke(finalText)
            return
        }
        val bodyMessage = responseBody
            ?.let { runCatching { parseJson(it)["error"]?.get("message").string }.getOrNull() }
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        val cleanReason = bodyMessage ?: lastCloseReason?.trim().orEmpty()
        val closeCode = lastCloseCode
        val message = when {
            cleanReason.isNotEmpty() -> "AI Studio: $cleanReason"
            closeCode != null && closeCode != NORMAL_CLOSURE_CODE -> VoiceStrings.connectionClosedCode(closeCode)
            responseCode != null -> VoiceStrings.connectionClosedCode(responseCode)
            else -> VoiceStrings.connectionFailed(error.localizedMessage ?: error.javaClass.simpleName)
        }
        failAndClose(message)
    }

    private fun failAndClose(message: String) {
        val wasClosed = state == State.Closed
        disconnect(graceful = false)
        if (!wasClosed) {
            onError?.invoke(message)
        }
    }

    companion object {
        const val MODEL_ID = "gemini-transcribe-live-1"
        const val ENDPOINT_URL =
            "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

        /** Up to 6 seconds of 16 kHz Int16 mono PCM buffered while `setupComplete` is in flight. */
        const val MAX_PRE_READY_BYTES = VoiceAudioConstants.PCM_SAMPLE_RATE * 2 * 6
        const val MAX_VOCABULARY_TERMS = VoiceAudioConstants.MAX_VOCABULARY_TERMS
        private const val NORMAL_CLOSURE_CODE = 1000
        private const val SETUP_TIMEOUT_MS = 12_000L
        private const val FINALIZE_TIMEOUT_MS = 2_200L
        private const val FINALIZE_DRAIN_MS = 250L

        private val sharedHttpClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .connectTimeout(30, TimeUnit.SECONDS)
                .readTimeout(0, TimeUnit.MILLISECONDS)
                .writeTimeout(30, TimeUnit.SECONDS)
                .pingInterval(20, TimeUnit.SECONDS)
                .build()
        }

        internal fun makeEndpointUrl(apiKey: String, baseUrl: String = ENDPOINT_URL): String? {
            val trimmed = apiKey.trim()
            if (trimmed.isEmpty()) return null
            val encoded = UrlEncoding.encodeFormUtf8(trimmed)
            val sep = if ('?' in baseUrl) "&" else "?"
            return "$baseUrl${sep}key=$encoded"
        }

        /** Performs a lightweight handshake test (`setup` -> `setupComplete`) for Settings validation. */
        suspend fun testConnection(
            apiKey: String,
            mode: GeminiTranscriptionMode = GeminiTranscriptionMode.Smart,
            languageCodes: List<String> = emptyList(),
            customVocabulary: List<String> = emptyList(),
        ): Result<Unit> = testConnection(
            GeminiTranscribeConfig(apiKey, languageCodes, mode, customVocabulary),
        )

        suspend fun testConnection(config: GeminiTranscribeConfig): Result<Unit> {
            val trimmedKey = config.apiKey.trim()
            if (trimmedKey.isEmpty()) {
                return Result.failure(IllegalArgumentException(VoiceStrings.missingApiKeyShort()))
            }
            return coroutineScope {
                val client = GeminiTranscribeClient(scope = this)
                suspendCancellableCoroutine { cont ->
                    val finished = AtomicBoolean(false)
                    fun resolve(result: Result<Unit>) {
                        if (!finished.compareAndSet(false, true)) return
                        client.disconnect(graceful = true)
                        if (cont.isActive) cont.resume(result)
                    }
                    client.onReady = { resolve(Result.success(Unit)) }
                    client.onError = { message -> resolve(Result.failure(IllegalStateException(message))) }
                    cont.invokeOnCancellation {
                        if (finished.compareAndSet(false, true)) client.disconnect(graceful = false)
                    }
                    client.connect(config.copy(apiKey = trimmedKey))
                }
            }
        }

        fun combineTranscript(committed: String, interim: String): String = TranscriptText.combine(committed, interim)
        fun extractInterimTail(committed: String, interim: String): String = TranscriptText.extractInterimTail(committed, interim)
        fun joinSegments(lhs: String, rhs: String): String = TranscriptText.joinSegments(lhs, rhs)
    }
}
