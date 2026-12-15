import Foundation

/// Phase of a currently running turn, used to keep live HUD honest during tool calls vs active token streaming.
enum LiveTelemetryPhase: Equatable {
    case thinking
    case streaming
    case tools
}

/// Exact mid-turn token/cost counters captured from ACP `usage_update` notifications before a turn finishes.
struct LiveTurnUsage: Equatable {
    var inputTokens: Int = 0
    var cachedReadTokens: Int = 0
    var cachedWriteTokens: Int = 0
    var outputTokens: Int = 0
    var thoughtTokens: Int = 0
    /// Exact incremental USD reported for this turn (e.g. Claude SDK's cumulative `cost.amount` minus baseline).
    var costUsd: Double?
    /// `liveOutputBytes` at the time this usage snapshot arrived, so subsequent streamed chunks add smoothly on top.
    var outputBytesAtUpdate: Int = 0

    var totalPromptTokens: Int { inputTokens + cachedReadTokens + cachedWriteTokens }

    var cacheHitRate: Double? {
        guard totalPromptTokens > 0 else { return nil }
        return Double(cachedReadTokens) / Double(totalPromptTokens)
    }

    var hasTokens: Bool { totalPromptTokens > 0 || outputTokens > 0 }
}

/// Self-calibrating per-model/agent EMA estimator for `UTF-8 bytes per output token`.
/// Calibrates automatically from exact ACP-reported `outputTokens` on pure text/thought turns so live
/// streaming `tok/s` adapts to each model's tokenizer and the user's code/CJK mix without touching any harness.
@MainActor
final class TelemetryCalibrator {
    static let shared = TelemetryCalibrator()

    static let defaultBytesPerToken: Double = 4.0
    private static let minBpt: Double = 2.0
    private static let maxBpt: Double = 6.5
    private static let emaWeight: Double = 0.35
    private static let storageKey = "leash.telemetry.bpt.v1"

    private let defaults: UserDefaults?
    private var table: [String: Double]

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if let saved = defaults?.dictionary(forKey: Self.storageKey) as? [String: Double] {
            self.table = saved
        } else {
            self.table = [:]
        }
    }

    func bytesPerToken(model: String?, agent: String) -> Double {
        if let key = Self.modelKey(model), let v = table[key] { return v }
        let aKey = "agent:\(agent.lowercased())"
        if let v = table[aKey] { return v }
        return Self.defaultBytesPerToken
    }

    func calibrate(model: String?, agent: String, observedBytes: Int, exactOutputTokens: Int) {
        guard observedBytes >= 140, exactOutputTokens >= 30 else { return }
        let ratio = Double(observedBytes) / Double(exactOutputTokens)
        guard (1.8...7.0).contains(ratio) else { return }

        if let mKey = Self.modelKey(model) {
            let cur = table[mKey] ?? bytesPerToken(model: nil, agent: agent)
            table[mKey] = Self.clamp(cur * (1 - Self.emaWeight) + ratio * Self.emaWeight)
        }
        let aKey = "agent:\(agent.lowercased())"
        let curAgent = table[aKey] ?? Self.defaultBytesPerToken
        table[aKey] = Self.clamp(curAgent * (1 - Self.emaWeight) + ratio * Self.emaWeight)
        defaults?.set(table, forKey: Self.storageKey)
    }

    private static func modelKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : "model:\(trimmed)"
    }

    private static func clamp(_ v: Double) -> Double {
        min(maxBpt, max(minBpt, v))
    }
}

/// Mutable, unobserved telemetry buffer for the active turn; read on a calm UI timer (`0.25s`) so high-frequency
/// streaming bursts never invalidate SwiftUI views per chunk.
final class LiveTurnTelemetry {
    struct Sample {
        let date: Date
        let bytes: Int
    }

