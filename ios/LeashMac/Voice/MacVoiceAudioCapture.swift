@preconcurrency import AVFoundation
import CoreAudio
import Foundation

// MARK: - Lock-Protected 16 kHz Mono PCM Buffer with Adaptive Speech Gate (VAD)

final class PCMBufferAccumulator: @unchecked Sendable {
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

// MARK: - Background CoreAudio / AVAudioEngine Lifecycle Worker

struct AudioInputDeviceInfo: Sendable {
    let deviceID: AudioDeviceID
    let name: String?
}

enum AudioCaptureStartError: Error, Sendable {
    case noInputDevice
    case invalidInputFormat(deviceName: String?)
    case engineStartFailed(deviceName: String?, message: String)
}

/// Owns all CoreAudio HAL queries and `AVAudioEngine` creation/prepare/start/stop/deallocation
/// on a dedicated serial background queue so slow Continuity Microphone (iPhone) or Bluetooth
/// handshakes never block `@MainActor`.
final class AudioEngineWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.leash.mac.audio-lifecycle", qos: .userInitiated)
    private let lock = NSLock()
    private var activeGeneration: UInt64 = 0

    // Accessed exclusively on `queue`.
    private var currentEngine: AVAudioEngine?
    private var currentEngineGeneration: UInt64 = 0
    private var configObserver: NSObjectProtocol?

    func activate(generation: UInt64) {
        lock.lock()
        activeGeneration = generation
        lock.unlock()
    }

    func cancel(newGeneration: UInt64) {
        lock.lock()
        activeGeneration = newGeneration
        lock.unlock()

        queue.async { [self] in
            self.teardownEngineOnQueue(ifGenerationLessThan: newGeneration)
        }
    }

    private func isCurrentGeneration(_ generation: UInt64) -> Bool {
        lock.lock()
        let current = activeGeneration
        lock.unlock()
        return current == generation
    }

    func startCapture(
        generation: UInt64,
        installTap: @escaping @Sendable (AVAudioInputNode) -> Void,
        onDeviceIdentified: @escaping @Sendable (String?) -> Void,
        onConfigChanged: @escaping @Sendable () -> Void,
        completion: @escaping @Sendable (Result<Void, AudioCaptureStartError>) -> Void
    ) {
        queue.async { [self] in
            guard self.isCurrentGeneration(generation) else { return }

            self.teardownEngineOnQueue(ifGenerationLessThan: generation)
            guard self.isCurrentGeneration(generation) else { return }

            guard let deviceInfo = Self.inspectDefaultAudioInputDevice() else {
                guard self.isCurrentGeneration(generation) else { return }
                completion(.failure(.noInputDevice))
                return
            }

            if let name = deviceInfo.name {
                onDeviceIdentified(name)
            }
            guard self.isCurrentGeneration(generation) else { return }

            var engine = AVAudioEngine()
            var inputNode = engine.inputNode
            var hwFormat = inputNode.inputFormat(forBus: 0)
            var outFormat = inputNode.outputFormat(forBus: 0)

            // Continuity / Bluetooth microphones occasionally report 0 Hz briefly while waking.
            if hwFormat.sampleRate <= 0 || hwFormat.channelCount == 0 ||
               outFormat.sampleRate <= 0 || outFormat.channelCount == 0 {
                Thread.sleep(forTimeInterval: 0.35)
                guard self.isCurrentGeneration(generation) else { return }
                engine = AVAudioEngine()
                inputNode = engine.inputNode
                hwFormat = inputNode.inputFormat(forBus: 0)
                outFormat = inputNode.outputFormat(forBus: 0)
            }

            guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0,
                  outFormat.sampleRate > 0, outFormat.channelCount > 0 else {
                guard self.isCurrentGeneration(generation) else { return }
                completion(.failure(.invalidInputFormat(deviceName: deviceInfo.name)))
                return
            }

            inputNode.removeTap(onBus: 0)
            installTap(inputNode)

            do {
                engine.prepare()
                guard self.isCurrentGeneration(generation) else {
                    inputNode.removeTap(onBus: 0)
                    engine.stop()
                    return
                }
                try engine.start()
            } catch {
                inputNode.removeTap(onBus: 0)
                engine.stop()
                guard self.isCurrentGeneration(generation) else { return }
                completion(.failure(.engineStartFailed(deviceName: deviceInfo.name, message: error.localizedDescription)))
                return
            }

            // User may have cancelled or timed out while Continuity / HAL handshake blocked in `engine.start()`.
            guard self.isCurrentGeneration(generation) else {
                inputNode.removeTap(onBus: 0)
                engine.stop()
                return
            }

            self.currentEngine = engine
            self.currentEngineGeneration = generation
            self.configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: nil
            ) { [weak self] _ in
                guard let self, self.isCurrentGeneration(generation) else { return }
                onConfigChanged()
            }

            completion(.success(()))
        }
    }

    private func teardownEngineOnQueue(ifGenerationLessThan minGeneration: UInt64) {
        guard let engine = currentEngine, currentEngineGeneration < minGeneration else { return }
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
            configObserver = nil
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        currentEngine = nil
        currentEngineGeneration = 0
    }

    /// Queries CoreAudio for the default input device, verifies it has >= 1 input channel,
    /// and reads its human-readable device name. Must be called off the main thread.
    private static func inspectDefaultAudioInputDevice() -> AudioInputDeviceInfo? {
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
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }

        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &streamAddr, 0, nil, &streamSize) == noErr,
              streamSize > 0 else {
            return nil
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(streamSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &streamAddr, 0, nil, &streamSize, raw) == noErr else {
            return nil
        }
        let listPtr = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
        let totalChannels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard totalChannels > 0 else { return nil }

        return AudioInputDeviceInfo(deviceID: deviceID, name: copyAudioDeviceName(deviceID))
    }

    private static func copyAudioDeviceName(_ deviceID: AudioDeviceID) -> String? {
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var nameRef: Unmanaged<CFString>?
        var propSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(
            deviceID,
            &nameAddr,
            0,
            nil,
            &propSize,
            &nameRef
        )
        guard status == noErr, let cfStr = nameRef?.takeRetainedValue() else {
            return nil
        }
        let trimmed = (cfStr as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
