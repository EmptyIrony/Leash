@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import Observation
@preconcurrency import Speech
import SwiftUI

// MARK: - Main Voice Input Controller

/// Real-time native macOS voice-to-text controller.
/// Supports two user-selectable engines:
/// 1. Local offline **SenseVoice-Small (ONNX Int8)** via `sherpa-onnx` (auto-fallback to Apple `SFSpeechRecognizer`).
/// 2. Cloud **Google AI Studio (`gemini-transcribe-live-1`)** via Gemini Live API WebSocket.
@Observable
@MainActor
final class MacVoiceInput {
    static let shared = MacVoiceInput()

    enum ActiveBackend {
        case none
        case senseVoice
        case appleSpeech
        case aiStudio
    }

    var isPreparingMicrophone = false
    var isSlowMicrophoneHandshake = false
    var connectingDeviceName: String?
    var isRecording = false
    var isConnecting = false
    var isFinalizing = false
    var isShowingPolishCompletion = false
    var audioLevel: CGFloat = 0
    var activeBasePrefix: String = ""
    /// Finalized/polished spoken text (crystallizes in-place without re-typing).
    var liveSettledText: String = ""
    /// Currently emerging live interim tail (paces in character-by-character with blur-reveal).
    var liveRevealedText: String = ""
    /// Incremented whenever SMART polish refines `liveSettledText` to drive the optical light-sweep.
    var polishSweepTick: UInt64 = 0
    /// Character indices in `liveSettledText` that were added or revised in the latest polish pass.
    var polishedChangedIndices: Set<Int> = []
    /// Starting character index in `liveSettledText` where newly crystallized text begins (earlier unchanged text stays calm).
    var polishCascadeStartIndex: Int = 0
    var errorMessage: String?

    var engineChoice: EngineChoice {
        didSet { UserDefaults.standard.set(engineChoice.rawValue, forKey: "leash.voiceEngine") }
    }

    var geminiMode: GeminiTranscriptionMode {
        didSet { UserDefaults.standard.set(geminiMode.rawValue, forKey: "leash.voiceGeminiMode") }
    }

    static let defaultGeminiVocabulary: [String] = [
        // Leash
        "Leash", "LeashMac", "leash-bridge", "bridge-rs", "Tailnet", "tsnet", "Tailscale",
        "sidecar", "mcp-relay", "LaunchAgent", "Antigravity", "agy", "Claude Code", "Codex",
        "ACP", "MCP", "JSON-RPC", "WebSocket", "Bark", "SwiftUI", "AppKit", "Jetpack Compose",
        "Keychain", "SenseVoice", "sherpa-onnx", "ONNX", "AI Studio", "Gemini Transcribe Live",
        // RE_Roguelike
        "RE_Roguelike", "RE-Roguelike", "Godot", "Godot_mono", "Spine", "SpineSprite", "Roslyn",
        "NativeAOT", "Themida", "RPK2", "PCK", "tscn", "tres", "csproj", "Shader", "CNB",
        "rcodesign", "ContentManifest", "PlayerActor", "UiRoot", "WorldRecord", "GameplayTags",
        "FlowFramework", "Relic", "Divine", "Gaze", "Shrine", "Haven", "MonsterAffix",
        "Damageable", "HitReaction", "AimAssist", "Tests/Smoke",
        "莫兰", "Molan", "军团蛾", "黑森林", "避难所", "星棘祭坛", "丁达尔光", "TyndallLight3D",
        "圣物", "神意", "凝视",
        // General dev tools
        "Xcode", "xcodebuild", "Cargo", "Rust", "Gradle", "Kotlin", "TypeScript", "GitHub", "API Key"
    ]

    var geminiApiKey: String {
        didSet { Keychain.set("geminiVoiceApiKey", geminiApiKey) }
    }

    var geminiCustomVocabularyRaw: String {
        didSet { UserDefaults.standard.set(geminiCustomVocabularyRaw, forKey: "leash.voiceGeminiCustomVocabulary") }
    }

    var geminiCustomVocabulary: [String] {
        Self.parseVocabulary(geminiCustomVocabularyRaw)
    }

