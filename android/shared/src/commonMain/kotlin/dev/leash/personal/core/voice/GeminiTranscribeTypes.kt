package dev.leash.personal.core.voice

import dev.leash.personal.core.platform.platformLanguageCode

/** Transcription mode supported by Google AI Studio `gemini-transcribe-live-1`. */
enum class GeminiTranscriptionMode(
    val wireValue: String,
    val storedValue: String,
) {
    Smart(wireValue = "SMART", storedValue = "smart"),
    Verbatim(wireValue = "VERBATIM", storedValue = "verbatim");

    val shortLabel: String
        get() = when (this) {
            Smart -> VoiceStrings.modeSmartShort()
            Verbatim -> VoiceStrings.modeVerbatimShort()
        }

    val displayName: String
        get() = when (this) {
            Smart -> VoiceStrings.modeSmartDisplay()
            Verbatim -> VoiceStrings.modeVerbatimDisplay()
        }

    val description: String
        get() = when (this) {
            Smart -> VoiceStrings.modeSmartDescription()
            Verbatim -> VoiceStrings.modeVerbatimDescription()
        }

    companion object {
        fun fromStored(raw: String?): GeminiTranscriptionMode = when (raw?.trim()?.lowercase()) {
            "verbatim" -> Verbatim
            else -> Smart
        }
    }
}

/** Language hint passed to Gemini Live `inputAudioTranscription.languageCodes`. */
enum class VoiceLocaleChoice(
    val storedValue: String,
    val geminiLanguageCodes: List<String>,
) {
    Auto(storedValue = "auto", geminiLanguageCodes = emptyList()),
    Chinese(storedValue = "zh-CN", geminiLanguageCodes = listOf("zh-CN")),
    English(storedValue = "en-US", geminiLanguageCodes = listOf("en-US"));

    val shortLabel: String
        get() = when (this) {
            Auto -> if (VoiceStrings.isChinese) "自动" else "Auto"
            Chinese -> "中"
            English -> "EN"
        }

    val displayName: String
        get() = when (this) {
            Auto -> VoiceStrings.localeAutoDisplay()
            Chinese -> "中文"
            English -> "English"
        }

    val next: VoiceLocaleChoice
        get() = when (this) {
            Auto -> Chinese
            Chinese -> English
            English -> Auto
        }

    companion object {
        fun fromStored(raw: String?): VoiceLocaleChoice = when (raw?.trim()?.lowercase()) {
            "zh-cn", "zh", "chinese" -> Chinese
            "en-us", "en", "english" -> English
            else -> Auto
        }
    }
}

/** Configuration for a Gemini Live real-time transcription session. */
data class GeminiTranscribeConfig(
    val apiKey: String,
    val languageCodes: List<String> = emptyList(),
    val mode: GeminiTranscriptionMode = GeminiTranscriptionMode.Smart,
    val customVocabulary: List<String> = emptyList(),
)

/** Incremental or finalized transcription frame decoded from Gemini Live `serverContent`. */
data class GeminiTranscribeUpdate(
    val committed: String,
    val interim: String,
    val didFinalize: Boolean,
) {
    val combined: String
        get() = TranscriptText.combine(committed, interim)
}

/** Immutable snapshot of the live voice dictation session ([VoiceDictation]). */
data class VoiceInputSnapshot(
    /** The microphone is opening (a Bluetooth or USB input can take seconds to wake); nothing is captured yet. */
    val isPreparingMicrophone: Boolean = false,
    /** Still opening after 2.5 s: the field says it is waiting and that a click cancels. */
    val isSlowMicrophoneHandshake: Boolean = false,
    /** The input being opened, once the platform names it. */
    val connectingDeviceName: String? = null,
    val isRecording: Boolean = false,
    val isConnecting: Boolean = false,
    val isFinalizing: Boolean = false,
    val isShowingPolishCompletion: Boolean = false,
    val audioLevel: Float = 0f,
    val activeOwnerId: String? = null,
    val activeBasePrefix: String = "",
    /** Finalized/polished spoken text (crystallizes in-place without re-typing). */
    val liveSettledText: String = "",
    /** Currently emerging live interim tail (paces in character-by-character with reveal). */
    val liveRevealedText: String = "",
    /** Incremented whenever SMART polish refines [liveSettledText] to drive the optical settle sweep. */
    val polishSweepTick: Long = 0L,
    /** Character indices in [liveSettledText] added or revised in the latest polish pass. */
    val polishedChangedIndices: Set<Int> = emptySet(),
    /** Starting character index in [liveSettledText] where newly crystallized text begins. */
    val polishCascadeStartIndex: Int = 0,
) {
    fun isRecording(ownerId: String): Boolean =
        (isPreparingMicrophone || isRecording || isFinalizing || isShowingPolishCompletion) && activeOwnerId == ownerId

    fun isActivelyCapturing(ownerId: String): Boolean =
        (isPreparingMicrophone || isRecording || isFinalizing) && activeOwnerId == ownerId

    val currentVisibleSpokenText: String
        get() = TranscriptText.combine(liveSettledText, liveRevealedText)
}

/** Lightweight bilingual EN / zh-CN copy helper for the voice module (no R.string edits required). */
object VoiceStrings {
    val isChinese: Boolean
        get() = platformLanguageCode() == "zh"

    private fun t(zh: String, en: String): String = if (isChinese) zh else en

