import Foundation

extension GeminiLiveTranscribeClient {
    // MARK: - Protocol Encoding

    static func makeEndpointURL(apiKey: String) -> URL? {
        guard var comps = URLComponents(string: endpointURLString) else { return nil }
        comps.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        return comps.url
    }

    func sendSetupMessage(config: Config, task: URLSessionWebSocketTask) {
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

    func sendRealtimeAudio(_ pcm16Data: Data) {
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

    func sendJSON(_ object: [String: Any], on explicitTask: URLSessionWebSocketTask? = nil) {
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

    func receiveLoop(task: URLSessionWebSocketTask) {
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

    func handleMessage(_ message: URLSessionWebSocketTask.Message) {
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

    func handleTransportError(_ error: Error, task: URLSessionWebSocketTask) {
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

    func failAndClose(_ message: String) {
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
