import Foundation

/// Aggregated telemetry across all completed turns in the current conversation.
struct SessionTelemetrySummary: Equatable {
    let turns: Int
    let inputTokens: Int
    let cachedReadTokens: Int
    let cachedWriteTokens: Int
    let outputTokens: Int
    let thoughtTokens: Int
    let costUsd: Double

    var totalPromptTokens: Int { inputTokens + cachedReadTokens + cachedWriteTokens }

    var cacheHitRate: Double? {
        guard totalPromptTokens > 0 else { return nil }
        return Double(cachedReadTokens) / Double(totalPromptTokens)
    }

    var totalTokens: Int { totalPromptTokens + outputTokens }
}

extension ChatStore {
    /// Track streamed characters for real-time tok/s estimation without triggering SwiftUI invalidation per chunk.
    func recordLiveChunk(_ content: JSON?) {
        guard let text = content?["text"]?.string, !text.isEmpty else { return }
        if liveFirstOutputAt == nil {
            liveFirstOutputAt = Date()
        }
        // CJK characters average ~1.5 chars/token while ASCII averages ~4 chars/token; weight UTF-8 bytes (~3.5 B/tok).
        liveOutputChars += text.utf8.count
    }

    /// Real-time estimated generation speed (tok/s) while `running` is true, or nil before output begins.
    func liveTokensPerSecond(at now: Date = Date()) -> Double? {
        guard running, let first = liveFirstOutputAt, liveOutputChars > 0 else { return nil }
        let elapsed = now.timeIntervalSince(first)
        guard elapsed >= 0.35 else { return nil }
        let estimatedTokens = Double(liveOutputChars) / 3.5
        return max(0.1, estimatedTokens / elapsed)
    }

    /// Most recent completed turn's stats in this conversation.
    var latestTurnStats: TurnStats? {
        for e in entries.reversed() {
            if case .stats(let s) = e { return s }
        }
        return nil
    }

    /// Summed token & cost telemetry across all completed turns in this conversation.
    var sessionTelemetry: SessionTelemetrySummary? {
        var turns = 0
        var inp = 0
        var cr = 0
        var cw = 0
        var out = 0
        var thought = 0
        var cost = 0.0
        for e in entries {
            guard case .stats(let s) = e else { continue }
            turns += 1
            inp += s.inputTokens ?? 0
            cr += s.cachedTokens ?? 0
            cw += s.cachedWriteTokens ?? 0
            out += s.outputTokens ?? 0
            thought += s.thoughtTokens ?? 0
            cost += s.costUsd ?? 0
        }
        guard turns > 0 else { return nil }
        return SessionTelemetrySummary(
            turns: turns,
            inputTokens: inp,
            cachedReadTokens: cr,
            cachedWriteTokens: cw,
            outputTokens: out,
            thoughtTokens: thought,
            costUsd: cost
        )
    }
}
