@preconcurrency import AVFoundation
import CoreAudio
import Foundation
@preconcurrency import Speech
import SwiftUI

extension MacVoiceInput {
    // MARK: - Permissions

    func ensurePermissions(needsAppleSpeech: Bool) async -> Bool {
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

    // MARK: - Async Audio Capture Startup (Non-Blocking for Continuity / Bluetooth Mics)

    func launchAudioCapture(
        generation: UInt64,
        installTap: @escaping @Sendable (AVAudioInputNode) -> Void,
        onReady: @escaping @MainActor () -> Void
    ) {
        isPreparingMicrophone = true
        isSlowMicrophoneHandshake = false

        micConnectWatchdogTask?.cancel()
        micConnectWatchdogTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, let self,
                  self.startGeneration == generation,
                  self.isPreparingMicrophone else { return }
            self.isSlowMicrophoneHandshake = true

            try? await Task.sleep(for: .seconds(12.5))
            guard !Task.isCancelled,
                  self.startGeneration == generation,
                  self.isPreparingMicrophone else { return }
            let deviceName = self.connectingDeviceName
            self.stop(skipFinalDecode: true)
            let msg: String
            if let deviceName, !deviceName.isEmpty {
                msg = "连接「\(deviceName)」超时，请确认设备已解锁并在附近"
            } else {
                msg = "连接麦克风超时，请检查音频输入设备"
            }
            self.errorMessage = msg
            MacToastCenter.shared.show(msg, systemImage: "mic.slash.fill", tint: Theme.attention)
        }

        audioWorker.startCapture(
            generation: generation,
            installTap: installTap,
            onDeviceIdentified: { [weak self] deviceName in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.startGeneration == generation,
                          self.isPreparingMicrophone else { return }
                    self.connectingDeviceName = deviceName
                }
            },
            onConfigChanged: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isRecording, self.startGeneration == generation else { return }
                    self.stop()
                    MacToastCenter.shared.show(String(localized: "音频设备已切换，语音输入已停止"), systemImage: "mic.slash.fill", tint: Theme.attention)
                }
            },
            completion: { [weak self] result in
                Task { @MainActor [weak self] in
                    guard let self, self.startGeneration == generation else { return }
                    self.micConnectWatchdogTask?.cancel()
                    self.micConnectWatchdogTask = nil
                    self.isPreparingMicrophone = false
                    self.isSlowMicrophoneHandshake = false
                    self.connectingDeviceName = nil

                    switch result {
                    case .success:
                        onReady()
                    case .failure(let error):
                        self.handleAudioStartError(error)
                    }
                }
            }
        )
    }

    func handleAudioStartError(_ error: AudioCaptureStartError) {
        switch error {
        case .noInputDevice:
            errorMessage = String(localized: "No active microphone input found.")
            MacToastCenter.shared.show(String(localized: "未检测到可用麦克风，请在系统设置选择输入设备"), systemImage: "mic.slash.fill", tint: Theme.attention)
        case .invalidInputFormat(let deviceName):
            errorMessage = String(localized: "No active microphone input found.")
            let toast = if let deviceName, !deviceName.isEmpty {
                "未能连接「\(deviceName)」，请检查设备连接后重试"
            } else {
                String(localized: "未检测到可用麦克风输入格式")
            }
            MacToastCenter.shared.show(toast, systemImage: "mic.slash.fill", tint: Theme.attention)
        case .engineStartFailed(let deviceName, let message):
            errorMessage = message
            let toast = if let deviceName, !deviceName.isEmpty {
                "无法启动「\(deviceName)」：\(message)"
            } else {
                message
            }
            MacToastCenter.shared.show(toast, systemImage: "mic.slash.fill", tint: Theme.danger)
        }
        resetTransientState()
    }

    // MARK: - Primary Engine: Local SenseVoice-Small (ONNX Int8)

    func beginSenseVoiceSession(generation: UInt64) {
        pcmAccumulator.reset()
        let accumulator = pcmAccumulator
        let lang = localeChoice.senseVoiceCode

        launchAudioCapture(
            generation: generation,
            installTap: { [weak self] inputNode in
                Self.installPCMTap(on: inputNode, accumulator: accumulator) { [weak self] level in
                    Task { @MainActor [weak self] in
                        guard let self, self.isRecording, self.startGeneration == generation else { return }
                        self.audioLevel = self.audioLevel * 0.55 + level * 0.45
                    }
                }
            },
            onReady: { [weak self] in
                guard let self, self.startGeneration == generation else { return }
                self.isRecording = true
                self.activeBackend = .senseVoice

                // Progressive real-time preview: decode accumulated 16 kHz PCM every ~550ms on M4 (~90ms per pass),
                // then smoothly pace characters one-by-one into the blur-reveal ribbon and composer.
                self.pollTask = Task { [weak self] in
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
        )
    }

    // MARK: - Cloud Engine: Google AI Studio (Gemini Transcribe Live 1)

    func beginGeminiLiveSession(generation: UInt64) {
        pcm16Converter.reset()
        let converter = pcm16Converter
        let config = GeminiLiveTranscribeClient.Config(
            apiKey: geminiApiKey,
            languageCodes: localeChoice.geminiLanguageCodes,
            mode: geminiMode,
            customVocabulary: geminiCustomVocabulary
        )

        launchAudioCapture(
            generation: generation,
            installTap: { [weak self] inputNode in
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
            },
            onReady: { [weak self] in
                guard let self, self.startGeneration == generation else { return }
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
                    // Preserve whatever text has already been transcribed before surfacing the error.
                    let preserved = self.currentVisibleSpokenText
                    if !preserved.isEmpty {
                        self.onTextUpdate?(self.basePrefix + preserved)
                    }
                    self.errorMessage = message
                    MacToastCenter.shared.show(message, systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
                    self.stop(skipFinalDecode: true)
                }

                self.geminiClient = client
                self.isRecording = true
                self.isConnecting = true
                self.activeBackend = .aiStudio
                client.connect(config: config)
            }
        )
    }

    // MARK: - Fallback Engine: Apple SFSpeechRecognizer

    func beginAppleSpeechSession(generation: UInt64) {
        let locale = Locale(identifier: localeChoice.appleLocaleID)
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            errorMessage = String(localized: "Speech recognizer is temporarily unavailable.")
            MacToastCenter.shared.show(String(localized: "语音识别服务暂不可用"), systemImage: "exclamationmark.triangle.fill", tint: Theme.attention)
            resetTransientState()
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation

        launchAudioCapture(
            generation: generation,
            installTap: { [weak self] inputNode in
                Self.installAppleSpeechTap(on: inputNode, request: request) { [weak self] level in
                    Task { @MainActor [weak self] in
                        guard let self, self.isRecording, self.startGeneration == generation else { return }
                        self.audioLevel = self.audioLevel * 0.55 + level * 0.45
                    }
                }
            },
            onReady: { [weak self] in
                guard let self, self.startGeneration == generation else { return }
                self.recognitionRequest = request
                self.isRecording = true
                self.activeBackend = .appleSpeech
                self.recognitionTask = Self.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] text, isFinal, hasError in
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
        )
    }

    // MARK: - Nonisolated CoreAudio / Speech Helpers

    nonisolated static func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    nonisolated static func installPCMTap(
        on inputNode: AVAudioInputNode,
        accumulator: PCMBufferAccumulator,
        onLevel: @escaping @Sendable (CGFloat) -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            accumulator.append(buffer: buffer)
            onLevel(computeRMS(buffer))
        }
    }

    nonisolated static func installPCM16StreamTap(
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

    nonisolated static func installAppleSpeechTap(
        on inputNode: AVAudioInputNode,
        request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (CGFloat) -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            request.append(buffer)
            onLevel(computeRMS(buffer))
        }
    }

    nonisolated static func startRecognitionTask(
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

    nonisolated static func computeRMS(_ buffer: AVAudioPCMBuffer) -> CGFloat {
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
