import Foundation
import SwiftUI

// The usage report is the bridge's UsageReport (Core/Protocol/BridgeProtocol.swift, generated from
// bridge-rs/src/protocol); what the app reads off it is here.

extension UsagePeriod: Identifiable {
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

extension UsageTotals {
    /// Share of prompt input served from prompt cache (0...1), or nil when there is no input.
    var cacheHitRate: Double? {
        let promptTotal = inputTokens + cachedReadTokens + cachedWriteTokens
        guard promptTotal > 0 else { return nil }
        return Double(cachedReadTokens) / Double(promptTotal)
    }
}

extension UsageBucket: Identifiable {
    var id: String { key }
}

extension UsageAgentRow: Identifiable {
    var id: String { agent }
}

extension UsageModelRow: Identifiable {
    var id: String { "\(agent):\(model)" }
}

extension QuotaWindowTelemetry: Identifiable {
    /// `<agent>:<poolId>:<window>`, also the bridge/usageBudget key.
    var id: String { key }
    var resetDate: Date? { resetMs.map { Date(timeIntervalSince1970: $0 / 1000) } }
}

extension UsageReport {
    var generatedDate: Date { Date(timeIntervalSince1970: generatedAt / 1000) }
}

extension UsagePricingStatus {
    var cacheSyncedDate: Date? { cacheSyncedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }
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

    static func costSourceBadge(_ source: UsageCostSource) -> String {
        switch source {
        case .reported: return String(localized: "Exact")
        case .mixed: return String(localized: "Mixed")
        case .unpriced: return String(localized: "Unpriced")
        case .estimated: return String(localized: "Est.")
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
