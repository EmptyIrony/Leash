import Foundation
import SwiftUI

enum UsagePeriod: String, CaseIterable, Identifiable, Hashable {
    case today = "today"
    case days7 = "7d"
    case days30 = "30d"
    case month = "month"
    case all = "all"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .today: return String(localized: "Today")
        case .days7: return String(localized: "7D")
        case .days30: return String(localized: "30D")
        case .month: return String(localized: "Month")
        case .all: return String(localized: "All")
        }
    }

    var comparisonCaption: String {
        switch self {
        case .today: return String(localized: "vs yesterday")
        case .days7: return String(localized: "vs prior 7d")
        case .days30: return String(localized: "vs prior 30d")
        case .month: return String(localized: "vs prior window")
        case .all: return ""
        }
    }
}

struct UsageTotals: Equatable, Hashable {
    let turns: Int
    let costUsd: Double
    let reportedCostUsd: Double
    let estimatedCostUsd: Double
    let externalCostUsd: Double
    let externalTokens: Int
    let externalTurns: Int
    let inputTokens: Int
    let cachedReadTokens: Int
    let cachedWriteTokens: Int
    let outputTokens: Int
    let thoughtTokens: Int
    let totalTokens: Int
    let unpricedModels: [String]

    init(_ j: JSON?) {
        turns = j?["turns"]?.int ?? 0
        costUsd = j?["costUsd"]?.double ?? 0
        reportedCostUsd = j?["reportedCostUsd"]?.double ?? 0
        estimatedCostUsd = j?["estimatedCostUsd"]?.double ?? 0
        externalCostUsd = j?["externalCostUsd"]?.double ?? 0
        externalTokens = j?["externalTokens"]?.int ?? 0
        externalTurns = j?["externalTurns"]?.int ?? 0
        inputTokens = j?["inputTokens"]?.int ?? 0
        cachedReadTokens = j?["cachedReadTokens"]?.int ?? 0
        cachedWriteTokens = j?["cachedWriteTokens"]?.int ?? 0
        outputTokens = j?["outputTokens"]?.int ?? 0
        thoughtTokens = j?["thoughtTokens"]?.int ?? 0
        totalTokens = j?["totalTokens"]?.int ?? 0
        unpricedModels = (j?["unpricedModels"]?.array ?? []).compactMap(\.string)
    }

    /// Share of prompt input served from prompt cache (0...1), or nil when there is no input.
    var cacheHitRate: Double? {
        let promptTotal = inputTokens + cachedReadTokens + cachedWriteTokens
        guard promptTotal > 0 else { return nil }
        return Double(cachedReadTokens) / Double(promptTotal)
    }
}

struct UsagePrevious: Equatable, Hashable {
    let costUsd: Double
    let totalTokens: Int
    let turns: Int

    init?(_ j: JSON?) {
        guard let j, !j.isNull else { return nil }
        costUsd = j["costUsd"]?.double ?? 0
        totalTokens = j["totalTokens"]?.int ?? 0
        turns = j["turns"]?.int ?? 0
    }
}

struct UsageBucket: Identifiable, Equatable, Hashable {
    let id: String
    let label: String
    let startMs: Double
    let endMs: Double
    let costUsd: Double
    let inputTokens: Int
    let cachedReadTokens: Int
    let cachedWriteTokens: Int
    let outputTokens: Int
    let thoughtTokens: Int
    let totalTokens: Int
    let turns: Int
    let byAgent: [String: Double]

    init?(_ j: JSON) {
        guard let key = j["key"]?.string else { return nil }
        id = key
        label = j["label"]?.string ?? key
        startMs = j["startMs"]?.double ?? 0
        endMs = j["endMs"]?.double ?? 0
        costUsd = j["costUsd"]?.double ?? 0
        inputTokens = j["inputTokens"]?.int ?? 0
        cachedReadTokens = j["cachedReadTokens"]?.int ?? 0
        cachedWriteTokens = j["cachedWriteTokens"]?.int ?? 0
        outputTokens = j["outputTokens"]?.int ?? 0
        thoughtTokens = j["thoughtTokens"]?.int ?? 0
        totalTokens = j["totalTokens"]?.int ?? 0
        turns = j["turns"]?.int ?? 0
        var map: [String: Double] = [:]
        for (k, v) in j["byAgent"]?.object ?? [:] {
            if let d = v.double { map[k] = d }
        }
        byAgent = map
    }
}

