#if os(iOS)
@preconcurrency import AVFoundation
import Foundation
import Observation
import QuartzCore
import SwiftUI

/// Real-time iOS voice-to-text controller backed by Google AI Studio (`gemini-transcribe-live-1`)
/// over Gemini Live API WebSocket, with character-by-character blur-reveal pacing and in-place
/// SMART polish crystallization matching LeashMac.
@Observable
@MainActor
final class IOSVoiceInput {
    static let shared = IOSVoiceInput()

    enum LocaleChoice: String, CaseIterable, Identifiable {
        case auto = "auto"
        case chinese = "zh-CN"
        case english = "en-US"

        var id: String { rawValue }

        var shortLabel: String {
            switch self {
            case .auto: "自动"
            case .chinese: "中"
            case .english: "EN"
            }
        }

        var displayName: String {
            switch self {
            case .auto: "自动（中英混说）"
            case .chinese: "中文"
            case .english: "English"
            }
        }

        var geminiLanguageCodes: [String] {
            switch self {
            case .auto: []
            case .chinese: ["zh-CN"]
            case .english: ["en-US"]
            }
        }

        var next: LocaleChoice {
            switch self {
            case .auto: .chinese
            case .chinese: .english
            case .english: .auto
            }
        }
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

    private(set) var isRecording = false
    private(set) var isConnecting = false
    private(set) var isFinalizing = false
    private(set) var isShowingPolishCompletion = false
    private(set) var audioLevel: CGFloat = 0
    private(set) var activeBasePrefix: String = ""
    /// Finalized/polished spoken text (crystallizes in-place without re-typing).
    private(set) var liveSettledText: String = ""
    /// Currently emerging live interim tail (paces in character-by-character with blur-reveal).
    private(set) var liveRevealedText: String = ""
    /// Incremented whenever SMART polish refines `liveSettledText` to drive the optical settle cascade.
    private(set) var polishSweepTick: UInt64 = 0
    /// Character indices in `liveSettledText` that were added or revised in the latest polish pass.
    private(set) var polishedChangedIndices: Set<Int> = []
    /// Starting character index in `liveSettledText` where newly crystallized text begins.
    private(set) var polishCascadeStartIndex: Int = 0
    private(set) var errorMessage: String?

    var geminiMode: GeminiTranscriptionMode {
        didSet { UserDefaults.standard.set(geminiMode.rawValue, forKey: "leash.voiceGeminiMode") }
    }

    var geminiApiKey: String {
        didSet { Keychain.set("geminiVoiceApiKey", geminiApiKey) }
    }

    var geminiCustomVocabularyRaw: String {
        didSet { UserDefaults.standard.set(geminiCustomVocabularyRaw, forKey: "leash.voiceGeminiCustomVocabulary") }
    }

    var geminiCustomVocabulary: [String] {
        Self.parseVocabulary(geminiCustomVocabularyRaw)
    }

    var localeChoice: LocaleChoice {
        didSet { UserDefaults.standard.set(localeChoice.rawValue, forKey: "leash.voiceLocale") }
    }

