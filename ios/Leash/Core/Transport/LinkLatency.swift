import Foundation

/// Smooths WebSocket ping-to-pong round-trip times with an exponential moving average so the displayed ms does not
/// flicker on single-packet jitter while still following direct <-> DERP transitions within a few pings.
struct LinkLatency: Sendable {
    static let alpha: Double = 0.35
    static let maxDisplayMs: Double = 60_000

    private(set) var smoothedMs: Double?

    /// Records a measured round-trip sample in milliseconds and returns the rounded display value, or nil if invalid.
    @discardableResult
    mutating func record(_ sampleMs: Double) -> Int? {
        guard sampleMs.isFinite, sampleMs >= 0 else { return nil }
        let clamped = min(sampleMs, Self.maxDisplayMs)
        if let prev = smoothedMs {
            smoothedMs = prev * (1 - Self.alpha) + clamped * Self.alpha
        } else {
            smoothedMs = clamped
        }
        return roundedMs
    }

    var roundedMs: Int? {
        smoothedMs.map { Int($0.rounded()) }
    }

    mutating func reset() {
        smoothedMs = nil
    }
}

/// Pure formatting and shortening for the bridge connection path (direct / DERP relay) and ping latency.
enum LinkPathDisplay {
    /// Known Tailscale DERP region codes mapped to their English localization keys in `Localizable.xcstrings`.
    private static let regionKeys: [String: String] = [
        "nyc": "New York",
        "sfo": "San Francisco",
        "sin": "Singapore",
        "fra": "Frankfurt",
        "syd": "Sydney",
        "tok": "Tokyo",
        "lhr": "London",
        "dfw": "Dallas",
        "ord": "Chicago",
        "sea": "Seattle",
        "iad": "Ashburn",
        "lax": "Los Angeles",
        "mia": "Miami",
        "hkg": "Hong Kong",
        "den": "Denver",
        "tor": "Toronto",
        "ams": "Amsterdam",
        "par": "Paris",
        "mad": "Madrid",
        "waw": "Warsaw",
        "nue": "Nuremberg",
        "hel": "Helsinki",
        "sao": "São Paulo",
        "bom": "Mumbai",
        "blr": "Bangalore",
        "dbi": "Dubai",
        "jnb": "Johannesburg",
        "nai": "Nairobi",
        "hnl": "Honolulu",
        "zrh": "Zurich",
    ]

    /// Localized helper that respects an explicit `Locale` (e.g. SwiftUI's `\.locale` in snapshots and tests).
    static func localized(_ key: String, locale: Locale = .current) -> String {
        let base = Bundle.main
        if let lang = preferredLocalization(for: locale, in: base) {
            if let path = base.path(forResource: lang, ofType: "lproj"),
               let localizedBundle = Bundle(path: path) {
                return localizedBundle.localizedString(forKey: key, value: key, table: nil)
            }
            if lang == "en" { return key }
        }
        return String(localized: String.LocalizationValue(key), locale: locale)
    }

    private static func preferredLocalization(for locale: Locale, in bundle: Bundle) -> String? {
        let id = locale.identifier.replacingOccurrences(of: "_", with: "-")
        let available = bundle.localizations
        if available.contains(id) { return id }
        if id.hasPrefix("zh"), available.contains("zh-Hans") { return "zh-Hans" }
        if id.hasPrefix("en"), available.contains("en") { return "en" }
        return Bundle.preferredLocalizations(from: available, forPreferences: [id]).first
    }