struct UsageAgentRow: Identifiable, Equatable, Hashable {
    let id: String
    let label: String
    let costUsd: Double
    let reportedCostUsd: Double
    let estimatedCostUsd: Double
    let externalCostUsd: Double
    let externalTokens: Int
    let externalTurns: Int
    let turns: Int
    let inputTokens: Int
    let cachedReadTokens: Int
    let cachedWriteTokens: Int
    let outputTokens: Int
    let thoughtTokens: Int
    let totalTokens: Int

    init?(_ j: JSON) {
        guard let agent = j["agent"]?.string else { return nil }
        id = agent
        label = j["label"]?.string ?? agent
        costUsd = j["costUsd"]?.double ?? 0
        reportedCostUsd = j["reportedCostUsd"]?.double ?? 0
        estimatedCostUsd = j["estimatedCostUsd"]?.double ?? 0
        externalCostUsd = j["externalCostUsd"]?.double ?? 0
        externalTokens = j["externalTokens"]?.int ?? 0
        externalTurns = j["externalTurns"]?.int ?? 0
        turns = j["turns"]?.int ?? 0
        inputTokens = j["inputTokens"]?.int ?? 0
        cachedReadTokens = j["cachedReadTokens"]?.int ?? 0
        cachedWriteTokens = j["cachedWriteTokens"]?.int ?? 0
        outputTokens = j["outputTokens"]?.int ?? 0
        thoughtTokens = j["thoughtTokens"]?.int ?? 0
        totalTokens = j["totalTokens"]?.int ?? 0
    }
}

struct UsageModelRow: Identifiable, Equatable, Hashable {
    let id: String
    let model: String
    let agent: String
    let costUsd: Double
    let costSource: String // reported | estimated | mixed | unpriced
    let turns: Int
    let externalTurns: Int
    let inputTokens: Int
    let cachedReadTokens: Int
    let cachedWriteTokens: Int
    let outputTokens: Int
    let thoughtTokens: Int
    let totalTokens: Int

    init?(_ j: JSON) {
        guard let m = j["model"]?.string, let a = j["agent"]?.string else { return nil }
        id = "\(a):\(m)"
        model = m
        agent = a
        costUsd = j["costUsd"]?.double ?? 0
        costSource = j["costSource"]?.string ?? "estimated"
        turns = j["turns"]?.int ?? 0
        externalTurns = j["externalTurns"]?.int ?? 0
        inputTokens = j["inputTokens"]?.int ?? 0
        cachedReadTokens = j["cachedReadTokens"]?.int ?? 0
        cachedWriteTokens = j["cachedWriteTokens"]?.int ?? 0
        outputTokens = j["outputTokens"]?.int ?? 0
        thoughtTokens = j["thoughtTokens"]?.int ?? 0
        totalTokens = j["totalTokens"]?.int ?? 0
    }
}

struct QuotaWindowTelemetry: Identifiable, Equatable, Hashable {
    let id: String // "<agent>:<poolId>:<window>"
    let agent: String
    let agentLabel: String
    let poolId: String
    let poolLabel: String
    let poolModel: String?
    let planTier: String?
    let window: String // 5h | weekly | daily | monthly
    let windowDurationMs: Double
    let windowStartMs: Double
    let hasLiveQuota: Bool
    let remainingFraction: Double?
    let resetDate: Date?
    let windowSpendUsd: Double
    let windowTokens: Int
    let windowTurns: Int
    let estimatedCapUsd: Double
    let baselineCapUsd: Double
    let capSource: String // custom | observed | baseline
    let impliedCapUsd: Double?
    let observedCapUsd: Double?
    let observedSamples: Int
    let customCapUsd: Double?
    let countsInSummary: Bool

