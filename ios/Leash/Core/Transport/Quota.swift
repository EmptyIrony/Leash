import Foundation

// An agent's live quota is the bridge's QuotaInfo (Core/Protocol/BridgeProtocol.swift, generated from
// bridge-rs/src/protocol); what the app reads off it is here.

extension QuotaBucket: Identifiable {
    /// What is left, 0...1.
    var fraction: Double? { remainingFraction }
    var reset: Date? { resetMs.map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// Compact window tag for chips: "5h", "wk".
    var shortLabel: String {
        switch window {
        case "5h": return String(localized: "5h")
        case "weekly": return String(localized: "wk")
        case "daily": return String(localized: "day")
        default: return window
        }
    }

    var windowLabel: String { Self.windowLabel(window) }

    static func windowLabel(_ window: String) -> String {
        switch window {
        case "5h": return String(localized: "5-hour")
        case "weekly": return String(localized: "Weekly")
        case "daily": return String(localized: "Daily")
        case "monthly": return String(localized: "Monthly")
        default: return window.capitalized
        }
    }
}

extension QuotaPool: Identifiable {
    var fiveHour: QuotaBucket? { buckets.first { $0.window == "5h" } }
    var weekly: QuotaBucket? { buckets.first { $0.window == "weekly" } }
    var minFraction: Double? { buckets.compactMap(\.fraction).min() }
    /// The bucket that limits you first (lowest remaining).
    var tightest: QuotaBucket? { buckets.filter { $0.fraction != nil }.min { ($0.fraction ?? 1) < ($1.fraction ?? 1) } }
}

extension QuotaInfo {
    var fetchedDate: Date { Date(timeIntervalSince1970: fetchedAt / 1000) }

    /// The pool a model draws from: Claude/GPT share "3p", Argon has its own weekly pool, the rest is Gemini.
    func pool(forModel value: String?) -> QuotaPool? {
        let v = (value ?? "").lowercased()
        func byId(_ ids: [String]) -> QuotaPool? {
            for id in ids { if let p = pools.first(where: { $0.id == id }) { return p } }
            return nil
        }
        if v.contains("claude") || v.contains("gpt") || v.contains("oss") { return byId(["3p"]) ?? pools.first { $0.id.hasPrefix("3p") } }
        if v.contains("argon") { return byId(["gemini-argon-wtu", "gemini-argon"]) ?? byId(["gemini"]) }
        return byId(["gemini"]) ?? pools.first
    }

    /// The limiting (pool, bucket) for a model on a given agent.
    /// Claude & Codex: the general pool plus any model-scoped pool (e.g. Fable); Antigravity: the pool the model draws from.
    func limiting(forModel value: String?, agent: String) -> (pool: QuotaPool, bucket: QuotaBucket)? {
        var candidates: [QuotaPool]
        if agent == "claude" || agent == "codex" {
            let v = (value ?? "").lowercased()
            candidates = pools.filter { $0.model == nil || v.contains(($0.model ?? "").lowercased()) }
        } else {
            candidates = pool(forModel: value).map { [$0] } ?? []
        }
        var best: (QuotaPool, QuotaBucket)? = nil
        for p in candidates { if let b = p.tightest, (best == nil || (b.fraction ?? 1) < (best!.1.fraction ?? 1)) { best = (p, b) } }
        return best.map { (pool: $0.0, bucket: $0.1) }
    }

    /// The pool closest to running out.
    var mostConstrained: QuotaPool? { pools.min { ($0.minFraction ?? 1) < ($1.minFraction ?? 1) } }
}