    var totalOutputBytes: Int = 0
    var firstOutputAt: Date?
    var lastChunkAt: Date?
    var samples: [Sample] = []
    var lastBurstTps: Double?
    var peakTps: Double?
    /// True once any tool call occurs in the running turn (used to keep pure-text EMA calibration unskewed).
    var hadToolCall: Bool = false
    /// Last 6 normalized speed samples (raw tok/s) for the mini rhythm sparkline.
    var history: [Double] = Array(repeating: 0, count: 6)
    var lastHistorySampleAt: Date?
    /// Mid-turn `usage_update` metrics for the currently running turn.
    var turnUsage: LiveTurnUsage?
    /// Last known cumulative session cost from ACP `usage_update.cost.amount` (persists across turns for delta math).
    var lastSessionCostUsd: Double?
    /// Baseline cumulative session cost when the current turn started.
    var turnStartCostUsd: Double?
    /// Timestamp when the most recent live chunk burst began (used to stabilize window denominator on burst start).
    var burstStartedAt: Date?

    func resetForNewTurn() {
        totalOutputBytes = 0
        firstOutputAt = nil
        lastChunkAt = nil
        samples.removeAll(keepingCapacity: true)
        lastBurstTps = nil
        peakTps = nil
        hadToolCall = false
        history = Array(repeating: 0, count: 6)
        lastHistorySampleAt = nil
        turnUsage = nil
        turnStartCostUsd = lastSessionCostUsd
        burstStartedAt = nil
    }
}

