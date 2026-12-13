@preconcurrency import AVFoundation
import CoreAudio
import Foundation
import Observation
@preconcurrency import Speech
import SwiftUI

// MARK: - C FFI to MacSenseVoiceShim.c (dlopen'd libsherpa-onnx-c-api.dylib)

@_silgen_name("leash_sv_load_runtime")
private func leash_sv_load_runtime(_ dylibPath: UnsafePointer<CChar>) -> Int32

@_silgen_name("leash_sv_create")
private func leash_sv_create(
    _ modelPath: UnsafePointer<CChar>,
    _ tokensPath: UnsafePointer<CChar>,
    _ language: UnsafePointer<CChar>,
    _ numThreads: Int32
) -> UnsafeMutableRawPointer?

@_silgen_name("leash_sv_transcribe")
private func leash_sv_transcribe(
    _ handle: UnsafeMutableRawPointer?,
    _ samples: UnsafePointer<Float>,
    _ numSamples: Int32,
    _ sampleRate: Int32
) -> UnsafeMutablePointer<CChar>?

@_silgen_name("leash_sv_free_string")
private func leash_sv_free_string(_ s: UnsafeMutablePointer<CChar>?)

@_silgen_name("leash_sv_destroy")
private func leash_sv_destroy(_ handle: UnsafeMutableRawPointer?)

// MARK: - Local SenseVoice-Small Engine (100% offline, lazy-loaded, auto-unloads when idle)

private final class SenseVoiceEngine: @unchecked Sendable {
    static let shared = SenseVoiceEngine()

    private let queue = DispatchQueue(label: "dev.leash.sensevoice", qos: .userInitiated)
    private var handle: UnsafeMutableRawPointer?
    private var loadedLanguage: String?
    private var idleWorkItem: DispatchWorkItem?

    struct ModelPaths {
        let dylibPath: String
        let modelPath: String
        let tokensPath: String
    }

    static func locateFiles() -> ModelPaths? {
        guard let frameworksURL = Bundle.main.privateFrameworksURL else { return nil }
        let dylibURL = frameworksURL.appendingPathComponent("libsherpa-onnx-c-api.dylib")
        guard FileManager.default.fileExists(atPath: dylibURL.path) else { return nil }

        var candidates: [URL] = []
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(appSupport.appendingPathComponent("Leash/Models/sensevoice-small", isDirectory: true))
        }
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("Models/sensevoice-small", isDirectory: true))
        }

        for dir in candidates {
            let model = dir.appendingPathComponent("model.int8.onnx")
            let tokens = dir.appendingPathComponent("tokens.txt")
            if FileManager.default.fileExists(atPath: model.path),
               FileManager.default.fileExists(atPath: tokens.path) {
                return ModelPaths(dylibPath: dylibURL.path, modelPath: model.path, tokensPath: tokens.path)
            }
        }
        return nil
    }

    static var isAvailable: Bool {
        locateFiles() != nil
    }

    static var modelDiskSizeMB: Int? {
        guard let paths = locateFiles(),
              let attrs = try? FileManager.default.attributesOfItem(atPath: paths.modelPath),
              let bytes = attrs[.size] as? NSNumber else {
            return nil
        }
        return Int((bytes.doubleValue / 1_048_576.0).rounded())
    }

    /// Ensures the ONNX recognizer is loaded on the background queue for `language`.
    func warmUp(language: String) {
        queue.async { [self] in
            _ = self.ensureLoadedLocked(language: language)
            self.scheduleIdleUnloadLocked()
        }
    }

    /// Transcribes 16 kHz mono Float32 PCM samples off the main thread.
    func transcribe(samples: [Float], language: String, completion: @escaping @Sendable (String?) -> Void) {
        guard samples.count >= 1600 else {
            completion(nil)
            return
        }
        queue.async { [self] in
            self.idleWorkItem?.cancel()
            guard let h = self.ensureLoadedLocked(language: language) else {
                completion(nil)
                return
            }
            let text: String? = samples.withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return nil }
                guard let cstr = leash_sv_transcribe(h, base, Int32(buf.count), 16000) else { return nil }
                defer { leash_sv_free_string(cstr) }
                let s = String(cString: cstr).trimmingCharacters(in: .whitespacesAndNewlines)
                return s.isEmpty ? nil : s
            }
            self.scheduleIdleUnloadLocked()
            completion(text)
        }
    }

    private func ensureLoadedLocked(language: String) -> UnsafeMutableRawPointer? {
        if let h = handle, loadedLanguage == language {
            return h
        }
        if let old = handle {
            leash_sv_destroy(old)
            handle = nil
            loadedLanguage = nil
        }
        guard let paths = Self.locateFiles() else { return nil }
        let ok = paths.dylibPath.withCString { leash_sv_load_runtime($0) }
        guard ok != 0 else { return nil }

        let threads = Int32(min(max(ProcessInfo.processInfo.activeProcessorCount / 2, 2), 4))
        let h = paths.modelPath.withCString { mp in
            paths.tokensPath.withCString { tp in
                language.withCString { lp in
                    leash_sv_create(mp, tp, lp, threads)
                }
            }
        }
        handle = h
        loadedLanguage = h != nil ? language : nil
        return h
    }

    /// Reclaims model RAM back to 0 MB after 3 minutes of inactivity.
    private func scheduleIdleUnloadLocked() {
        idleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let h = self.handle else { return }
            leash_sv_destroy(h)
            self.handle = nil
            self.loadedLanguage = nil
        }
        idleWorkItem = item
        queue.asyncAfter(deadline: .now() + 180, execute: item)
    }
}