    fun modeSmartShort(): String = t("智能整理", "SMART")
    fun modeVerbatimShort(): String = t("逐字转写", "Verbatim")
    fun modeSmartDisplay(): String = t("智能整理 (SMART)", "Smart Polish (SMART)")
    fun modeVerbatimDisplay(): String = t("逐字转写 (VERBATIM)", "Verbatim (VERBATIM)")
    fun modeSmartDescription(): String = t("自动去口水词、修正口误并整理标点", "Automatically removes fillers, fixes slips, and punctuates")
    fun modeVerbatimDescription(): String = t("逐字保留原话、语气词与停顿", "Keeps every spoken word and filler verbatim")
    fun localeAutoDisplay(): String = t("自动（中英混说）", "Auto (ZH / EN)")

    fun missingApiKeyError(): String = t("请先在设置中填写 Google AI Studio API Key", "Enter your Google AI Studio API Key in Settings first")
    fun missingApiKeyShort(): String = t("请先填写 API Key", "Enter your API Key first")
    fun invalidEndpointError(): String = t("无法构造 AI Studio WebSocket 地址", "Could not construct AI Studio WebSocket URL")
    fun connectTimeoutError(): String = t("连接 AI Studio 超时，请检查网络或代理设置", "Timed out connecting to AI Studio; check network or proxy settings")
    fun sessionLimitReached(): String = t("AI Studio 单次转写会话已达时长上限，已保留已转写内容", "AI Studio session time limit reached; existing transcript preserved")
    fun connectionClosedCode(code: Int): String = t("AI Studio 连接已关闭 (code $code)", "AI Studio connection closed (code $code)")
    fun connectionFailed(detail: String): String = t("AI Studio 连接失败: $detail", "AI Studio connection failed: $detail")

    fun micPermissionRequired(): String = t("请允许 Leash 使用麦克风进行语音输入", "Allow Leash to use the microphone for voice input")
    fun micPermissionDenied(): String = t("麦克风未授权，请在系统设置中开启麦克风权限", "Microphone permission denied; enable it in system Settings")
    fun audioDeviceUnavailable(): String = t("无法初始化麦克风输入设备", "Could not initialize microphone audio input")
    fun audioCaptureFailed(detail: String): String = t("无法启动麦克风录音：$detail", "Could not start microphone capture: $detail")

    fun statusPolishing(): String = t("正在整理标点…", "Polishing punctuation…")
    fun statusConnecting(): String = t("正在连接 AI Studio…", "Connecting to AI Studio…")
    fun statusListening(): String = t("正在聆听，请说话…", "Listening, speak now…")
    fun statusSmartBadge(): String = t("AI Studio · 智能整理", "AI Studio · Smart")
    fun statusVerbatimBadge(): String = t("AI Studio · 逐字转写", "AI Studio · Verbatim")
    fun switchLocaleLabel(): String = t("切换语音识别语言", "Switch voice recognition language")
    fun startVoiceLabel(): String = t("语音输入", "Voice input")
    fun stopVoiceLabel(): String = t("停止语音输入", "Stop voice input")

    fun voiceSectionTitle(): String = t("语音输入", "Voice Input")
    fun voiceSettingsTitle(): String = t("语音输入设置", "Voice Input Settings")
    fun done(): String = t("完成", "Done")
    fun liveModelLabel(): String = t("实时模型", "Live Model")
    fun apiKeyLabel(): String = "API Key"
    fun apiKeyPlaceholder(): String = "AIza…"
    fun paste(): String = t("粘贴", "Paste")
    fun showApiKey(): String = t("显示 API Key", "Show API Key")
    fun hideApiKey(): String = t("隐藏 API Key", "Hide API Key")
    fun clearApiKey(): String = t("清除 API Key", "Clear API Key")
    fun testingConnection(): String = t("测试中…", "Testing…")
    fun testConnection(): String = t("测试连接", "Test Connection")
    fun getApiKey(): String = t("获取 API Key", "Get API Key")
    fun testConnectionReady(modelId: String): String = t("连接成功 · $modelId 已就绪", "Connected · $modelId ready")
    fun modeLabel(): String = t("转写模式", "Mode")
    fun languageLabel(): String = t("默认语言", "Language")
    fun customVocabulary(): String = t("自定义词表", "Custom Vocabulary")
    fun vocabCount(count: Int): String = t("$count 词", "$count terms")
    fun settingsFooter(modeDesc: String): String = t(
        "通过 Gemini Live API WebSocket 实时流式推送 16 kHz PCM 音频并即时出字。$modeDesc。API Key 仅保存在本机应用私有存储中。",
        "Streams 16 kHz PCM audio over Gemini Live API WebSocket for real-time dictation. $modeDesc. Your API Key stays in private on-device storage.",
    )

    fun quickAddHeader(): String = t("快速添加", "Quick Add")
    fun quickAddPlaceholder(): String = t("输入新词（支持逗号批量）", "Add terms (comma-separated)")
    fun add(): String = t("添加", "Add")
    fun vocabContentHeader(): String = t("词表内容", "Vocabulary Terms")
    fun vocabEditorPlaceholder(): String = t("用逗号或换行分隔专有名词…", "Comma- or newline-separated terms…")
    fun vocabFooter(): String = t(
        "用逗号、顿号或换行分隔，可随时直接编辑删除。每次启动 AI Studio 转写时自动带上以提升专有名词准确率。",
        "Separate terms with commas or newlines. Sent automatically with each AI Studio session to improve recognition of proper nouns.",
    )
    fun resetDefaultVocab(): String = t("恢复默认词表", "Reset to Defaults")
    fun clearVocab(): String = t("清空词表", "Clear Vocabulary")
}
