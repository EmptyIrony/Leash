#if os(macOS)
import SwiftUI

/// Floating Liquid Glass live telemetry capsule centered right above the macOS composer while AI is running.
/// Keeps real-time tok/s, waveform, ↓tok, cache hit rate, and elapsed timer directly in the reading focal zone
/// (especially ergonomics-critical on tall portrait displays) and dissolves cleanly once the turn finishes.
struct MacLiveTelemetryPill: View {
    let store: ChatStore
    var compact: Bool = false
    var onOpenUsage: (() -> Void)? = nil

    @State private var showDetails = false
    @State private var hovering = false

    private var aura: Color { AgentAura.color(for: store.agent) }

    var body: some View {
        Button {
            showDetails.toggle()
        } label: {
            TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                liveLabel(store.liveTelemetrySnapshot(at: ctx.date))
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .contentShape(Capsule())
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(aura.opacity(hovering || showDetails ? 0.14 : 0.08)).interactive(), in: .capsule)
        .popover(isPresented: $showDetails, arrowEdge: .top) {
            TelemetryPopoverView(
                store: store,
                onOpenUsage: onOpenUsage,
                onDismiss: { showDetails = false }
            )
        }
        .help(Text("Live generation telemetry & session totals"))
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

            if !compact && snap.outputTokens > 0 {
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

    private var dot: some View {
        Text(verbatim: "·")
            .foregroundStyle(Theme.textTertiary.opacity(0.55))
    }
}

/// Quiet settled telemetry badge in the macOS composer bottom bar (beside Quota & Context) when idle.
struct MacSettledTelemetryButton: View {
    let store: ChatStore
    var compact: Bool = false
    var onOpenUsage: (() -> Void)? = nil

    @State private var showDetails = false

    var body: some View {
        if let s = store.latestTurnStats {
            Button {
                showDetails.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Theme.accent.opacity(0.85))

                    if let tps = s.tokensPerSecond {
                        Text(verbatim: LiveTelemetryFormat.compactSpeed(tps))
                            .foregroundStyle(Theme.textSecondary)
                    }

                    if !compact, let hit = s.cacheHitRate {
                        if s.tokensPerSecond != nil {
                            Text(verbatim: "·").foregroundStyle(Theme.textTertiary.opacity(0.55))
                        }
                        Text(verbatim: "\(Int((hit * 100).rounded()))%")
                            .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textSecondary)
                    }

                    if s.tokensPerSecond == nil && (compact || s.cacheHitRate == nil), let out = s.outputTokens, out > 0 {
                        Text(verbatim: "↓\(compactNumber(out))")
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .font(.system(size: 11.5).monospacedDigit())
                .lineLimit(1)
                .padding(.horizontal, 7)
                .frame(height: 28)
                .macHover(cornerRadius: 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
}
#endif