    init?(_ j: JSON) {
        guard let key = j["key"]?.string,
              let agent = j["agent"]?.string,
              let window = j["window"]?.string else { return nil }
        id = key
        self.agent = agent
        agentLabel = j["agentLabel"]?.string ?? agent
        poolId = j["poolId"]?.string ?? agent
        poolLabel = j["poolLabel"]?.string ?? agentLabel
        poolModel = j["poolModel"]?.string
        planTier = j["planTier"]?.string
        self.window = window
        windowDurationMs = j["windowDurationMs"]?.double ?? (window == "weekly" ? 604_800_000 : 18_000_000)
        windowStartMs = j["windowStartMs"]?.double ?? 0
        hasLiveQuota = j["hasLiveQuota"]?.bool ?? false
        remainingFraction = j["remainingFraction"]?.double
        if let ms = j["resetMs"]?.double {
            resetDate = Date(timeIntervalSince1970: ms / 1000)
        } else if let isoStr = j["resetTime"]?.string {
            let iso = ISO8601DateFormatter()
            resetDate = iso.date(from: isoStr)
        } else {
            resetDate = nil
        }
        windowSpendUsd = j["windowSpendUsd"]?.double ?? 0
        windowTokens = j["windowTokens"]?.int ?? 0
        windowTurns = j["windowTurns"]?.int ?? 0
        estimatedCapUsd = j["estimatedCapUsd"]?.double ?? 20
        baselineCapUsd = j["baselineCapUsd"]?.double ?? estimatedCapUsd
        capSource = j["capSource"]?.string ?? "baseline"
        impliedCapUsd = j["impliedCapUsd"]?.double
        observedCapUsd = j["observedCapUsd"]?.double
        observedSamples = j["observedSamples"]?.int ?? 0
        customCapUsd = j["customCapUsd"]?.double
        countsInSummary = j["countsInSummary"]?.bool ?? true
    }
}

struct UsagePricingStatus: Equatable, Hashable {
    let cacheSyncedAt: Date?
    let cachedModels: Int

    init?(_ j: JSON?) {
        guard let j, !j.isNull else { return nil }
        cacheSyncedAt = j["cacheSyncedAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) }
        cachedModels = j["cachedModels"]?.int ?? 0
    }
}

struct UsageReport: Equatable, Hashable {
    let period: UsagePeriod
    let granularity: String
    let timezone: String
    let generatedAt: Date
    let totals: UsageTotals
    let previous: UsagePrevious?
    let buckets: [UsageBucket]
    let byAgent: [UsageAgentRow]
    let byModel: [UsageModelRow]
    let quotaWindows: [QuotaWindowTelemetry]
    let pricing: UsagePricingStatus?

    init?(_ j: JSON?) {
        guard let j, !j.isNull, j["totals"] != nil else { return nil }
        period = UsagePeriod(rawValue: j["period"]?.string ?? "7d") ?? .days7
        granularity = j["granularity"]?.string ?? "day"
        timezone = j["timezone"]?.string ?? ""
        generatedAt = j["generatedAt"]?.double.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        totals = UsageTotals(j["totals"])
        previous = UsagePrevious(j["previous"])
        buckets = (j["buckets"]?.array ?? []).compactMap(UsageBucket.init)
        byAgent = (j["byAgent"]?.array ?? []).compactMap(UsageAgentRow.init)
        byModel = (j["byModel"]?.array ?? []).compactMap(UsageModelRow.init)
        quotaWindows = (j["quotaWindows"]?.array ?? []).compactMap(QuotaWindowTelemetry.init)
        pricing = UsagePricingStatus(j["pricing"])
    }
}

enum UsageFormat {
    static func usd(_ amount: Double) -> String {
        if amount <= 0 { return "$0.00" }
        if amount < 0.001 { return "<$0.001" }
        if amount < 0.10 { return String(format: "$%.3f", amount) }
        if amount < 100 { return String(format: "$%.2f", amount) }
        return String(format: "$%.1f", amount)
    }

    static func delta(current: Double, previous: Double?) -> (text: String, increased: Bool)? {
        guard let previous, previous > 0.0001 else { return nil }
        let pct = ((current - previous) / previous) * 100
        let rounded = Int(pct.rounded())
        if rounded == 0 { return ("0%", false) }
        return (rounded > 0 ? "+\(rounded)%" : "\(rounded)%", rounded > 0)
    }

    static func costSourceBadge(_ source: String) -> String {
        switch source {
        case "reported": return String(localized: "Exact")
        case "mixed": return String(localized: "Mixed")
        case "unpriced": return String(localized: "Unpriced")
        default: return String(localized: "Est.")
        }
    }

    static func agentTint(_ agent: String) -> Color {
        switch agent {
        case "claude": return Color(red: 0.85, green: 0.47, blue: 0.34) // Anthropic warm terracotta
        case "codex": return Color(red: 0.16, green: 0.67, blue: 0.53)  // OpenAI emerald
        default: return Theme.accent                                    // Antigravity / Gemini accent
        }
    }
}