// MARK: - Lock-Protected 16 kHz Mono PCM Buffer with Adaptive Speech Gate (VAD)

private final class PCMBufferAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var preRoll: [Float] = []
    private var voicedSampleCount: Int = 0
    private var lastDecodedVoicedCount: Int = 0
    private var hangoverSamplesRemaining: Int = 0
    private var noiseFloorRMS: Float = 0.008

    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var converterInputKey: String?

    private static let preRollMaxSamples = 5600       // 0.35s look-back so first syllable is never clipped
    private static let hangoverSamples = 10400        // 0.65s tail after speech drops so mid-sentence pauses stay natural
    private static let minSpeechRMS: Float = 0.018    // baseline floor above room hum / breathing

    func reset() {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        preRoll.removeAll(keepingCapacity: true)
        voicedSampleCount = 0
        lastDecodedVoicedCount = 0
        hangoverSamplesRemaining = 0
        noiseFloorRMS = 0.008
        converter = nil
        converterInputKey = nil
        lock.unlock()
    }

    func append(buffer: AVAudioPCMBuffer) {
        let srcFmt = buffer.format
        guard buffer.frameLength > 0, srcFmt.sampleRate > 0 else { return }

        let key = "\(srcFmt.sampleRate)-\(srcFmt.channelCount)-\(srcFmt.commonFormat.rawValue)-\(srcFmt.isInterleaved)"
        var converted: [Float] = []

        if srcFmt.sampleRate == 16000 && srcFmt.channelCount == 1 && srcFmt.commonFormat == .pcmFormatFloat32,
           let ptr = buffer.floatChannelData?[0] {
            converted = Array(UnsafeBufferPointer(start: ptr, count: Int(buffer.frameLength)))
        } else {
            lock.lock()
            if converter == nil || converterInputKey != key {
                converter = AVAudioConverter(from: srcFmt, to: targetFormat)
                converterInputKey = key
            }
            let conv = converter
            lock.unlock()

            guard let conv else { return }
            let ratio = 16000.0 / srcFmt.sampleRate
            let outFrames = AVAudioFrameCount(max(64, ceil(Double(buffer.frameLength) * ratio) + 32))
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else { return }

            var consumed = false
            var err: NSError?
            conv.convert(to: outBuf, error: &err) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }
            if err == nil, outBuf.frameLength > 0, let ptr = outBuf.floatChannelData?[0] {
                converted = Array(UnsafeBufferPointer(start: ptr, count: Int(outBuf.frameLength)))
            }
        }

        guard !converted.isEmpty else { return }

        // Compute RMS of the 16 kHz mono chunk for adaptive Voice Activity Detection.
        var sumSq: Float = 0
        for s in converted { sumSq += s * s }
        let rms = sqrt(sumSq / Float(converted.count))

        lock.lock()
        defer { lock.unlock() }

        let threshold = max(Self.minSpeechRMS, noiseFloorRMS * 2.8)
        let isSpeechChunk = rms >= threshold

        if isSpeechChunk {
            // Flush look-back pre-roll when transitioning from silence -> speech so leading consonants are intact.
            if hangoverSamplesRemaining == 0 && !preRoll.isEmpty {
                appendCappedLocked(preRoll)
                preRoll.removeAll(keepingCapacity: true)
            }
            appendCappedLocked(converted)
            voicedSampleCount += converted.count
            hangoverSamplesRemaining = Self.hangoverSamples
        } else {
            // Adapt noise floor slowly during quiet periods (clamped so loud bursts never raise floor too high).
            let clamped = min(max(rms, 0.003), 0.022)
            noiseFloorRMS = noiseFloorRMS * 0.94 + clamped * 0.06

            if hangoverSamplesRemaining > 0 {
                appendCappedLocked(converted)
                hangoverSamplesRemaining = max(0, hangoverSamplesRemaining - converted.count)
            } else {
                // Pure silence/thinking: keep only a small rolling pre-roll, never feed dead air into SenseVoice.
                preRoll.append(contentsOf: converted)
                if preRoll.count > Self.preRollMaxSamples {
                    preRoll.removeFirst(preRoll.count - Self.preRollMaxSamples)
                }
            }
        }
    }

    private func appendCappedLocked(_ chunk: [Float]) {
        let maxSamples = 16000 * 28
        let remaining = maxSamples - samples.count
        guard remaining > 0 else { return }
        if chunk.count <= remaining {
            samples.append(contentsOf: chunk)
        } else {
            samples.append(contentsOf: chunk.prefix(remaining))
        }
    }

    /// Returns a PCM snapshot ONLY when meaningful new voiced speech arrived (prevents silence hallucinations).
    func snapshotIfNewAudio(minNewVoicedSamples: Int) -> [Float]? {
        lock.lock()
        defer { lock.unlock() }
        guard voicedSampleCount >= 3200,
              voicedSampleCount - lastDecodedVoicedCount >= minNewVoicedSamples,
              samples.count >= 4800 else {
            return nil
        }
        lastDecodedVoicedCount = voicedSampleCount
        return samples
    }

    func currentDurationSeconds() -> Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(samples.count) / 16000.0
    }

    /// Drains accumulated speech for the final decode; returns empty if no real speech was ever detected.
    func drainFinalSpeech() -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        let hadRealSpeech = voicedSampleCount >= 3200 && samples.count >= 4800
        let out = hadRealSpeech ? samples : []
        samples.removeAll(keepingCapacity: true)
        preRoll.removeAll(keepingCapacity: true)
        voicedSampleCount = 0
        lastDecodedVoicedCount = 0
        hangoverSamplesRemaining = 0
        return out
    }
}

