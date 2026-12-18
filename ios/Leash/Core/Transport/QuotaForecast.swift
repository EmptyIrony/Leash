import Foundation
import SwiftUI

enum QuotaCapSource: String, Equatable, Hashable {
    case custom
    case observed
    case baseline

    var badgeText: String {
        switch self {
        case .custom: return String(localized: "Custom")
        case .observed: return String(localized: "Auto")
        case .baseline: return String(localized: "Est.")
        }
    }
}

enum QuotaBudgetAdjustment: Equatable, Hashable {
    case auto
    case custom(Double)
}

enum QuotaForecastSeverity: Equatable, Hashable {
    case healthy
    case caution
    case warning
    case critical
    case neutral

    var tint: Color {
        switch self {
        case .healthy: return Theme.success
        case .caution: return Theme.accent
        case .warning: return Theme.attention
        case .critical: return Theme.danger
        case .neutral: return Theme.textSecondary
        }
    }
}

enum QuotaForecastOutcome: Equatable, Hashable {
    /// Burning faster than sustainable: will hit 0% before the window resets.
    case depleting(at: Date, inSeconds: Double, drySeconds: Double)
    /// Burning at or below sustainable pace: will have remaining capacity at reset.
    case surviving(remainingFraction: Double, remainingUsd: Double)
    /// Already depleted (<= 0.5% remaining).
    case exhausted(resetIn: Double?)
    /// 100% remaining (idle or untouched in current window).
    case idle(hasReset: Bool)
    /// Window just started (< minimum warm-up elapsed), too early for a reliable ETA.
    case warmingUp(usedFraction: Double)
    /// Reset timestamp is in the past; awaiting reset roll-over.
    case resetting
    /// Harness has no live quota feed (e.g. Codex); computed from rolling ledger spend vs reference budget.
    case ledgerOnly(windowSpendUsd: Double, capUsd: Double, runwaySeconds: Double?)
}

struct QuotaWindowForecast: Identifiable, Equatable, Hashable {
    let id: String // "<agent>:<poolId>:<window>"
    let agent: String
    let agentLabel: String
    let poolId: String
    let poolLabel: String
    let planTier: String?
    let window: String // 5h | weekly | daily | monthly
    let windowDuration: TimeInterval
    let hasLiveQuota: Bool

    let remainingFraction: Double?
    let usedFraction: Double
    let elapsedFraction: Double?
    let resetDate: Date?
    let timeRemaining: TimeInterval?
    let timeElapsed: TimeInterval?

    let capUsd: Double
    let capSource: QuotaCapSource
    let baselineCapUsd: Double
    let impliedCapUsd: Double?
    let observedCapUsd: Double?
    let observedSamples: Int

    let remainingUsd: Double
    let usedUsd: Double
    let windowSpendUsd: Double
    let windowTokens: Int
    let windowTurns: Int

    /// `usedFraction / elapsedFraction` (> 1.0 means burning faster than window allows).
    let paceRatio: Double?
    let projectedEndUsedFraction: Double?
    /// Burn velocity expressed in window-native units (`$/h` for 5h/daily, `$/d` for weekly/monthly).
    let burnUsdPerUnit: Double?
    let burnPctPerUnit: Double?
    let isDailyUnit: Bool

    let outcome: QuotaForecastOutcome
    let severity: QuotaForecastSeverity

    var shortWindowLabel: String {
        switch window {
        case "5h": return String(localized: "5H")
        case "weekly": return String(localized: "1W")
        case "daily": return String(localized: "1D")
        case "monthly": return String(localized: "1M")
        default: return window.uppercased()
        }
    }

    var fullWindowLabel: String {
        switch window {
        case "5h": return String(localized: "5-hour")
        case "weekly": return String(localized: "Weekly")
        case "daily": return String(localized: "Daily")
        case "monthly": return String(localized: "Monthly")
        default: return window.capitalized
        }
    }

    var unitSuffix: String { isDailyUnit ? String(localized: "/d") : String(localized: "/h") }