    static func parseVocabulary(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；\n\r")
        var seen = Set<String>()
        var result: [String] = []
        for part in raw.components(separatedBy: separators) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
                if result.count >= 1000 { break }
            }
        }
        return result
    }

    func appendVocabularyTerms(_ input: String) {
        let incoming = Self.parseVocabulary(input)
        guard !incoming.isEmpty else { return }
        var current = geminiCustomVocabulary
        var seen = Set(current.map { $0.lowercased() })
        for term in incoming where seen.insert(term.lowercased()).inserted {
            current.append(term)
            if current.count >= 1000 { break }
        }
        geminiCustomVocabularyRaw = current.joined(separator: ", ")
    }

    func resetDefaultVocabulary() {
        geminiCustomVocabularyRaw = Self.defaultGeminiVocabulary.joined(separator: ", ")
    }

    var localeChoice: LocaleChoice {
        didSet { UserDefaults.standard.set(localeChoice.rawValue, forKey: "leash.voiceLocale") }
    }

    var usingSenseVoice: Bool { SenseVoiceEngine.isAvailable }
    var senseVoiceModelSizeMB: Int? { SenseVoiceEngine.modelDiskSizeMB }
    var usingAIStudio: Bool { engineChoice == .aiStudio }
    var hasGeminiApiKey: Bool { !geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var activeEngineTooltip: String {
        switch engineChoice {
        case .aiStudio:
            return "AI Studio 实时转写 (⌘⇧M)"
        case .local:
            return usingSenseVoice ? "本地 SenseVoice 语音输入 (⌘⇧M)" : "系统语音输入 (⌘⇧M)"
        }
    }

    @ObservationIgnored var activeBackend: ActiveBackend = .none
    @ObservationIgnored let audioWorker = AudioEngineWorker()
    @ObservationIgnored var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored var geminiClient: GeminiLiveTranscribeClient?
    @ObservationIgnored var pcm16Converter = PCM16StreamConverter()
    @ObservationIgnored var micConnectWatchdogTask: Task<Void, Never>?
    @ObservationIgnored var pollTask: Task<Void, Never>?
    @ObservationIgnored var pacerTask: Task<Void, Never>?
    @ObservationIgnored var polishCompletionTask: Task<Void, Never>?
    @ObservationIgnored var pcmAccumulator = PCMBufferAccumulator()
    @ObservationIgnored var decodeInFlight = false
    @ObservationIgnored var basePrefix: String = ""
    @ObservationIgnored var latestWindowText: String = ""
    @ObservationIgnored var onTextUpdate: ((String) -> Void)?
    @ObservationIgnored var activeOwnerID: String?
    @ObservationIgnored var startGeneration: UInt64 = 0

    private init() {
        if let savedEngine = UserDefaults.standard.string(forKey: "leash.voiceEngine"),
           let parsedEngine = EngineChoice(rawValue: savedEngine) {
            self.engineChoice = parsedEngine
        } else {
            self.engineChoice = .local
        }

        if let savedMode = UserDefaults.standard.string(forKey: "leash.voiceGeminiMode"),
           let parsedMode = GeminiTranscriptionMode(rawValue: savedMode) {
            self.geminiMode = parsedMode
        } else {
            self.geminiMode = .smart
        }

        let inUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.geminiApiKey = inUnitTests ? "" : (Keychain.get("geminiVoiceApiKey") ?? "")

        if let savedVocab = UserDefaults.standard.string(forKey: "leash.voiceGeminiCustomVocabulary") {
            self.geminiCustomVocabularyRaw = savedVocab
        } else {
            self.geminiCustomVocabularyRaw = Self.defaultGeminiVocabulary.joined(separator: ", ")
        }

        if let saved = UserDefaults.standard.string(forKey: "leash.voiceLocale"),
           let parsed = LocaleChoice(rawValue: saved) {
            self.localeChoice = parsed
        } else {
            self.localeChoice = SenseVoiceEngine.isAvailable ? .auto : (Locale.preferredLanguages.first?.hasPrefix("zh") == true ? .chinese : .english)
        }
    }

    func isRecording(for ownerID: String) -> Bool {
        (isPreparingMicrophone || isRecording || isFinalizing || isShowingPolishCompletion) && activeOwnerID == ownerID
    }

    func isActivelyCapturing(for ownerID: String) -> Bool {
        (isPreparingMicrophone || isRecording || isFinalizing) && activeOwnerID == ownerID
    }

    var currentVisibleSpokenText: String {
        GeminiLiveTranscribeClient.combineTranscript(committed: liveSettledText, interim: liveRevealedText)
    }

    /// Toggles voice dictation for `ownerID`, appending spoken text cleanly onto `currentDraft`.
    func toggle(ownerID: String, currentDraft: String, onUpdate: @escaping (String) -> Void) {
        if isFinalizing { return }
        if isShowingPolishCompletion {
            stop(skipFinalDecode: true)
        }
        if isPreparingMicrophone && activeOwnerID == ownerID {
            stop(skipFinalDecode: true)
            return
        }
        if isRecording && activeOwnerID == ownerID {
            stop()
            return
        }
        if isRecording || isPreparingMicrophone {
            stop(skipFinalDecode: true)
        }
        start(ownerID: ownerID, currentDraft: currentDraft, onUpdate: onUpdate)
    }

    func switchLocale(currentDraft: String, onUpdate: @escaping (String) -> Void) {
        localeChoice = localeChoice.next
        if (isRecording || isPreparingMicrophone), let owner = activeOwnerID {
            stop(skipFinalDecode: true)
            start(ownerID: owner, currentDraft: currentDraft, onUpdate: onUpdate)
        }
    }

    func start(ownerID: String, currentDraft: String, onUpdate: @escaping (String) -> Void) {
        errorMessage = nil
        let selectedEngine = engineChoice

        if selectedEngine == .aiStudio && !hasGeminiApiKey {
            errorMessage = String(localized: "请先在设置中填写 Google AI Studio API Key")
            MacToastCenter.shared.show(
                String(localized: "请先在设置 → 通用中填写 Google AI Studio API Key"),
                systemImage: "key.fill",
                tint: Theme.attention
            )
            return
        }

        startGeneration &+= 1
        let gen = startGeneration
        audioWorker.activate(generation: gen)
        micConnectWatchdogTask?.cancel()
        micConnectWatchdogTask = nil
        polishCompletionTask?.cancel()
        polishCompletionTask = nil
        isShowingPolishCompletion = false
        isPreparingMicrophone = true
        isSlowMicrophoneHandshake = false
        connectingDeviceName = nil
        activeOwnerID = ownerID
        onTextUpdate = onUpdate
        latestWindowText = ""
        liveSettledText = ""
        liveRevealedText = ""
        polishedChangedIndices = []
        polishCascadeStartIndex = 0
        let trimmed = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        basePrefix = trimmed.isEmpty ? "" : (currentDraft.hasSuffix(" ") || currentDraft.hasSuffix("\n") ? currentDraft : currentDraft + " ")
        activeBasePrefix = basePrefix

        let useSenseVoice = (selectedEngine == .local) && SenseVoiceEngine.isAvailable
        let needsAppleSpeech = (selectedEngine == .local) && !useSenseVoice
        if useSenseVoice {
            SenseVoiceEngine.shared.warmUp(language: localeChoice.senseVoiceCode)
        }

        Task {
            guard await ensurePermissions(needsAppleSpeech: needsAppleSpeech) else {
                if startGeneration == gen { resetTransientState() }
                return
            }
            guard startGeneration == gen else { return }
            switch selectedEngine {
            case .aiStudio:
                beginGeminiLiveSession(generation: gen)
            case .local:
                if useSenseVoice {
                    beginSenseVoiceSession(generation: gen)
                } else {
                    beginAppleSpeechSession(generation: gen)
                }
            }
        }
    }

    func stop(skipFinalDecode: Bool = false) {
        let backend = activeBackend
        let wasRecording = isRecording
        let callback = onTextUpdate
        let prefix = basePrefix
        let lang = localeChoice.senseVoiceCode
        let owner = activeOwnerID
        let lastText = currentVisibleSpokenText.isEmpty ? latestWindowText : currentVisibleSpokenText
        let activeGemini = geminiClient

        startGeneration &+= 1
        let stopGen = startGeneration
        micConnectWatchdogTask?.cancel()
        micConnectWatchdogTask = nil
        pollTask?.cancel()
        pollTask = nil
        pacerTask?.cancel()
        pacerTask = nil
        polishCompletionTask?.cancel()
        polishCompletionTask = nil
        isShowingPolishCompletion = false

        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil

        audioWorker.cancel(newGeneration: stopGen)
        isPreparingMicrophone = false
        isSlowMicrophoneHandshake = false
        connectingDeviceName = nil
        isRecording = false
        isConnecting = false
        audioLevel = 0
        activeBackend = .none

        if wasRecording && backend == .aiStudio {
            if !skipFinalDecode, let client = activeGemini {
                let trailing = pcm16Converter.drainRemainder()
                isFinalizing = true
                activeOwnerID = owner
                client.onTranscript = { [weak self] update in
                    guard let self, self.startGeneration == stopGen else { return }
                    if update.didFinalize {
                        self.applySmartPolish(settled: update.committed, prefix: prefix, onUpdate: callback)
                    } else {
                        let tail = GeminiLiveTranscribeClient.extractInterimTail(
                            committed: self.liveSettledText,
                            interim: update.interim
                        )
                        if !tail.isEmpty {
                            self.liveRevealedText = tail
                            let full = GeminiLiveTranscribeClient.combineTranscript(
                                committed: self.liveSettledText,
                                interim: tail
                            )
                            callback?(prefix + full)
                        }
                    }
                }
                client.onFinalized = { [weak self] finalText in
                    guard let self, self.startGeneration == stopGen else { return }
                    let chosen = finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? lastText : finalText
                    self.geminiClient = nil
                    self.isFinalizing = false
                    if !chosen.isEmpty {
                        self.applySmartPolish(settled: chosen, prefix: prefix, onUpdate: callback)
                        self.isShowingPolishCompletion = true
                        self.activeOwnerID = owner
                        self.polishCompletionTask = Task { [weak self] in
                            try? await Task.sleep(for: .milliseconds(520))
                            guard !Task.isCancelled, let self, self.startGeneration == stopGen else { return }
                            self.resetTransientState()
                        }
                    } else {
                        self.resetTransientState()
                    }
                }
                client.onError = { [weak self] _ in
                    guard let self, self.startGeneration == stopGen else { return }
                    if !lastText.isEmpty {
                        callback?(prefix + lastText)
                    }
                    self.geminiClient = nil
                    self.isFinalizing = false
                    self.resetTransientState()
                }
                client.finishStream(trailingAudio: trailing)
                return
            } else {
                activeGemini?.disconnect()
                geminiClient = nil
                pcm16Converter.reset()
                resetTransientState()
                return
            }
        }

        if let activeGemini {
            activeGemini.disconnect()
            geminiClient = nil
        }
        pcm16Converter.reset()

        if wasRecording && backend == .senseVoice && !skipFinalDecode {
            let finalSamples = pcmAccumulator.drainFinalSpeech()
            if finalSamples.count >= 4800 {
                isFinalizing = true
                activeOwnerID = owner
                SenseVoiceEngine.shared.transcribe(samples: finalSamples, language: lang) { [weak self] text in
                    Task { @MainActor [weak self] in
                        guard let self, self.startGeneration == stopGen else { return }
                        if let text, !text.isEmpty {
                            callback?(prefix + text)
                        }
                        self.isFinalizing = false
                        self.resetTransientState()
                    }
                }
                return
            }
        } else {
            pcmAccumulator.reset()
        }

        resetTransientState()
    }

    func resetTransientState() {
        micConnectWatchdogTask?.cancel()
        micConnectWatchdogTask = nil
        pacerTask?.cancel()
        pacerTask = nil
        polishCompletionTask?.cancel()
        polishCompletionTask = nil
        isPreparingMicrophone = false
        isSlowMicrophoneHandshake = false
        connectingDeviceName = nil
        isRecording = false
        isConnecting = false
        isFinalizing = false
        isShowingPolishCompletion = false
        activeBackend = .none
        audioLevel = 0
        decodeInFlight = false
        latestWindowText = ""
        activeBasePrefix = ""
        liveSettledText = ""
        liveRevealedText = ""
        polishedChangedIndices = []
        polishCascadeStartIndex = 0
        activeOwnerID = nil
        onTextUpdate = nil
    }
}
