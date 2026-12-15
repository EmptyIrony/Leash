#if os(macOS)
import SwiftUI

/// Floating Liquid Glass telemetry capsule centered right above the macOS composer:
/// - While AI is running: displays real-time sliding-window tok/s, 6-bar waveform, live ↓tok,
///   mid-turn prompt cache hit rate, and elapsed timer.
/// - Once the turn finishes: stays calmly in-place (never vanishes or teleports), settling into the
///   exact final tok/s, cache hit rate, ↑in/↓out tokens, and estimated USD cost.
struct MacLiveTelemetryPill: View {
    let store: ChatStore
    var compact: Bool = false
    var onOpenUsage: (() -> Void)? = nil

    @State private var showDetails = false
    @State private var hovering = false

    private var aura: Color { AgentAura.color(for: store.agent) }
    private var latest: TurnStats? { store.latestTurnStats }
    private var visible: Bool { store.running || latest != nil }

    var body: some View {
        if visible {
            Button {
                showDetails.toggle()
            } label: {
                Group {
                    if store.running {
                        TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                            liveLabel(store.liveTelemetrySnapshot(at: ctx.date))
                        }
                    } else if let s = latest {
                        settledLabel(s)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 28)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(Motion.quick, value: hovering)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(pillTint).interactive(), in: .capsule)
            .animation(Motion.quick, value: store.running)
            .popover(isPresented: $showDetails, arrowEdge: .top) {
                TelemetryPopoverView(
                    store: store,
                    onOpenUsage: onOpenUsage,
                    onDismiss: { showDetails = false }
                )
            }
            .help(Text("Live generation telemetry & session totals"))
        }
    }

    private var pillTint: Color {
        if store.running {
            return aura.opacity(hovering || showDetails ? 0.14 : 0.08)
        }
        return hovering || showDetails ? Theme.textTertiary.opacity(0.08) : .clear
    }

    private func liveLabel(_ snap: LiveTelemetrySnapshot) -> some View {
        HStack(spacing: 6) {
            LiveTelemetryDot(phase: snap.phase, tint: aura)

            if let tps = snap.instantTps {
                Text(verbatim: LiveTelemetryFormat.speed(tps))
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                    .fixedSize()
                LiveSpeedBars(bars: snap.bars, tint: aura)
            } else {
                Text(LiveTelemetryFormat.phaseLabel(snap.phase))
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize()
                if let prev = snap.displayTps {
                    dot
                    Text(verbatim: LiveTelemetryFormat.compactSpeed(prev))
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize()
                }
            }

            if snap.outputTokens > 0 {
                dot
                Text(verbatim: LiveTelemetryFormat.outputCount(snap.outputTokens, estimated: snap.outputIsEstimated))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText())
                    .fixedSize()
            }

            if !compact, let hit = snap.cacheHitRate {
                dot
                Text("Cache \(Int((hit * 100).rounded()))%")
                    .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textSecondary)
                    .fixedSize()
            }

            dot
            Text(verbatim: LiveTelemetryFormat.elapsed(snap.elapsedSeconds))
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.numericText())
                .fixedSize()
        }
        .font(.system(size: 11.5).monospacedDigit())
        .lineLimit(1)
        .fixedSize()
    }

    private func settledLabel(_ s: TurnStats) -> some View {
        let hit = s.cacheHitRate
        return HStack(spacing: 6) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 8.5))
                .foregroundStyle(Theme.accent.opacity(0.85))

            if let tps = s.tokensPerSecond {
                Text(verbatim: LiveTelemetryFormat.speed(tps))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize()
            }

            if let hit {
                if s.tokensPerSecond != nil { dot }
                Text("Cache \(Int((hit * 100).rounded()))%")
                    .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textSecondary)
                    .fixedSize()
            }

            if s.inputTokens != nil || s.outputTokens != nil {
                if s.tokensPerSecond != nil || hit != nil { dot }
                Text(verbatim: tokenSummary(s))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
            }

            if !compact, let cost = s.costUsd, cost > 0 {
                dot
                Text(verbatim: UsageFormat.usd(cost))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize()
            }
        }
        .font(.system(size: 11.5).monospacedDigit())
        .lineLimit(1)
        .fixedSize()
    }

    private func tokenSummary(_ s: TurnStats) -> String {
        var parts: [String] = []
        if !compact, let i = s.inputTokens { parts.append("↑\(compactNumber(i))") }
        if let o = s.outputTokens { parts.append("↓\(compactNumber(o))") }
        return parts.joined(separator: " ")
    }

    private var dot: some View {
        Text(verbatim: "·")
            .foregroundStyle(Theme.textTertiary.opacity(0.55))
    }
}
#endif