// MARK: - Main Voice Input Controller

/// Real-time native macOS voice-to-text controller.
/// Supports two user-selectable engines:
/// 1. Local offline **SenseVoice-Small (ONNX Int8)** via `sherpa-onnx` (auto-fallback to Apple `SFSpeechRecognizer`).
/// 2. Cloud **Google AI Studio (`gemini-transcribe-live-1`)** via Gemini Live API WebSocket.
@Observable
@MainActor
final class MacVoiceInput {
    static let shared = MacVoiceInput()

    enum EngineChoice: String, CaseIterable, Identifiable {
        case local = "local"
        case aiStudio = "aiStudio"

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .local: "本地模型"
            case .aiStudio: "AI Studio 实时转写"
            }
        }
    }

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

        var senseVoiceCode: String {
            switch self {
            case .auto: "auto"
            case .chinese: "zh"
            case .english: "en"
            }
        }

        var appleLocaleID: String {
            switch self {
            case .auto: Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "zh-CN" : "en-US"
            case .chinese: "zh-CN"
            case .english: "en-US"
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

    private enum ActiveBackend {
        case none
        case senseVoice
        case appleSpeech
        case aiStudio
    }

    private(set) var isRecording = false
    private(set) var isConnecting = false
    private(set) var isFinalizing = false
    private(set) var audioLevel: CGFloat = 0
    private(set) var activeBasePrefix: String = ""
    private(set) var liveRevealedText: String = ""
    private(set) var errorMessage: String?

    var engineChoice: EngineChoice {
        didSet { UserDefaults.standard.set(engineChoice.rawValue, forKey: "leash.voiceEngine") }
    }

    var geminiMode: GeminiTranscriptionMode {
        didSet { UserDefaults.standard.set(geminiMode.rawValue, forKey: "leash.voiceGeminiMode") }
    }

    var geminiApiKey: String {
        didSet { Keychain.set("geminiVoiceApiKey", geminiApiKey) }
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

    @ObservationIgnored private var activeBackend: ActiveBackend = .none
    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var geminiClient: GeminiLiveTranscribeClient?
    @ObservationIgnored private var pcm16Converter = PCM16StreamConverter()
    @ObservationIgnored private var configObserver: NSObjectProtocol?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var pacerTask: Task<Void, Never>?
    @ObservationIgnored private var pcmAccumulator = PCMBufferAccumulator()
    @ObservationIgnored private var decodeInFlight = false
    @ObservationIgnored private var basePrefix: String = ""
    @ObservationIgnored private var latestWindowText: String = ""
    @ObservationIgnored private var onTextUpdate: ((String) -> Void)?
    @ObservationIgnored private var activeOwnerID: String?
    @ObservationIgnored private var startGeneration: UInt64 = 0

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

        self.geminiApiKey = Keychain.get("geminiVoiceApiKey") ?? ""

        if let saved = UserDefaults.standard.string(forKey: "leash.voiceLocale"),
           let parsed = LocaleChoice(rawValue: saved) {
            self.localeChoice = parsed
        } else {
            self.localeChoice = SenseVoiceEngine.isAvailable ? .auto : (Locale.preferredLanguages.first?.hasPrefix("zh") == true ? .chinese : .english)
        }
    }

    func isRecording(for ownerID: String) -> Bool {
        (isRecording || isFinalizing) && activeOwnerID == ownerID
    }

    /// Toggles voice dictation for `ownerID`, appending spoken text cleanly onto `currentDraft`.
    func toggle(ownerID: String, currentDraft: String, onUpdate: @escaping (String) -> Void) {
        if isFinalizing { return }
        if isRecording && activeOwnerID == ownerID {
            stop()
            return
        }
        if isRecording {
            stop(skipFinalDecode: true)
        }
        start(ownerID: ownerID, currentDraft: currentDraft, onUpdate: onUpdate)
    }

    func switchLocale(currentDraft: String, onUpdate: @escaping (String) -> Void) {
        localeChoice = localeChoice.next
        if isRecording, let owner = activeOwnerID {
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
        activeOwnerID = ownerID
        onTextUpdate = onUpdate
        latestWindowText = ""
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
        let lastText = latestWindowText
        let activeGemini = geminiClient

        startGeneration &+= 1
        let stopGen = startGeneration
        pollTask?.cancel()
        pollTask = nil
        pacerTask?.cancel()
        pacerTask = nil

        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
            configObserver = nil
        }
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil

        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil
        isRecording = false
        isConnecting = false
        audioLevel = 0
        activeBackend = .none

        if wasRecording && backend == .aiStudio {
            if !skipFinalDecode, let client = activeGemini {
                let trailing = pcm16Converter.drainRemainder()
                isFinalizing = true
                activeOwnerID = owner
                client.onTranscript = { [weak self] text in
                    guard let self, self.startGeneration == stopGen else { return }
                    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        self.liveRevealedText = clean
                        callback?(prefix + clean)
                    }
                }
                client.onFinalized = { [weak self] finalText in
                    guard let self, self.startGeneration == stopGen else { return }
                    let chosen = finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? lastText : finalText
                    if !chosen.isEmpty {
                        callback?(prefix + chosen)
                    }
                    self.geminiClient = nil
                    self.isFinalizing = false
                    self.resetTransientState()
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

    private func resetTransientState() {
        pacerTask?.cancel()
        pacerTask = nil
        isRecording = false
        isConnecting = false
        isFinalizing = false
        activeBackend = .none
        audioLevel = 0
        decodeInFlight = false
        latestWindowText = ""
        activeBasePrefix = ""
        liveRevealedText = ""
        activeOwnerID = nil
        onTextUpdate = nil
    }

    /// Smoothly paces incoming ASR text character-by-character so words flow in continuously
    /// instead of jumping in abrupt multi-word blocks.
    private func scheduleSmoothReveal(target: String, generation: UInt64) {
        latestWindowText = target
        pacerTask?.cancel()

        let currentChars = Array(liveRevealedText)
        let targetChars = Array(target)

        // Preserve stable prefix so already-settled characters never flicker or re-animate.
        var common = 0
        let limit = min(currentChars.count, targetChars.count)
        while common < limit && currentChars[common] == targetChars[common] {
            common += 1
        }

        // If the engine revised an earlier word, snap the settled portion cleanly and pace only the new tail.
        var shownCount = common
        if shownCount < currentChars.count {
            let prefixStr = String(targetChars.prefix(shownCount))
            liveRevealedText = prefixStr
            onTextUpdate?(basePrefix + prefixStr)
        }

        if shownCount >= targetChars.count {
            let finalStr = String(targetChars)
            if liveRevealedText != finalStr {
                liveRevealedText = finalStr
                onTextUpdate?(basePrefix + finalStr)
            }
            return
        }

        pacerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isRecording, self.startGeneration == generation else { break }
                let latestChars = Array(self.latestWindowText)
                if shownCount >= latestChars.count { break }

                shownCount += 1
                let nextText = String(latestChars.prefix(shownCount))
                self.liveRevealedText = nextText
                self.onTextUpdate?(self.basePrefix + nextText)

                let backlog = latestChars.count - shownCount
                if backlog <= 0 { break }
                let delayMs: Int = backlog > 12 ? 16 : (backlog > 5 ? 26 : 38)
                try? await Task.sleep(for: .milliseconds(delayMs))
            }
        }
    }

    // MARK: - Permissions

    private func ensurePermissions(needsAppleSpeech: Bool) async -> Bool {
        if needsAppleSpeech {
            let speechStatus = SFSpeechRecognizer.authorizationStatus()
            if speechStatus == .notDetermined {
                let granted = await Self.requestSpeechAuthorization()
                if !granted {
                    errorMessage = String(localized: "Speech recognition permission is required for voice input.")
                    MacToastCenter.shared.show(String(localized: "请在系统设置中允许语音识别权限"), systemImage: "mic.slash.fill", tint: Theme.attention)
                    return false
                }
            } else if speechStatus != .authorized {
                errorMessage = String(localized: "Speech recognition is turned off in System Settings.")
                MacToastCenter.shared.show(String(localized: "语音识别未授权，请在系统设置开启"), systemImage: "mic.slash.fill", tint: Theme.attention)
                return false
            }
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            let ok = await AVCaptureDevice.requestAccess(for: .audio)
            if !ok {
                errorMessage = String(localized: "Microphone access is required for voice input.")
                MacToastCenter.shared.show(String(localized: "请允许 Leash 使用麦克风"), systemImage: "mic.slash.fill", tint: Theme.attention)
            }
            return ok
        default:
            errorMessage = String(localized: "Microphone access is turned off in System Settings.")
            MacToastCenter.shared.show(String(localized: "麦克风未授权，请在系统设置开启"), systemImage: "mic.slash.fill", tint: Theme.attention)
            return false
        }
    }

    // MARK: - Primary Engine: Local SenseVoice-Small (ONNX Int8)

    private func beginSenseVoiceSession(generation: UInt64) {
        guard Self.hasValidAudioInputDevice() else {
            errorMessage = String(localized: "No active microphone input found.")
            MacToastCenter.shared.show(String(localized: "未检测到可用麦克风，请在系统设置选择输入设备"), systemImage: "mic.slash.fill", tint: Theme.attention)
            resetTransientState()
            return
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.inputFormat(forBus: 0)
        let outFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0,
              outFormat.sampleRate > 0, outFormat.channelCount > 0 else {
            errorMessage = String(localized: "No active microphone input found.")
            MacToastCenter.shared.show(String(localized: "未检测到可用麦克风输入格式"), systemImage: "mic.slash.fill", tint: Theme.attention)
            resetTransientState()
            return
        }

        pcmAccumulator.reset()
        let accumulator = pcmAccumulator
        inputNode.removeTap(onBus: 0)
        Self.installPCMTap(on: inputNode, accumulator: accumulator) { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.startGeneration == generation else { return }
                self.audioLevel = self.audioLevel * 0.55 + level * 0.45
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            errorMessage = error.localizedDescription
            MacToastCenter.shared.show(error.localizedDescription, systemImage: "mic.slash.fill", tint: Theme.danger)
            resetTransientState()
            return
        }

        audioEngine = engine
        isRecording = true
        activeBackend = .senseVoice
        installConfigChangeObserver(engine: engine, generation: generation)

        // Progressive real-time preview: decode accumulated 16 kHz PCM every ~550ms on M4 (~90ms per pass),
        // then smoothly pace characters one-by-one into the blur-reveal ribbon and composer.
        let lang = localeChoice.senseVoiceCode
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(550))
                guard !Task.isCancelled, let self, self.isRecording, self.startGeneration == generation else { break }

                // Seamless window roll-over for utterances longer than 24 seconds.
                if self.pcmAccumulator.currentDurationSeconds() >= 24.0 && !self.decodeInFlight {
                    let committed = self.latestWindowText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !committed.isEmpty {
                        self.basePrefix += committed
                        self.activeBasePrefix = self.basePrefix
                        self.latestWindowText = ""
                        self.liveRevealedText = ""
                    }
                    _ = self.pcmAccumulator.drainFinalSpeech()
                    continue
                }

                guard !self.decodeInFlight,
                      let snapshot = self.pcmAccumulator.snapshotIfNewAudio(minNewVoicedSamples: 3200) else {
                    continue
                }
                self.decodeInFlight = true
                SenseVoiceEngine.shared.transcribe(samples: snapshot, language: lang) { [weak self] text in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.decodeInFlight = false
                        guard self.isRecording, self.startGeneration == generation else { return }
                        if let text, !text.isEmpty {
                            self.scheduleSmoothReveal(target: text, generation: generation)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Cloud Engine: Google AI Studio (Gemini Transcribe Live 1)

    private func beginGeminiLiveSession(generation: UInt64) {
        guard Self.hasValidAudioInputDevice() else {
            errorMessage = String(localized: "No active microphone input found.")
            MacToastCenter.shared.show(String(localized: "未检测到可用麦克风，请在系统设置选择输入设备"), systemImage: "mic.slash.fill", tint: Theme.attention)
            resetTransientState()
            return
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.inputFormat(forBus: 0)
        let outFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0,
              outFormat.sampleRate > 0, outFormat.channelCount > 0 else {
            errorMessage = String(localized: "No active microphone input found.")
            MacToastCenter.shared.show(String(localized: "未检测到可用麦克风输入格式"), systemImage: "mic.slash.fill", tint: Theme.attention)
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
        client.onTranscript = { [weak self] text in
            guard let self, self.isRecording, self.startGeneration == generation else { return }
            if !text.isEmpty {
                self.scheduleSmoothReveal(target: text, generation: generation)
            }
        }
        client.onError = { [weak self] message in
            guard let self, self.startGeneration == generation else { return }
            // Preserve whatever text has already been transcribed before surfacing the error.
            if !self.latestWindowText.isEmpty {
                self.onTextUpdate?(self.basePrefix + self.latestWindowText)
            }
            self.errorMessage = message
            MacToastCenter.shared.show(message, systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
            self.stop(skipFinalDecode: true)
        }

        let config = GeminiLiveTranscribeClient.Config(
            apiKey: geminiApiKey,
            languageCodes: localeChoice.geminiLanguageCodes,
            mode: geminiMode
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
                    self.audioLevel = self.audioLevel * 0.55 + level * 0.45
                }
            }
        )

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            errorMessage = error.localizedDescription
            MacToastCenter.shared.show(error.localizedDescription, systemImage: "mic.slash.fill", tint: Theme.danger)
            resetTransientState()
            return
        }

        audioEngine = engine
        geminiClient = client
        isRecording = true
        isConnecting = true
        activeBackend = .aiStudio
        installConfigChangeObserver(engine: engine, generation: generation)
        client.connect(config: config)
    }

    // MARK: - Fallback Engine: Apple SFSpeechRecognizer

    private func beginAppleSpeechSession(generation: UInt64) {
        guard Self.hasValidAudioInputDevice() else {
            errorMessage = String(localized: "No active microphone input found.")
            MacToastCenter.shared.show(String(localized: "未检测到可用麦克风，请在系统设置选择输入设备"), systemImage: "mic.slash.fill", tint: Theme.attention)
            resetTransientState()
            return
        }

        let locale = Locale(identifier: localeChoice.appleLocaleID)
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            errorMessage = String(localized: "Speech recognizer is temporarily unavailable.")
            MacToastCenter.shared.show(String(localized: "语音识别服务暂不可用"), systemImage: "exclamationmark.triangle.fill", tint: Theme.attention)
            resetTransientState()
            return
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let hwFormat = inputNode.inputFormat(forBus: 0)
        let outFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0,
              outFormat.sampleRate > 0, outFormat.channelCount > 0 else {
            errorMessage = String(localized: "No active microphone input found.")
            MacToastCenter.shared.show(String(localized: "未检测到可用麦克风输入格式"), systemImage: "mic.slash.fill", tint: Theme.attention)
            resetTransientState()
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation

        inputNode.removeTap(onBus: 0)
        Self.installAppleSpeechTap(on: inputNode, request: request) { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.startGeneration == generation else { return }
                self.audioLevel = self.audioLevel * 0.55 + level * 0.45
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            errorMessage = error.localizedDescription
            MacToastCenter.shared.show(error.localizedDescription, systemImage: "mic.slash.fill", tint: Theme.danger)
            resetTransientState()
            return
        }

        audioEngine = engine
        recognitionRequest = request
        isRecording = true
        activeBackend = .appleSpeech
        installConfigChangeObserver(engine: engine, generation: generation)

        recognitionTask = Self.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, hasError in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.startGeneration == generation else { return }
                if let text {
                    self.scheduleSmoothReveal(target: text, generation: generation)
                    if isFinal { self.stop(skipFinalDecode: true) }
                } else if hasError {
                    self.stop(skipFinalDecode: true)
                }
            }
        }
    }

    private func installConfigChangeObserver(engine: AVAudioEngine, generation: UInt64) {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, self.startGeneration == generation else { return }
                self.stop()
                MacToastCenter.shared.show(String(localized: "音频设备已切换，语音输入已停止"), systemImage: "mic.slash.fill", tint: Theme.attention)
            }
        }
    }

    // MARK: - Nonisolated CoreAudio / Speech Helpers

    nonisolated private static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    nonisolated private static func installPCMTap(
        on inputNode: AVAudioInputNode,
        accumulator: PCMBufferAccumulator,
        onLevel: @escaping @Sendable (CGFloat) -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            accumulator.append(buffer: buffer)
            onLevel(computeRMS(buffer))
        }
    }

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

    nonisolated private static func installAppleSpeechTap(
        on inputNode: AVAudioInputNode,
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (CGFloat) -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            request.append(buffer)
            onLevel(computeRMS(buffer))
        }
    }

    nonisolated private static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onEvent: @escaping @Sendable (String?, Bool, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result {
                onEvent(result.bestTranscription.formattedString, result.isFinal, false)
            } else if error != nil {
                onEvent(nil, false, true)
            }
        }
    }

    /// Verifies that CoreAudio has a real default input device with at least 1 active input channel.
    nonisolated private static func hasValidAudioInputDevice() -> Bool {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var propSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &propSize,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return false }

        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &streamAddr, 0, nil, &streamSize) == noErr,
              streamSize > 0 else {
            return false
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(streamSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &streamAddr, 0, nil, &streamSize, raw) == noErr else {
            return false
        }
        let listPtr = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        let totalChannels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard totalChannels > 0 else { return false }

        return AVCaptureDevice.default(for: .audio) != nil
    }

    nonisolated private static func computeRMS(_ buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let data = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<count {
            let s = data[i]
            sum += s * s
        }
        let rms = sqrt(sum / Float(count))
        let normalized = min(max(CGFloat(rms) * 8.5, 0.08), 1.0)
        return normalized
    }
}

