import Foundation

/// Real-time WebSocket client for Google AI Studio's `gemini-transcribe-live-1` model
/// over Gemini Live API (`v1beta` `BidiGenerateContent`).
@MainActor
final class GeminiLiveTranscribeClient: NSObject {
    static let modelID = "gemini-transcribe-live-1"
    static let endpointURLString =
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

    var state: State = .idle
    var config: Config?
    var session: URLSession?
    var webSocketTask: URLSessionWebSocketTask?
    var setupWatchdog: Task<Void, Never>?
    var finalizeWatchdog: Task<Void, Never>?

    /// Audio chunks captured before `setupComplete` arrives so opening syllables are never dropped.
    var preReadyAudioQueue: [Data] = []
    var preReadyQueuedBytes = 0
    let maxPreReadyBytes = 16000 * 2 * 6 // up to 6s of 16 kHz Int16 PCM

    var committedText = ""
    var interimText = ""
    var sentAnyAudio = false
    var lastCloseReason: String?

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

    func scheduleFinalizeWatchdog(milliseconds: Int) {
        finalizeWatchdog?.cancel()
        finalizeWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(milliseconds))
            guard !Task.isCancelled, let self, self.state == .finishing else { return }
            self.completeFinishing()
        }
    }

    func completeFinishing() {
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
