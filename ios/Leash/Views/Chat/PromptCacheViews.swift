import SwiftUI

/// Redraws its content when the prompt cache's phase changes, at most once a minute and only near the end.
struct PromptCacheTimeline<Content: View>: View {
    let cache: PromptCache?
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        if let cache {
            TimelineView(.explicit(cache.phaseChanges)) { _ in content(.now) }
        } else {
            content(.now)
        }
    }
}

/// "Cache 8m left" or "Cache expired · next ~$1.60" on the telemetry capsule.
struct PromptCacheHintLabel: View {
    let cache: PromptCache
    let hint: PromptCachePhase

    var body: some View {
        switch hint {
        case .fresh:
            EmptyView()
        case .expiring(let minutes):
            Text("Cache \(minutes)m left")
                .foregroundStyle(Theme.attention)
        case .expired:
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .accessibilityHidden(true)
                Text("Cache expired")
                    .foregroundStyle(Theme.textSecondary)
                Text(verbatim: "·")
                    .foregroundStyle(Theme.textTertiary.opacity(0.55))
                Text("next ~\(UsageFormat.usd(cache.missUsd))")
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.attention)
            }
        }
    }
}

/// The popover's word on the prompt cache: how long it lasts and what the next message costs with and without it.
struct PromptCacheSection: View {
    let cache: PromptCache

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            content(phase: cache.phase(at: .now), now: .now)
        }
    }

    private func content(phase: PromptCachePhase, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Prompt Cache")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                status(phase, now: now)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                row("Kept After Each Use", (cache.assumed ? "~" : "") + Self.span(cache.ttlMs / 1000))
                row("Context", "\(compactNumber(cache.contextTokens)) tok")
                row("Next Message, Cached", "~" + UsageFormat.usd(cache.hitUsd), tint: phase == .expired ? Theme.textTertiary : Theme.success)
                row("Next Message, Expired", "~" + UsageFormat.usd(cache.missUsd), tint: phase == .expired ? Theme.attention : Theme.textSecondary)
                if let saved = cache.savedUsd {
                    row("Saved So Far", "~" + UsageFormat.usd(saved), tint: Theme.success)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                if phase == .expired, cache.notable {
                    Text("A new conversation starts small and costs less.")
                }
                Text("At API prices, for reading the context alone.")
                if cache.assumed {
                    Text("The provider doesn’t say how long it keeps the cache; this is a cautious guess.")
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func status(_ phase: PromptCachePhase, now: Date) -> some View {
        switch phase {
        case .fresh, .expiring:
            Text("\(Self.span(max(60, cache.expiry.timeIntervalSince(now)))) left")
                .foregroundStyle(phase == .fresh ? Theme.success : Theme.attention)
        case .expired:
            Text("Expired")
                .foregroundStyle(Theme.attention)
        }
    }

    /// "42m", "1h", "5h 12m", in the system's words.
    private static func span(_ seconds: Double) -> String {
        Duration.seconds(Int64((seconds / 60).rounded(.up)) * 60).formatted(.units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 2))
    }

    private func row(_ title: LocalizedStringKey, _ value: String, tint: Color = Theme.textSecondary) -> some View {
        GridRow {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
            Text(verbatim: value)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(tint)
                .gridColumnAlignment(.trailing)
        }
    }
}