/// Compact sound-reactive waveform bars + language pill shown inside any composer bar while recording.
struct MacVoiceButton: View {
    let ownerID: String
    @Binding var draft: String
    var enabled: Bool = true
    var onFocus: () -> Void = {}

    private var voice: MacVoiceInput { .shared }
    private var activeHere: Bool { voice.isRecording(for: ownerID) }

    var body: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 4) {
                if activeHere && !voice.isFinalizing {
                    Button {
                        voice.switchLocale(currentDraft: draft) { updated in draft = updated }
                    } label: {
                        Text(verbatim: voice.localeChoice.shortLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.danger)
                            .padding(.horizontal, 7)
                            .frame(minWidth: 26, minHeight: 26)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(Theme.danger.opacity(0.16)).interactive(), in: .capsule)
                    .help(Text("切换语音识别语言（自动中英混说 / 中文 / English）"))
                    .transition(Motion.pop)
                }

                Button {
                    onFocus()
                    voice.toggle(ownerID: ownerID, currentDraft: draft) { updated in
                        draft = updated
                    }
                } label: {
                    HStack(spacing: 5) {
                        if activeHere {
                            if voice.isFinalizing {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                MacVoiceMeter(level: voice.audioLevel)
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 9, weight: .bold))
                            }
                        } else {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                    }
                    .foregroundStyle(activeHere ? .white : Theme.textSecondary)
                    .padding(.horizontal, activeHere ? 10 : 0)
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .modifier(VoiceGlassStyle(recording: activeHere))
                .disabled((!enabled && !activeHere) || voice.isFinalizing)
                .help(Text(activeHere ? "停止语音输入 (⌘⇧M)" : voice.activeEngineTooltip))
            }
        }
        .animation(Motion.quick, value: activeHere)
        .animation(Motion.quick, value: voice.isFinalizing)
    }
}