    /// Readable city name for a known DERP region code, or the trimmed code itself when unknown.
    static func regionName(_ code: String, locale: Locale = .current) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if let key = regionKeys[lower] {
            return localized(key, locale: locale)
        }
        return lower
    }

    static func isRelayed(_ path: LinkPathPush?) -> Bool {
        path?.kind == .relayed
    }

    /// Short path + latency badge:
    /// - direct: "Direct · 24 ms" / "直连 · 24 ms" (or "Direct" / "直连" before first pong)
    /// - relayed: "Relayed · Tokyo · 180 ms" / "中转 · 东京 · 180 ms"
    /// - local / unknown / nil: "24 ms" if latency is known, else nil
    static func badgeText(path: LinkPathPush?, latencyMs: Int?, locale: Locale = .current) -> String? {
        let ms = latencyMs.map { "\($0) ms" }
        switch path?.kind {
        case .direct:
            let head = localized("Direct", locale: locale)
            return ms.map { "\(head) · \($0)" } ?? head
        case .relayed:
            var parts = [localized("Relayed", locale: locale)]
            if let code = path?.relay {
                let city = regionName(code, locale: locale)
                if !city.isEmpty { parts.append(city) }
            }
            if let ms { parts.append(ms) }
            return parts.joined(separator: " · ")
        case .local, .unknown, .none:
            return ms
        }
    }

    /// Short summary of ready agents (without the bridge name).
    static func agentsSummary(readyCount: Int, totalCount: Int, agentState: String, locale: Locale = .current) -> String {
        if totalCount > 1 {
            if readyCount == totalCount {
                let fmt = localized("%lld agents ready", locale: locale)
                return String(format: fmt, locale: locale, Int64(readyCount))
            }
            let fmt = localized("%lld/%lld agents ready", locale: locale)
            return String(format: fmt, locale: locale, Int64(readyCount), Int64(totalCount))
        }
        switch agentState {
        case "ready": return localized("agy ready", locale: locale)
        case "starting": return localized("starting agy…", locale: locale)
        default: return localized("agy down", locale: locale)
        }
    }

    /// Single-line status string with deterministic shortening:
    /// 1. Full: `<bridge> · <path> · <agents>` (or `<bridge> · <agents>` when no path badge).
    /// 2. When `maxUnits` is exceeded, the agents count gives way first so `<path>` stays intact.
    /// 3. If `<bridge> · <path>` still exceeds `maxUnits`, `<bridge>` truncates with `…` while `<path>` is kept whole.
    static func statusLine(bridge: String, pathBadge: String?, agents: String, maxUnits: Int? = nil) -> String {
        let name = bridge.isEmpty ? "Bridge" : bridge
        guard let pathBadge, !pathBadge.isEmpty else {
            let full = "\(name) · \(agents)"
            guard let maxUnits, displayUnits(full) > maxUnits else { return full }
            return truncate(name, toUnits: max(1, maxUnits - displayUnits(" · \(agents)"))) + " · " + agents
        }
        let full = "\(name) · \(pathBadge) · \(agents)"
        guard let maxUnits else { return full }
        if displayUnits(full) <= maxUnits { return full }
        let withoutAgents = "\(name) · \(pathBadge)"
        if displayUnits(withoutAgents) <= maxUnits { return withoutAgents }
        let suffix = " · \(pathBadge)"
        let budget = maxUnits - displayUnits(suffix)
        if budget <= 1 { return pathBadge }
        return truncate(name, toUnits: budget) + suffix
    }

    /// Approximate display width units (CJK/wide scalars = 2, Latin/digits/punctuation = 1).
    static func displayUnits(_ text: String) -> Int {
        var total = 0
        for scalar in text.unicodeScalars {
            total += isWide(scalar) ? 2 : 1
        }
        return total
    }

    private static func isWide(_ s: UnicodeScalar) -> Bool {
        switch s.value {
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE6F, 0xFF00...0xFF60, 0x20000...0x2FFFD:
            return true
        default:
            return false
        }
    }

    private static func truncate(_ text: String, toUnits budget: Int) -> String {
        guard budget > 1 else { return "…" }
        var used = 0
        var out = ""
        for ch in text {
            let w = displayUnits(String(ch))
            if used + w > budget - 1 { break }
            out.append(ch)
            used += w
        }
        return out + "…"
    }
}