    var hasGeminiApiKey: Bool {
        !geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var lastAudioLevelPublish: CFTimeInterval = 0
    @ObservationIgnored private var geminiClient: GeminiLiveTranscribeClient?
    @ObservationIgnored private var pcm16Converter = PCM16StreamConverter()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var audioSessionActive = false
    @ObservationIgnored private var pacerTask: Task<Void, Never>?
    @ObservationIgnored private var polishCompletionTask: Task<Void, Never>?
    @ObservationIgnored private var basePrefix: String = ""
    @ObservationIgnored private var latestWindowText: String = ""
    @ObservationIgnored private var onTextUpdate: ((String) -> Void)?
    @ObservationIgnored private var onErrorNotice: ((String) -> Void)?
    @ObservationIgnored private var activeOwnerID: String?
    @ObservationIgnored private var startGeneration: UInt64 = 0

    private init() {
        if let savedMode = UserDefaults.standard.string(forKey: "leash.voiceGeminiMode"),
           let parsedMode = GeminiTranscriptionMode(rawValue: savedMode) {
            self.geminiMode = parsedMode
        } else {
            self.geminiMode = .smart
        }

        self.geminiApiKey = Keychain.get("geminiVoiceApiKey") ?? ""

        if let savedVocab = UserDefaults.standard.string(forKey: "leash.voiceGeminiCustomVocabulary") {
            self.geminiCustomVocabularyRaw = savedVocab
        } else {
            self.geminiCustomVocabularyRaw = Self.defaultGeminiVocabulary.joined(separator: ", ")
        }

        if let saved = UserDefaults.standard.string(forKey: "leash.voiceLocale"),
           let parsed = LocaleChoice(rawValue: saved) {
            self.localeChoice = parsed
        } else {
            self.localeChoice = .auto
        }
    }

    func isRecording(for ownerID: String) -> Bool {
        (isRecording || isFinalizing || isShowingPolishCompletion) && activeOwnerID == ownerID
    }

    func isActivelyCapturing(for ownerID: String) -> Bool {
        (isRecording || isFinalizing) && activeOwnerID == ownerID
    }

    private var currentVisibleSpokenText: String {
        GeminiLiveTranscribeClient.combineTranscript(committed: liveSettledText, interim: liveRevealedText)
    }

    /// Toggles voice dictation for `ownerID`, appending spoken text cleanly onto `currentDraft`.
    func toggle(
        ownerID: String,
        currentDraft: String,
        onUpdate: @escaping (String) -> Void,
        onError: @escaping (String) -> Void = { _ in },
        onMissingApiKey: @escaping () -> Void = {}
    ) {
        if isFinalizing { return }
        if isShowingPolishCompletion {
            stop(skipFinalDecode: true)
        }
        if isRecording && activeOwnerID == ownerID {
            Haptics.impact(.light)
            stop()
            return
        }
        if isRecording {
            stop(skipFinalDecode: true)
        }
        start(
            ownerID: ownerID,
            currentDraft: currentDraft,
            onUpdate: onUpdate,
            onError: onError,
            onMissingApiKey: onMissingApiKey
        )
    }

    func switchLocale(
        currentDraft: String,
        onUpdate: @escaping (String) -> Void,
        onError: @escaping (String) -> Void = { _ in }
    ) {
        localeChoice = localeChoice.next
        Haptics.selection()
        if isRecording, let owner = activeOwnerID {
            stop(skipFinalDecode: true)
            start(ownerID: owner, currentDraft: currentDraft, onUpdate: onUpdate, onError: onError)
        }
    }

    func start(
        ownerID: String,
        currentDraft: String,
        onUpdate: @escaping (String) -> Void,
        onError: @escaping (String) -> Void = { _ in },
        onMissingApiKey: @escaping () -> Void = {}
    ) {
        errorMessage = nil

        guard hasGeminiApiKey else {
            let msg = String(localized: "请先在设置中填写 Google AI Studio API Key")
            errorMessage = msg
            Haptics.warning()
            onMissingApiKey()
            return
        }

        startGeneration &+= 1
        let gen = startGeneration
        polishCompletionTask?.cancel()
        polishCompletionTask = nil
        isShowingPolishCompletion = false
        activeOwnerID = ownerID
        onTextUpdate = onUpdate
        onErrorNotice = onError
        latestWindowText = ""
        liveSettledText = ""
        liveRevealedText = ""
        polishedChangedIndices = []
        polishCascadeStartIndex = 0
        let trimmed = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        basePrefix = trimmed.isEmpty ? "" : (currentDraft.hasSuffix(" ") || currentDraft.hasSuffix("\n") ? currentDraft : currentDraft + " ")
        activeBasePrefix = basePrefix

        Task {
            guard await ensureMicrophonePermission() else {
                if startGeneration == gen { resetTransientState() }
                return
            }
            guard startGeneration == gen else { return }
            beginGeminiLiveSession(generation: gen)
        }
    }

    func stop(skipFinalDecode: Bool = false) {
        let wasRecording = isRecording
        let callback = onTextUpdate
        let errorCallback = onErrorNotice
        let prefix = basePrefix
        let owner = activeOwnerID
        let lastText = currentVisibleSpokenText.isEmpty ? latestWindowText : currentVisibleSpokenText
        let activeGemini = geminiClient

        startGeneration &+= 1
        let stopGen = startGeneration
        pacerTask?.cancel()
        pacerTask = nil
        polishCompletionTask?.cancel()
        polishCompletionTask = nil
        isShowingPolishCompletion = false

        removeObservers()

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil
        deactivateAudioSession()

        isRecording = false
        isConnecting = false
        audioLevel = 0

        if wasRecording {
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
                        Haptics.selection()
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
                client.onError = { [weak self] message in
                    guard let self, self.startGeneration == stopGen else { return }
                    if !lastText.isEmpty {
                        callback?(prefix + lastText)
                    } else {
                        errorCallback?(message)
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
        resetTransientState()
    }

    private func resetTransientState() {
        pacerTask?.cancel()
        pacerTask = nil
        polishCompletionTask?.cancel()
        polishCompletionTask = nil
        isRecording = false
        isConnecting = false
        isFinalizing = false
        isShowingPolishCompletion = false
        audioLevel = 0
        latestWindowText = ""
        activeBasePrefix = ""
        liveSettledText = ""
        liveRevealedText = ""
        polishedChangedIndices = []
        polishCascadeStartIndex = 0
        activeOwnerID = nil
        onTextUpdate = nil
        onErrorNotice = nil
    }

    // MARK: - Optical Pacer & In-Place Smart Polish

    /// Commits a finalized/polished transcript in-place without erasing or re-typing the paragraph.
    private func applySmartPolish(settled: String, prefix: String, onUpdate: ((String) -> Void)?) {
        let clean = settled.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        pacerTask?.cancel()
        pacerTask = nil

        let previousSettled = liveSettledText
        let previousFull = currentVisibleSpokenText
        let changed = Self.computeChangedIndices(from: previousFull, to: clean)

        let prevSettledChars = Array(previousSettled)
        let newChars = Array(clean)
        var lockedPrefix = 0
        let limit = min(prevSettledChars.count, newChars.count)
        while lockedPrefix < limit && prevSettledChars[lockedPrefix] == newChars[lockedPrefix] {
            lockedPrefix += 1
        }

        liveSettledText = clean
        liveRevealedText = ""
        latestWindowText = ""
        polishedChangedIndices = changed
        polishCascadeStartIndex = lockedPrefix
        polishSweepTick &+= 1
        onUpdate?(prefix + clean)
    }

    private static func computeChangedIndices(from oldText: String, to newText: String) -> Set<Int> {
        let oldChars = Array(oldText)
        let newChars = Array(newText)
        guard !newChars.isEmpty else { return [] }
        if oldChars.isEmpty {
            return Set(0..<newChars.count)
        }
        let diff = newChars.difference(from: oldChars)
        var indices = Set<Int>()
        for change in diff {
            if case .insert(let offset, _, _) = change {
                indices.insert(offset)
            }
        }
        return indices
    }

    /// Smoothly paces incoming interim ASR text character-by-character so new words flow in continuously.
    private func scheduleSmoothReveal(target: String, generation: UInt64) {
        latestWindowText = target
        pacerTask?.cancel()

        let currentChars = Array(liveRevealedText)
        let targetChars = Array(target)

        var common = 0
        let limit = min(currentChars.count, targetChars.count)
        while common < limit && currentChars[common] == targetChars[common] {
            common += 1
        }

        var shownCount = common
        if shownCount < currentChars.count {
            liveRevealedText = String(targetChars.prefix(shownCount))
            emitCombinedDraft()
        }

        if shownCount >= targetChars.count {
            let finalStr = String(targetChars)
            if liveRevealedText != finalStr {
                liveRevealedText = finalStr
                emitCombinedDraft()
            }
            return
        }

        pacerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRecording, self.startGeneration == generation else { break }
                let latestChars = Array(self.latestWindowText)
                if shownCount >= latestChars.count { break }

                shownCount += 1
                self.liveRevealedText = String(latestChars.prefix(shownCount))
                self.emitCombinedDraft()

                let backlog = latestChars.count - shownCount
                if backlog <= 0 { break }
                let delayMs: Int = backlog > 12 ? 16 : (backlog > 5 ? 26 : 38)
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
        }
    }

    private func emitCombinedDraft() {
        let full = currentVisibleSpokenText
        onTextUpdate?(basePrefix + full)
    }

    // MARK: - Permissions & Audio Session

    private func ensureMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .undetermined:
            let granted = await AVAudioApplication.requestRecordPermission()
            if !granted {
                let msg = String(localized: "请允许 Leash 使用麦克风进行语音输入")
                errorMessage = msg
                Haptics.error()
                onErrorNotice?(msg)
            }
            return granted
        case .denied:
            let msg = String(localized: "麦克风未授权，请在系统设置中开启麦克风权限")
            errorMessage = msg
            Haptics.error()
            onErrorNotice?(msg)
            return false
        @unknown default:
            return false
        }
    }

    private func activateAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]
        )
        try session.setActive(true)
        audioSessionActive = true
    }

    private func deactivateAudioSession() {
        guard audioSessionActive else { return }
        audioSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Gemini Live Session

    private func beginGeminiLiveSession(generation: UInt64) {
        do {
            try activateAudioSession()
        } catch {
            let msg = String(localized: "无法启动麦克风会话：\(error.localizedDescription)")
            errorMessage = msg
            Haptics.error()
            onErrorNotice?(msg)
            resetTransientState()
            return
        }

        let session = AVAudioSession.sharedInstance()
        guard session.isInputAvailable else {
            let msg = String(localized: "未检测到可用麦克风输入设备")
            errorMessage = msg
            Haptics.error()
            onErrorNotice?(msg)
            deactivateAudioSession()
            resetTransientState()
            return
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let outFormat = inputNode.outputFormat(forBus: 0)
        guard outFormat.sampleRate > 0, outFormat.channelCount > 0 else {
            let msg = String(localized: "未检测到可用麦克风输入格式")
            errorMessage = msg
            Haptics.error()
            onErrorNotice?(msg)
            deactivateAudioSession()
            resetTransientState()
            return
        }

        pcm16Converter.reset()
        let converter = pcm16Converter

        let client = GeminiLiveTranscribeClient()
        client.onReady = { [weak self] in
            guard let self, self.isRecording, self.startGeneration == generation else { return }
            self.isConnecting = false
        }
        client.onTranscript = { [weak self] update in
            guard let self, self.isRecording, self.startGeneration == generation else { return }
            if update.didFinalize {
                self.applySmartPolish(settled: update.committed, prefix: self.basePrefix, onUpdate: self.onTextUpdate)
            } else {
                if !update.committed.isEmpty && self.liveSettledText != update.committed {
                    self.liveSettledText = update.committed
                }
                let tail = GeminiLiveTranscribeClient.extractInterimTail(
                    committed: self.liveSettledText,
                    interim: update.interim
                )
                if !tail.isEmpty {
                    self.scheduleSmoothReveal(target: tail, generation: generation)
                }
            }
        }
        client.onError = { [weak self] message in
            guard let self, self.startGeneration == generation else { return }
            let preserved = self.currentVisibleSpokenText
            if !preserved.isEmpty {
                self.onTextUpdate?(self.basePrefix + preserved)
            }
            self.errorMessage = message
            Haptics.error()
            let notify = self.onErrorNotice
            self.stop(skipFinalDecode: true)
            notify?(message)
        }

        let config = GeminiLiveTranscribeClient.Config(
            apiKey: geminiApiKey,
            languageCodes: localeChoice.geminiLanguageCodes,
            mode: geminiMode,
            customVocabulary: geminiCustomVocabulary
        )

        inputNode.removeTap(onBus: 0)
        Self.installPCM16StreamTap(
            on: inputNode,
            converter: converter,
            onChunks: { [weak self] chunks in
                Task { @MainActor [weak self] in
                    guard let self, self.isRecording, self.startGeneration == generation,
                          let activeClient = self.geminiClient else { return }
                    for chunk in chunks {
                        activeClient.sendAudioChunk(chunk)
                    }
                }
            },
            onLevel: { [weak self] level in
                Task { @MainActor [weak self] in
                    guard let self, self.isRecording, self.startGeneration == generation else { return }
                    let now = CACurrentMediaTime()
                    let minStep: CFTimeInterval = IOSPowerPolicy.shared.isEcoMode ? 0.066 : 0.04
                    guard now - self.lastAudioLevelPublish >= minStep else { return }
                    let smoothed = self.audioLevel * 0.55 + level * 0.45
                    let next: CGFloat = smoothed < 0.01 ? 0 : smoothed
                    guard abs(next - self.audioLevel) >= 0.015 || (next == 0 && self.audioLevel != 0) else { return }
                    self.lastAudioLevelPublish = now
                    self.audioLevel = next
                }
            }
        )

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            deactivateAudioSession()
            errorMessage = error.localizedDescription
            Haptics.error()
            onErrorNotice?(error.localizedDescription)
            resetTransientState()
            return
        }

        audioEngine = engine
        geminiClient = client
        isRecording = true
        isConnecting = true
        Haptics.impact(.light)
        installAudioObservers(engine: engine, generation: generation)
        client.connect(config: config)
    }

    private func installAudioObservers(engine: AVAudioEngine, generation: UInt64) {
        removeObservers()
        let nc = NotificationCenter.default

        observers.append(nc.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.startGeneration == generation else { return }
                let notify = self.onErrorNotice
                self.stop()
                notify?(String(localized: "音频设备已切换，语音输入已停止"))
            }
        })

        observers.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw.flatMap({ AVAudioSession.InterruptionType(rawValue: $0) }) == .began else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.startGeneration == generation else { return }
                self.stop()
            }
        })

        observers.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard raw.flatMap({ AVAudioSession.RouteChangeReason(rawValue: $0) }) == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.startGeneration == generation else { return }
                let notify = self.onErrorNotice
                self.stop()
                notify?(String(localized: "音频设备已断开，语音输入已停止"))
            }
        })
    }

    private func removeObservers() {
        let nc = NotificationCenter.default
        for obs in observers {
            nc.removeObserver(obs)
        }
        observers.removeAll()
    }

    // MARK: - Nonisolated Audio Tap & Metering

    nonisolated private static func installPCM16StreamTap(
        on inputNode: AVAudioInputNode,
        converter: PCM16StreamConverter,
        onChunks: @escaping @Sendable ([Data]) -> Void,
        onLevel: @escaping @Sendable (CGFloat) -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            let chunks = converter.append(buffer: buffer)
            if !chunks.isEmpty {
                onChunks(chunks)
            }
            onLevel(computeRMS(buffer))
        }
    }

    nonisolated private static func computeRMS(_ buffer: AVAudioPCMBuffer) -> CGFloat {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }

        var sum: Float = 0
        if let data = buffer.floatChannelData?[0] {
            for i in 0..<count {
                let s = data[i]
                sum += s * s
            }
        } else if let data = buffer.int16ChannelData?[0] {
            let scale: Float = 1.0 / Float(Int16.max)
            for i in 0..<count {
                let s = Float(data[i]) * scale
                sum += s * s
            }
        } else {
            return 0
        }

        let rms = sqrt(sum / Float(count))
        return min(max(CGFloat(rms) * 8.5, 0.08), 1.0)
    }
}
#endif