private struct VoiceGlassStyle: ViewModifier {
    let recording: Bool
    func body(content: Content) -> some View {
        if recording {
            content.glassEffect(.regular.tint(Theme.danger.opacity(0.85)).interactive(), in: .capsule)
        } else {
            content.macHover(cornerRadius: 7)
        }
    }
}

/// Real microphone-reactive 4-bar waveform (moves strictly with real voice amplitude — zero fake idle motion).
private struct MacVoiceMeter: View {
    let level: CGFloat
    private let weights: [CGFloat] = [0.55, 1.0, 0.78, 0.45]

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(weights.enumerated()), id: \.offset) { _, w in
                Capsule()
                    .fill(.white)
                    .frame(width: 2, height: max(3, min(13, 3 + level * 11 * w)))
            }
        }
        .frame(height: 13)
        .animation(.interactiveSpring(response: 0.14, dampingFraction: 0.72), value: level)
    }
}

// MARK: - Unified In-Place Blur-to-Sharp Composer Dictation Surface

/// Renders directly inside the composer text area while recording (zero duplicate boxes):
/// already-typed prefix sits calmly in place while newly spoken characters emerge one-by-one from
/// soft optical blur + micro-rise + agent-tinted shimmer into crisp composer text.
struct MacVoiceInPlaceField: View {
    let ownerID: String
    var font: Font = Theme.MacFont.composer
    var tint: Color = Theme.accent
    var onTapToEdit: () -> Void = {}

