#if os(iOS)
@preconcurrency import AVFoundation
import Foundation
import QuartzCore
import SwiftUI

extension IOSVoiceInput {
    // MARK: - Optical Pacer & In-Place Smart Polish

    /// Commits a finalized/polished transcript in-place without erasing or re-typing the paragraph.
    func applySmartPolish(settled: String, prefix: String, onUpdate: ((String) -> Void)?) {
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

    static func computeChangedIndices(from oldText: String, to newText: String) -> Set<Int> {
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
    func scheduleSmoothReveal(target: String, generation: UInt64) {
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

    func emitCombinedDraft() {
        let full = currentVisibleSpokenText
        onTextUpdate?(basePrefix + full)
    }

    // MARK: - Permissions & Audio Session

    func ensureMicrophonePermission() async -> Bool {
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

    func activateAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers]
        )
        try session.setActive(true)
        audioSessionActive = true
    }

    func deactivateAudioSession() {
        guard audioSessionActive else { return }
        audioSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Gemini Live Session

    func beginGeminiLiveSession(generation: UInt64) {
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

    func installAudioObservers(engine: AVAudioEngine, generation: UInt64) {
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

    func removeObservers() {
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
