import SwiftUI

/// Native macOS Toolbar activity capsule:
/// - While AI is running: displays real-time sliding-window tok/s, 6-bar speed waveform, live generated ↓tok,
///   mid-turn prompt cache hit rate, and elapsed timer.
/// - When idle: settles into a quiet compact summary pill without cluttering the composer.
/// - Clicking opens `TelemetryPopoverView` with full live/last-turn/session breakdown and 1-click jump to Usage.
struct MacToolbarTelemetryPill: View {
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
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(pillBackground, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(pillBorder, lineWidth: 0.75)
                }
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(Motion.quick, value: hovering)
            }
            .buttonStyle(.plain)
            .animation(Motion.quick, value: store.running)
            .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                TelemetryPopoverView(
                    store: store,
                    onOpenUsage: onOpenUsage,
                    onDismiss: { showDetails = false }
                )
            }
            .help(Text("Live generation telemetry & session totals"))
        }
    }

    private var pillBackground: Color {
        if store.running {
            return aura.opacity(hovering || showDetails ? 0.14 : 0.08)
        }
        return Theme.textTertiary.opacity(hovering || showDetails ? 0.12 : 0.05)
    }

    private var pillBorder: Color {
        if store.running {
            return aura.opacity(hovering || showDetails ? 0.36 : 0.22)
        }
        return Theme.macHairline.opacity(hovering || showDetails ? 0.9 : 0.65)
    }

    private func liveLabel(_ snap: LiveTelemetrySnapshot) -> some View {
        HStack(spacing: 6) {
            LiveTelemetryDot(phase: snap.phase, tint: aura)

            if let tps = snap.instantTps {
                Text(verbatim: LiveTelemetryFormat.speed(tps))
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                LiveSpeedBars(bars: snap.bars, active: true, tint: aura)
            } else {
                Text(LiveTelemetryFormat.phaseLabel(snap.phase))
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.textSecondary)
                if let prev = snap.displayTps {
                    dot
                    Text(verbatim: LiveTelemetryFormat.compactSpeed(prev))
                        .foregroundStyle(Theme.textTertiary)
                }
                LiveSpeedBars(bars: snap.bars, active: false, tint: aura)
            }

            if !compact && snap.outputTokens > 0 {
                dot
                Text(verbatim: LiveTelemetryFormat.outputCount(snap.outputTokens, estimated: snap.outputIsEstimated))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText())
            }

            if !compact, let hit = snap.cacheHitRate {
                dot
                Text("Cache \(Int((hit * 100).rounded()))%")
                    .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textSecondary)
            }

            dot
            Text(verbatim: LiveTelemetryFormat.elapsed(snap.elapsedSeconds))
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.numericText())
        }
        .font(.system(size: 11).monospacedDigit())
        .lineLimit(1)
    }

    private func settledLabel(_ s: TurnStats) -> some View {
        let hit = s.cacheHitRate
        return HStack(spacing: 6) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 8.5))
                .foregroundStyle(Theme.accent.opacity(0.85))

            if let tps = s.tokensPerSecond {
                Text(verbatim: compact ? LiveTelemetryFormat.compactSpeed(tps) : LiveTelemetryFormat.speed(tps))
                    .foregroundStyle(Theme.textSecondary)
            }

            if let hit {
                if s.tokensPerSecond != nil { dot }
                Text("Cache \(Int((hit * 100).rounded()))%")
                    .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textTertiary)
            }

            if !compact, let out = s.outputTokens, out > 0 {
                if s.tokensPerSecond != nil || hit != nil { dot }
                Text(verbatim: "↓\(compactNumber(out))")
                    .foregroundStyle(Theme.textTertiary)
            }

            if s.tokensPerSecond == nil && hit == nil && (s.outputTokens ?? 0) == 0, let cost = s.costUsd, cost > 0 {
                Text(verbatim: UsageFormat.usd(cost))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .lineLimit(1)
    }

    private var dot: some View {
        Text(verbatim: "·")
            .foregroundStyle(Theme.textTertiary.opacity(0.55))
    }
}
