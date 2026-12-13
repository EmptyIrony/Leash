@preconcurrency import AVFoundation
import Foundation

enum GeminiTranscriptionMode: String, CaseIterable, Identifiable, Sendable {
    case smart = "SMART"
    case verbatim = "VERBATIM"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .smart: "智能整理 (SMART)"
        case .verbatim: "逐字转写 (VERBATIM)"
        }
    }

    var description: String {
        switch self {
        case .smart: "自动去口水词、修正口误并整理标点"
        case .verbatim: "逐字保留原话、语气词与停顿"
        }
    }
}

/// Converts arbitrary hardware `AVAudioPCMBuffer` frames into 16 kHz, 16-bit signed
/// little-endian mono PCM chunks (~100 ms / 3200 bytes each) suitable for Gemini Live API.
final class PCM16StreamConverter: @unchecked Sendable {
    private let lock = NSLock()
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16000,
        channels: 1,
        interleaved: true
    )!
    private var converter: AVAudioConverter?
    private var converterInputKey: String?
    private var pendingBytes = Data()

    /// 100 ms of 16 kHz mono Int16 PCM = 1600 samples * 2 bytes = 3200 bytes.
    private let chunkByteThreshold = 3200

    func reset() {
        lock.lock()
        converter = nil
        converterInputKey = nil
        pendingBytes.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    /// Appends hardware audio frames and returns any ready >= 100 ms PCM16 chunks.
    func append(buffer: AVAudioPCMBuffer) -> [Data] {
        let srcFmt = buffer.format
        guard buffer.frameLength > 0, srcFmt.sampleRate > 0 else { return [] }

        let key = "\(srcFmt.sampleRate)-\(srcFmt.channelCount)-\(srcFmt.commonFormat.rawValue)-\(srcFmt.isInterleaved)"
        var produced = Data()

        if srcFmt.sampleRate == 16000,
           srcFmt.channelCount == 1,
           srcFmt.commonFormat == .pcmFormatInt16,
           let ptr = buffer.int16ChannelData?[0] {
            produced = Data(bytes: ptr, count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
        } else {
            lock.lock()
            if converter == nil || converterInputKey != key {
                converter = AVAudioConverter(from: srcFmt, to: targetFormat)
                converterInputKey = key
            }
            let conv = converter
            lock.unlock()

            guard let conv else { return [] }
            let ratio = 16000.0 / srcFmt.sampleRate
            let outFrames = AVAudioFrameCount(max(64, ceil(Double(buffer.frameLength) * ratio) + 32))
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else { return [] }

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

            if err == nil, outBuf.frameLength > 0, let ptr = outBuf.int16ChannelData?[0] {
                produced = Data(bytes: ptr, count: Int(outBuf.frameLength) * MemoryLayout<Int16>.size)
            }
        }

        guard !produced.isEmpty else { return [] }

        lock.lock()
        defer { lock.unlock() }
        pendingBytes.append(produced)
        var chunks: [Data] = []
        while pendingBytes.count >= chunkByteThreshold {
            chunks.append(Data(pendingBytes.prefix(chunkByteThreshold)))
            pendingBytes.removeFirst(chunkByteThreshold)
        }
        return chunks
    }

    /// Flushes any remaining tail audio (< 100 ms) when stopping capture.
    func drainRemainder() -> Data {
        lock.lock()
        defer { lock.unlock() }
        let out = pendingBytes
        pendingBytes.removeAll(keepingCapacity: true)
        return out
    }
}