    /// Preset USD chips appropriate for this window in the dynamic calibration popover.
    var calibrationPresets: [Double] {
        switch window {
        case "5h": return [10, 20, 35, 50, 100]
        case "daily": return [20, 40, 80, 120, 200]
        case "monthly": return [200, 400, 600, 1000, 2000]
        default: return [50, 100, 150, 250, 500]
        }
    }

    /// Slider min/max bounds for smooth live adjustment.
    var sliderBounds: ClosedRange<Double> {
        let baseMax: Double = switch window {
        case "5h": 150
        case "daily": 300
        case "monthly": 2500
        default: 600
        }
        let upper = max(baseMax, (max(capUsd, impliedCapUsd ?? 0) * 1.6).rounded(.up))
        let lower: Double = window == "5h" ? 2 : 10
        return lower...upper
    }
}

struct QuotaPoolForecast: Identifiable, Equatable, Hashable {
    let id: String
    let poolId: String
    let label: String
    let windows: [QuotaWindowForecast]
    let countsInSummary: Bool

    var fiveHour: QuotaWindowForecast? { windows.first { $0.window == "5h" } }
    var weekly: QuotaWindowForecast? { windows.first { $0.window == "weekly" } }
    var primaryWindows: [QuotaWindowForecast] {
        let order = ["5h", "daily", "weekly", "monthly"]
        return windows.sorted { a, b in
            (order.firstIndex(of: a.window) ?? 9) < (order.firstIndex(of: b.window) ?? 9)
        }
    }
}

struct QuotaHarnessForecast: Identifiable, Equatable, Hashable {
    let id: String
    let label: String
    let planTier: String?
    let hasLiveQuota: Bool
    let pools: [QuotaPoolForecast]
}

struct QuotaRunwaySummary: Equatable, Hashable {
    let fiveHourRemainingUsd: Double
    let fiveHourCapUsd: Double
    let hasFiveHour: Bool
    let weeklyRemainingUsd: Double
    let weeklyCapUsd: Double
    let hasWeekly: Bool
}

enum ForecastFormat {
    /// Compact financial USD formatting for quota caps & runway (`$20`, `$12.4`, `$4.85`, `$150`).
    static func capUsd(_ amount: Double) -> String {
        if amount <= 0 { return "$0" }
        if amount < 1 { return String(format: "$%.2f", amount) }
        if amount < 100 {
            let rounded = (amount * 10).rounded() / 10
            return rounded.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "$%.0f", rounded) : String(format: "$%.1f", rounded)
        }
        return String(format: "$%.0f", amount.rounded())
    }

    /// Multi-unit duration formatter supporting days for weekly windows (`2d 4h`, `1h 32m`, `45m`).
    static func duration(_ seconds: Double) -> String {
        let s = max(0, Int64(seconds.rounded()))
        if s >= 86_400 {
            return Duration.seconds(s).formatted(.units(allowed: [.days, .hours], width: .narrow, maximumUnitCount: 2))
        }
        if s >= 3600 {
            return Duration.seconds(s).formatted(.units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 2))
        }
        if s >= 60 {
            return Duration.seconds(s).formatted(.units(allowed: [.minutes], width: .narrow, maximumUnitCount: 1))
        }
        return Duration.seconds(s).formatted(.units(allowed: [.seconds], width: .narrow, maximumUnitCount: 1))
    }

    /// Format a projected depletion timestamp relative to `now` (`15:40`, `Tomorrow 09:20`, `Thu 14:00`).
    static func clock(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) {
            let t = date.formatted(date: .omitted, time: .shortened)
            return String(localized: "Tomorrow \(t)")
        }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    static func pctRate(_ pctPerUnit: Double, unitSuffix: String) -> String {
        if pctPerUnit >= 10 {
            return "\(Int(pctPerUnit.rounded()))%\(unitSuffix)"
        }
        return String(format: "%.1f%%%@", pctPerUnit, unitSuffix)
    }

    static func pace(_ ratio: Double) -> String {
        String(format: "%.2f×", ratio)
    }
}