    private var voice: MacVoiceInput { .shared }

    private struct TokenItem: Identifiable {
        let id: String
        let text: String
    }

    private var spokenTokens: [TokenItem] {
        Array(voice.liveRevealedText).enumerated().map { idx, ch in
            TokenItem(id: "\(idx)-\(ch)", text: String(ch))
        }
    }

    var body: some View {
        let prefix = voice.activeBasePrefix
        let tokens = spokenTokens

        Group {
            if prefix.isEmpty && tokens.isEmpty {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Theme.danger)
                        .frame(width: 7, height: 7)
                        .scaleEffect(0.85 + voice.audioLevel * 0.45)
                        .shadow(color: Theme.danger.opacity(0.55), radius: 4)
                        .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.72), value: voice.audioLevel)
                    Text(voice.isFinalizing ? "正在整理标点…" : (voice.isConnecting ? "正在连接 AI Studio…" : "正在聆听，请说话…"))
                        .font(font)
                        .foregroundStyle(Theme.textTertiary)
                }
            } else {
                MacVoiceWrapLayout(lineSpacing: 4) {
                    if !prefix.isEmpty {
                        ForEach(Array(prefix.enumerated()), id: \.offset) { _, ch in
                            Text(verbatim: String(ch))
                                .font(font)
                                .foregroundStyle(Theme.textPrimary)
                        }
                    }
                    ForEach(tokens) { token in
                        MacBlurRevealChar(text: token.text, font: font, tint: tint)
                    }
                    // Soft sound-reactive live caret at the insertion tip
                    Capsule()
                        .fill(voice.isFinalizing ? tint : Theme.danger)
                        .frame(width: 2, height: 16)
                        .opacity(0.55 + voice.audioLevel * 0.45)
                        .padding(.leading, 2)
                        .padding(.top, 2)
                        .animation(.interactiveSpring(response: 0.16, dampingFraction: 0.72), value: voice.audioLevel)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            voice.stop()
            onTapToEdit()
        }
    }
}

