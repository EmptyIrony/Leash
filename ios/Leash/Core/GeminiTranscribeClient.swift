@preconcurrency import AVFoundation
import Foundation

/// Transcription formatting style supported by `gemini-transcribe-live-1`.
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

/// Real-time WebSocket client for Google AI Studio's `gemini-transcribe-live-1` model
/// over Gemini Live API (`v1beta` `BidiGenerateContent`).
@MainActor
final class GeminiLiveTranscribeClient: NSObject {
    static let modelID = "gemini-transcribe-live-1"
    private static let endpointURLString =
        "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

    struct Config: Sendable {
        let apiKey: String
        let languageCodes: [String]
        let mode: GeminiTranscriptionMode
        let customVocabulary: [String]

        init(
            apiKey: String,
            languageCodes: [String] = [],
            mode: GeminiTranscriptionMode = .smart,
            customVocabulary: [String] = []
        ) {
            self.apiKey = apiKey
            self.languageCodes = languageCodes
            self.mode = mode
            self.customVocabulary = customVocabulary
        }
    }

    enum State: Equatable {
        case idle
        case connecting
        case ready
        case finishing
        case closed
    }

    struct TranscriptUpdate: Sendable {
        let committed: String
        let interim: String
        let didFinalize: Bool

        var combined: String {
            GeminiLiveTranscribeClient.combineTranscript(committed: committed, interim: interim)
        }
    }

    var onReady: (@MainActor () -> Void)?
    /// Fired whenever interim speech or a finalized smart-polish segment arrives.
    var onTranscript: (@MainActor (TranscriptUpdate) -> Void)?
    /// Fired when finalization completes after `finishStream()`.
    var onFinalized: (@MainActor (String) -> Void)?
    var onError: (@MainActor (String) -> Void)?

    private(set) var state: State = .idle
    private var config: Config?
    private var session: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var setupWatchdog: Task<Void, Never>?
    private var finalizeWatchdog: Task<Void, Never>?

    /// Audio chunks captured before `setupComplete` arrives so opening syllables are never dropped.
    private var preReadyAudioQueue: [Data] = []
    private var preReadyQueuedBytes = 0
    private let maxPreReadyBytes = 16000 * 2 * 6 // up to 6s of 16 kHz Int16 PCM

    private var committedText = ""
    private var interimText = ""
    private var sentAnyAudio = false
    private var lastCloseReason: String?

    var currentTranscript: String {
        Self.combineTranscript(committed: committedText, interim: interimText)
    }

    func connect(config: Config) {
        disconnect()
        let trimmedKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            onError?(String(localized: "请先在设置中填写 Google AI Studio API Key"))
            return
        }
        guard let url = Self.makeEndpointURL(apiKey: trimmedKey) else {
            onError?(String(localized: "无法构造 AI Studio WebSocket 地址"))
            return
        }

        self.config = config
        state = .connecting
        committedText = ""
        interimText = ""
        sentAnyAudio = false
        lastCloseReason = nil
        preReadyAudioQueue.removeAll(keepingCapacity: true)
        preReadyQueuedBytes = 0

        let urlConfig = URLSessionConfiguration.default
        urlConfig.waitsForConnectivity = false
        urlConfig.timeoutIntervalForRequest = 30
        urlConfig.timeoutIntervalForResource = 660 // > 10 min Gemini Live session cap
        let urlSession = URLSession(configuration: urlConfig, delegate: self, delegateQueue: nil)
        session = urlSession

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let task = urlSession.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        webSocketTask = task
        task.resume()

        sendSetupMessage(config: config, task: task)
        receiveLoop(task: task)

        setupWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, self.state == .connecting else { return }
            self.failAndClose(String(localized: "连接 AI Studio 超时，请检查网络或代理设置"))
        }
    }

    /// Streams a raw 16 kHz Int16 mono PCM chunk (buffers briefly if handshake is still completing).
    func sendAudioChunk(_ pcm16Data: Data) {
        guard !pcm16Data.isEmpty else { return }
        switch state {
        case .connecting:
            if preReadyQueuedBytes + pcm16Data.count <= maxPreReadyBytes {
                preReadyAudioQueue.append(pcm16Data)
                preReadyQueuedBytes += pcm16Data.count
            }
        case .ready:
            sendRealtimeAudio(pcm16Data)
        case .idle, .finishing, .closed:
            break
        }
    }

    /// Signals `audioStreamEnd` so Gemini flushes its final transcript, then closes cleanly.
    func finishStream(trailingAudio: Data = Data()) {
        guard state == .connecting || state == .ready else {
            onFinalized?(currentTranscript)
            disconnect()
            return
        }

        if state == .connecting {
            // Never finished connecting; return whatever we have immediately.
            let text = currentTranscript
            disconnect()
            onFinalized?(text)
            return
        }

        if !trailingAudio.isEmpty {
            sendRealtimeAudio(trailingAudio)
        }

        guard sentAnyAudio else {
            let text = currentTranscript
            disconnect()
            onFinalized?(text)
            return
        }

        state = .finishing
        sendJSON(["realtimeInput": ["audioStreamEnd": true]])

        // Wait briefly for the final `inputTranscription` / `turnComplete` flush.
        scheduleFinalizeWatchdog(milliseconds: 2200)
    }

    private func scheduleFinalizeWatchdog(milliseconds: Int) {
        finalizeWatchdog?.cancel()
        finalizeWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard !Task.isCancelled, let self, self.state == .finishing else { return }
            self.completeFinishing()
        }
    }

    private func completeFinishing() {
        guard state == .finishing else { return }
        let finalText = currentTranscript
        disconnect(graceful: true)
        onFinalized?(finalText)
    }

    func disconnect(graceful: Bool = true) {
        setupWatchdog?.cancel()
        setupWatchdog = nil
        finalizeWatchdog?.cancel()
        finalizeWatchdog = nil
        preReadyAudioQueue.removeAll(keepingCapacity: false)
        preReadyQueuedBytes = 0

        if let task = webSocketTask {
            webSocketTask = nil
            task.cancel(with: .normalClosure, reason: nil)
        }
        if let s = session {
            session = nil
            if graceful {
                // Allow the RFC 6455 normal-closure handshake to flush before tearing down the session.
                s.finishTasksAndInvalidate()
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    s.invalidateAndCancel()
                }
            } else {
                s.invalidateAndCancel()
            }
        }
        state = .closed
    }

    /// Performs a lightweight handshake test (`setup` -> `setupComplete`) for Settings validation.
    static func testConnection(config: Config) async -> Result<Void, Error> {
        let trimmedKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return .failure(NSError(
                domain: "GeminiLiveTranscribe",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "请先填写 API Key")]
            ))
        }

        return await withCheckedContinuation { continuation in
            let client = GeminiLiveTranscribeClient()
            var finished = false

            let resolve: (Result<Void, Error>) -> Void = { result in
                guard !finished else { return }
                finished = true
                client.disconnect()
                continuation.resume(returning: result)
            }

            client.onReady = {
                resolve(.success(()))
            }
            client.onError = { message in
                resolve(.failure(NSError(
                    domain: "GeminiLiveTranscribe",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: message]
                )))
            }
            client.connect(config: config)
        }
    }

    // MARK: - Protocol Encoding

    private static func makeEndpointURL(apiKey: String) -> URL? {
        guard var comps = URLComponents(string: endpointURLString) else { return nil }
        comps.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        return comps.url
    }

    private func sendSetupMessage(config: Config, task: URLSessionWebSocketTask) {
        var transcriptionConfig: [String: Any] = [
            "mode": config.mode.rawValue
        ]
        if !config.languageCodes.isEmpty {
            transcriptionConfig["languageCodes"] = config.languageCodes
        }
        if !config.customVocabulary.isEmpty {
            transcriptionConfig["customVocabulary"] = Array(config.customVocabulary.prefix(1000))
        }

        let payload: [String: Any] = [
            "setup": [
                "model": "models/\(Self.modelID)",
                "generationConfig": [
                    "responseModalities": ["TEXT"]
                ],
                "inputAudioTranscription": transcriptionConfig
            ]
        ]
        sendJSON(payload, on: task)
    }

    private func sendRealtimeAudio(_ pcm16Data: Data) {
        sentAnyAudio = true
        let payload: [String: Any] = [
            "realtimeInput": [
                "audio": [
                    "mimeType": "audio/pcm;rate=16000",
                    "data": pcm16Data.base64EncodedString()
                ]
            ]
        ]
        sendJSON(payload)
    }

    private func sendJSON(_ object: [String: Any], on explicitTask: URLSessionWebSocketTask? = nil) {
        guard let task = explicitTask ?? webSocketTask else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        task.send(.string(text)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor [weak self] in
                guard let self, self.webSocketTask === task else { return }
                self.handleTransportError(error, task: task)
            }
        }
    }

    // MARK: - Protocol Decoding

    private func receiveLoop(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, self.webSocketTask === task else { return }
                switch result {
                case .success(let message):
                    self.handleMessage(message)
                    if self.state != .closed, self.webSocketTask === task {
                        self.receiveLoop(task: task)
                    }
                case .failure(let error):
                    self.handleTransportError(error, task: task)
                }
            }
        }
    }

    private func handleMessage(_ message: URLSessionWebSocketTask.Message) {
        let data: Data
        switch message {
        case .data(let d):
            data = d
        case .string(let s):
            data = Data(s.utf8)
        @unknown default:
            return
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        // Surface explicit server-side error payloads if sent over JSON.
        if let errObj = json["error"] as? [String: Any],
           let msg = errObj["message"] as? String {
            failAndClose(msg)
            return
        }

        if json["setupComplete"] != nil {
            setupWatchdog?.cancel()
            setupWatchdog = nil
            guard state == .connecting else { return }
            state = .ready
            let buffered = preReadyAudioQueue
            preReadyAudioQueue.removeAll(keepingCapacity: false)
            preReadyQueuedBytes = 0
            for chunk in buffered {
                sendRealtimeAudio(chunk)
            }
            onReady?()
            return
        }

        if json["goAway"] != nil {
            let wasFinishing = (state == .finishing)
            let finalText = currentTranscript
            disconnect()
            if wasFinishing {
                onFinalized?(finalText)
            } else {
                onError?(String(localized: "AI Studio 单次转写会话已达时长上限，已保留已转写内容"))
            }
            return
        }

        guard let serverContent = json["serverContent"] as? [String: Any] else {
            return
        }

        var didChange = false
        var receivedFinalSegment = false

        // 1. Real-time interim hypothesis while the user is actively speaking.
        //    Ignore empty interim clears when no finalized segment arrived yet so live text never flickers out.
        if let interim = serverContent["interimInputTranscription"] as? [String: Any],
           let text = interim["text"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                interimText = text
                didChange = true
            }
        }

        // 2. Finalized authoritative transcription.
        //    - SMART mode: cumulative cleaned transcript for the whole session -> replace committedText.
        //    - VERBATIM mode: per-segment finalized text -> append to committedText.
        if let finalObj = serverContent["inputTranscription"] as? [String: Any],
           let text = finalObj["text"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let mode = config?.mode ?? .smart
                switch mode {
                case .smart:
                    committedText = trimmed
                case .verbatim:
                    committedText = Self.joinSegments(committedText, trimmed)
                }
                interimText = ""
                didChange = true
                receivedFinalSegment = true
            }
        }

        // Fallback: if the model emits plain text parts in `modelTurn` without `inputTranscription`.
        if !didChange,
           let modelTurn = serverContent["modelTurn"] as? [String: Any],
           let parts = modelTurn["parts"] as? [[String: Any]] {
            let joined = parts.compactMap { $0["text"] as? String }.joined()
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                committedText = Self.joinSegments(committedText, joined)
                interimText = ""
                didChange = true
            }
        }

        if didChange {
            onTranscript?(TranscriptUpdate(
                committed: committedText,
                interim: interimText,
                didFinalize: receivedFinalSegment
            ))
        }

        let turnComplete = (serverContent["turnComplete"] as? Bool) == true
        let generationComplete = (serverContent["generationComplete"] as? Bool) == true
        if state == .finishing {
            if turnComplete || generationComplete {
                completeFinishing()
            } else if receivedFinalSegment {
                // Final transcript is already delivered to the UI; allow a brief drain window
                // for any trailing `turnComplete` / `generationComplete` frame before closing.
                scheduleFinalizeWatchdog(milliseconds: 250)
            }
        }
    }

    private func handleTransportError(_ error: Error, task: URLSessionWebSocketTask) {
        if state == .closed { return }
        if state == .finishing {
            let finalText = currentTranscript
            disconnect(graceful: false)
            onFinalized?(finalText)
            return
        }

        let closeReason = lastCloseReason ?? task.closeReason.flatMap { String(data: $0, encoding: .utf8) }
        let cleanReason = closeReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let message: String
        if !cleanReason.isEmpty {
            message = "AI Studio: \(cleanReason)"
        } else if task.closeCode != .invalid && task.closeCode != .normalClosure {
            message = "AI Studio 连接已关闭 (code \(task.closeCode.rawValue))"
        } else {
            message = "AI Studio 连接失败: \(error.localizedDescription)"
        }
        failAndClose(message)
    }

    private func failAndClose(_ message: String) {
        let wasClosed = (state == .closed)
        disconnect(graceful: false)
        if !wasClosed {
            onError?(message)
        }
    }

    // MARK: - Transcript Joining Helpers

    nonisolated static func combineTranscript(committed: String, interim: String) -> String {
        let c = committed.trimmingCharacters(in: .whitespacesAndNewlines)
        let i = interim.trimmingCharacters(in: .whitespacesAndNewlines)
        if c.isEmpty { return i }
        if i.isEmpty { return c }
        // In SMART mode, interim text may already include the committed prefix.
        if i.hasPrefix(c) { return i }
        return joinSegments(c, i)
    }

    nonisolated static func extractInterimTail(committed: String, interim: String) -> String {
        let c = committed.trimmingCharacters(in: .whitespacesAndNewlines)
        let i = interim.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else { return i }
        guard !i.isEmpty else { return "" }
        if i.hasPrefix(c) {
            return String(i.dropFirst(c.count)).trimmingCharacters(in: .whitespaces)
        }
        let cNoPunct = c.trimmingCharacters(in: .punctuationCharacters)
        if cNoPunct.count >= 4 && i.hasPrefix(cNoPunct) {
            return String(i.dropFirst(cNoPunct.count)).trimmingCharacters(in: .whitespaces)
        }
        return i
    }

    nonisolated static func joinSegments(_ lhs: String, _ rhs: String) -> String {
        let left = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty { return right }
        if right.isEmpty { return left }
        if needsSpaceBetween(left, right) {
            return left + " " + right
        }
        return left + right
    }

    nonisolated private static func needsSpaceBetween(_ left: String, _ right: String) -> Bool {
        guard let last = left.unicodeScalars.last, let first = right.unicodeScalars.first else {
            return false
        }
        let asciiWord: (Unicode.Scalar) -> Bool = {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII
        }
        let latinPunctEnd: (Unicode.Scalar) -> Bool = {
            $0 == "." || $0 == "," || $0 == "!" || $0 == "?" || $0 == ":" || $0 == ";"
        }
        if asciiWord(last) && asciiWord(first) { return true }
        if latinPunctEnd(last) && asciiWord(first) { return true }
        return false
    }
}

extension GeminiLiveTranscribeClient: URLSessionWebSocketDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let reasonText = reason.flatMap { String(data: $0, encoding: .utf8) }
        Task { @MainActor [weak self] in
            guard let self, self.webSocketTask === webSocketTask else { return }
            self.lastCloseReason = reasonText
        }
    }
}