/// Point-in-time snapshot rendered by live telemetry HUD views (Mac toolbar pill & iOS floating glass HUD).
struct LiveTelemetrySnapshot: Equatable {
    let phase: LiveTelemetryPhase
    let instantTps: Double?
    let displayTps: Double?
    let peakTps: Double?
    /// 6 normalized bar heights in `0.0...1.0` for the mini speed waveform.
    let bars: [Double]
    let outputTokens: Int
    let outputIsEstimated: Bool
    let inputTokens: Int?
    let cachedReadTokens: Int?
    let cachedWriteTokens: Int?
    let cacheHitRate: Double?
    let cacheFromSession: Bool
    let elapsedSeconds: Double
    let ttftSeconds: Double?
    let costUsd: Double?
    let costIsSessionTotal: Bool
}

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
    private static let slidingWindowSeconds: TimeInterval = 2.2
    private static let activeStreamTimeoutSeconds: TimeInterval = 1.6

    var liveBytesPerToken: Double {
        TelemetryCalibrator.shared.bytesPerToken(
            model: modelOption?.current.string ?? modelOption?.currentName,
            agent: agent
        )
    }

    func resetLiveTelemetry() {
        liveTelemetry.resetForNewTurn()
    }

    func recordLiveToolCall() {
        liveTelemetry.hadToolCall = true
    }

    /// Calibrate the live byte-to-token estimator against exact ACP-reported output tokens at turn end.
    func calibrateFromTurnStats(_ stats: TurnStats, calibrator: TelemetryCalibrator? = nil) {
        guard !liveTelemetry.hadToolCall else { return }
        guard let exactOut = stats.outputTokens, exactOut >= 30 else { return }
        (calibrator ?? .shared).calibrate(
            model: stats.model ?? modelOption?.current.string ?? modelOption?.currentName,
            agent: agent,
            observedBytes: liveTelemetry.totalOutputBytes,
            exactOutputTokens: exactOut
        )
    }

    /// Track streamed text/thought bytes in a sliding window for instantaneous tok/s estimation.
    func recordLiveChunk(_ content: JSON?, at now: Date = Date()) {
        guard let text = content?["text"]?.string, !text.isEmpty else { return }
        let bytes = text.utf8.count
        guard bytes > 0 else { return }

        if liveTelemetry.firstOutputAt == nil {
            liveTelemetry.firstOutputAt = now
        }
        if let prev = liveTelemetry.lastChunkAt {
            if now.timeIntervalSince(prev) > Self.activeStreamTimeoutSeconds {
                liveTelemetry.burstStartedAt = now
                liveTelemetry.samples.removeAll(keepingCapacity: true)
            }
        } else {
            liveTelemetry.burstStartedAt = now
        }
        liveTelemetry.lastChunkAt = now
        liveTelemetry.totalOutputBytes += bytes
        liveTelemetry.samples.append(.init(date: now, bytes: bytes))

        let cutoff = now.addingTimeInterval(-3.5)
        if liveTelemetry.samples.count > 128 {
            liveTelemetry.samples.removeAll { $0.date < cutoff }
        }
    }

    /// Capture mid-turn token & cost telemetry from ACP `usage_update` notifications.
    func recordUsageUpdate(_ u: JSON) {
        let reportedCost = u["cost"]?["amount"]?.double
        if let cost = reportedCost, cost.isFinite, cost >= 0 {
            if running {
                let base = liveTelemetry.turnStartCostUsd ?? 0
                let delta = cost >= base ? (cost - base) : cost
                var cur = liveTelemetry.turnUsage ?? LiveTurnUsage()
                cur.costUsd = delta > 0 ? delta : cur.costUsd
                liveTelemetry.turnUsage = cur
            }
            liveTelemetry.lastSessionCostUsd = cost
        }

        // Antigravity (`agy`) emits per-step `_meta.antigravity.turnUsage` during multi-step tool turns.
        guard running else { return }
        if let tu = u["_meta"]?["antigravity"]?["turnUsage"], !tu.isNull {
            let inp = tu["inputTokens"]?.int ?? 0
            let cr = tu["cachedReadTokens"]?.int ?? tu["cachedInputTokens"]?.int ?? 0
            let cw = tu["cachedWriteTokens"]?.int ?? tu["cacheWriteInputTokens"]?.int ?? 0
            let out = tu["outputTokens"]?.int ?? 0
            let thought = tu["thoughtTokens"]?.int ?? tu["reasoningOutputTokens"]?.int ?? 0
            if inp > 0 || cr > 0 || cw > 0 || out > 0 {
                var cur = liveTelemetry.turnUsage ?? LiveTurnUsage()
                cur.inputTokens = inp
                cur.cachedReadTokens = cr
                cur.cachedWriteTokens = cw
                cur.outputTokens = out
                cur.thoughtTokens = thought
                cur.outputBytesAtUpdate = liveTelemetry.totalOutputBytes
                liveTelemetry.turnUsage = cur
                if !liveTelemetry.hadToolCall && liveTelemetry.totalOutputBytes >= 140 && out >= 30 {
                    TelemetryCalibrator.shared.calibrate(
                        model: modelOption?.current.string ?? modelOption?.currentName,
                        agent: agent,
                        observedBytes: liveTelemetry.totalOutputBytes,
                        exactOutputTokens: out
                    )
                }
            }
        }
    }

    /// True if any tool call or subagent in the current running turn is actively executing.
    var hasActiveToolsOrSubagents: Bool {
        if !runningSubagents.isEmpty { return true }
        for e in entries.reversed() {
            switch e {
            case .message(let m) where m.role == .user:
                return false
            case .stats:
                return false
            case .tool(let t):
                if !t.isStepsTool && (t.status == "in_progress" || t.status == "pending" || t.status.isEmpty) {
                    return true
                }
            default:
                continue
            }
        }
        return false
    }

    /// Real-time sliding-window generation speed (tok/s) while actively receiving chunks.
    func liveTokensPerSecond(at now: Date = Date()) -> Double? {
        guard running, let last = liveTelemetry.lastChunkAt else { return nil }
        guard now.timeIntervalSince(last) <= Self.activeStreamTimeoutSeconds else { return nil }

        let cutoff = now.addingTimeInterval(-Self.slidingWindowSeconds)
        var windowBytes = 0
        var earliestInWindow: Date?
        for s in liveTelemetry.samples where s.date >= cutoff {
            windowBytes += s.bytes
            if earliestInWindow == nil { earliestInWindow = s.date }
        }
        guard windowBytes > 0, let earliest = earliestInWindow else { return nil }

        let burstAnchor = liveTelemetry.burstStartedAt ?? earliest
        let effectiveStart = max(cutoff, min(earliest, burstAnchor))
        let span = now.timeIntervalSince(effectiveStart)
        guard span >= 0.35 else { return nil }

        let tps = (Double(windowBytes) / liveBytesPerToken) / span
        let clamped = max(0.1, tps)
        liveTelemetry.lastBurstTps = clamped
        if let peak = liveTelemetry.peakTps {
            if clamped > peak { liveTelemetry.peakTps = clamped }
        } else {
            liveTelemetry.peakTps = clamped
        }
        return clamped
    }

    /// Computes a complete live telemetry snapshot for the running turn and advances the rhythm sparkline history.
    func liveTelemetrySnapshot(at now: Date = Date()) -> LiveTelemetrySnapshot {
        let instant = liveTokensPerSecond(at: now)
        let phase: LiveTelemetryPhase
        if instant != nil || (liveTelemetry.lastChunkAt.map { now.timeIntervalSince($0) <= Self.activeStreamTimeoutSeconds } ?? false) {
            phase = .streaming
        } else if hasActiveToolsOrSubagents {
            phase = .tools
        } else {
            phase = .thinking
        }

        // Advance sparkline ring at ~4 Hz so bars glide smoothly without jumping on multi-view reads.
        let shouldPushHistory = liveTelemetry.lastHistorySampleAt.map { now.timeIntervalSince($0) >= 0.22 } ?? true
        if shouldPushHistory {
            liveTelemetry.lastHistorySampleAt = now
            let nextSample = instant ?? 0
            liveTelemetry.history.removeFirst()
            liveTelemetry.history.append(nextSample)
        }

        let scalePeak = max(liveTelemetry.peakTps ?? 0, liveTelemetry.history.max() ?? 0, 25.0)
        let bars = liveTelemetry.history.map { v -> Double in
            guard v > 0 else { return 0.14 }
            return min(1.0, max(0.22, v / scalePeak))
        }

        let tu = liveTelemetry.turnUsage
        let bpt = liveBytesPerToken
        let estFromBytes = Int((Double(liveTelemetry.totalOutputBytes) / bpt).rounded())
        let outputTokens: Int
        let outputIsEstimated: Bool
        if let tu, tu.outputTokens > 0 {
            let deltaBytes = max(0, liveTelemetry.totalOutputBytes - tu.outputBytesAtUpdate)
            let deltaEst = Int((Double(deltaBytes) / bpt).rounded())
            outputTokens = tu.outputTokens + deltaEst
            outputIsEstimated = deltaEst > 0
        } else {
            outputTokens = estFromBytes
            outputIsEstimated = true
        }

        let sess = sessionTelemetry
        let cacheHitRate: Double?
        let cacheFromSession: Bool
        if let liveHit = tu?.cacheHitRate {
            cacheHitRate = liveHit
            cacheFromSession = false
        } else if let sessHit = sess?.cacheHitRate {
            cacheHitRate = sessHit
            cacheFromSession = true
        } else {
            cacheHitRate = nil
            cacheFromSession = false
        }

        let elapsed = turnStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
        let ttft: Double? = {
            guard let start = turnStartedAt, let first = liveTelemetry.firstOutputAt else { return nil }
            let d = first.timeIntervalSince(start)
            return d >= 0 ? d : nil
        }()

        let costUsd: Double?
        let costIsSessionTotal: Bool
        if let liveCost = tu?.costUsd, liveCost > 0 {
            costUsd = liveCost
            costIsSessionTotal = false
        } else if let sessCost = sess?.costUsd, sessCost > 0 {
            costUsd = sessCost
            costIsSessionTotal = true
        } else {
            costUsd = nil
            costIsSessionTotal = false
        }

        return LiveTelemetrySnapshot(
            phase: phase,
            instantTps: instant,
            displayTps: instant ?? liveTelemetry.lastBurstTps,
            peakTps: liveTelemetry.peakTps,
            bars: bars,
            outputTokens: outputTokens,
            outputIsEstimated: outputIsEstimated,
            inputTokens: tu.flatMap { $0.inputTokens > 0 ? $0.inputTokens : nil },
            cachedReadTokens: tu.flatMap { $0.cachedReadTokens > 0 ? $0.cachedReadTokens : nil },
            cachedWriteTokens: tu.flatMap { $0.cachedWriteTokens > 0 ? $0.cachedWriteTokens : nil },
            cacheHitRate: cacheHitRate,
            cacheFromSession: cacheFromSession,
            elapsedSeconds: elapsed,
            ttftSeconds: ttft,
            costUsd: costUsd,
            costIsSessionTotal: costIsSessionTotal
        )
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