private struct MacBlurRevealChar: View {
    let text: String
    let font: Font
    let tint: Color

    @State private var revealed = false

    var body: some View {
        Text(verbatim: text)
            .font(font)
            .foregroundStyle(revealed ? Theme.textPrimary : tint)
            .blur(radius: revealed ? 0 : 5.5)
            .opacity(revealed ? 1 : 0)
            .scaleEffect(revealed ? 1 : 0.92)
            .offset(y: revealed ? 0 : 3.5)
            .onAppear {
                withAnimation(.spring(response: 0.40, dampingFraction: 0.84)) {
                    revealed = true
                }
            }
    }
}

/// Lightweight wrapping inline flow layout for per-character blur-reveal animation (zero inter-char gap).
private struct MacVoiceWrapLayout: Layout {
    var lineSpacing: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 520
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineH: CGFloat = 0
        var usedW: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW {
                y += lineH + lineSpacing
                x = 0
                lineH = 0
            }
            x += sz.width
            lineH = max(lineH, sz.height)
            usedW = max(usedW, x)
        }
        return CGSize(width: usedW, height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineH: CGFloat = 0

        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX {
                y += lineH + lineSpacing
                x = bounds.minX
                lineH = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width
            lineH = max(lineH, sz.height)
        }
    }
}
