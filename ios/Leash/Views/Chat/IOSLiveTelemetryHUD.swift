#if os(iOS)
import SwiftUI

/// Floating Liquid Glass live telemetry HUD docked right above the iOS composer slab while AI is running.
/// Dissolves away cleanly when the turn settles so the composer stays uncluttered.
struct IOSLiveTelemetryPill: View {
    let store: ChatStore
    @State private var showDetails = false

    private var tint: Color { Theme.agentTint(for: store.agent) }
    private var tickInterval: TimeInterval { IOSPowerPolicy.shared.isActive ? 0.25 : 1.0 }

    var body: some View {
        Button {
            Haptics.selection()
            showDetails = true
        } label: {
            TimelineView(.periodic(from: .now, by: tickInterval)) { ctx in
                pillContent(store.liveTelemetrySnapshot(at: ctx.date))
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .frame(maxWidth: .infinity)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(tint.opacity(0.08)).interactive(), in: .capsule)
        .popover(isPresented: $showDetails, arrowEdge: .bottom) {
            TelemetryPopoverView(store: store, onDismiss: { showDetails = false })
                .presentationCompactAdaptation(.popover)
        }
    }

    private func pillContent(_ snap: LiveTelemetrySnapshot) -> some View {
        HStack(spacing: 6) {
            LiveTelemetryDot(phase: snap.phase, tint: tint)

            if let tps = snap.instantTps {
                Text(verbatim: LiveTelemetryFormat.speed(tps))
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.textPrimary)
                    .contentTransition(.numericText())
                    .fixedSize()
                LiveSpeedBars(bars: snap.bars, tint: tint)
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

            if let hit = snap.cacheHitRate {
                dot
                Text("Cache \(Int((hit * 100).rounded()))%")
                    .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textSecondary)
                    .fixedSize()
            }

            Spacer(minLength: 4)

            Text(verbatim: LiveTelemetryFormat.elapsed(snap.elapsedSeconds))
                .foregroundStyle(Theme.textTertiary)
                .contentTransition(.numericText())
                .fixedSize()

            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(Theme.textTertiary.opacity(0.65))
        }
        .font(.caption2.monospacedDigit())
        .lineLimit(1)
    }

    private var dot: some View {
        Text(verbatim: "·")
            .foregroundStyle(Theme.textTertiary.opacity(0.55))
    }
}

/// Compact settled telemetry chip rendered inside iOS `chipRow` at rest (beside Quota and Context chips).
struct IOSSettledTelemetryChip: View {
    let store: ChatStore
    @State private var showDetails = false

    var body: some View {
        if let s = store.latestTurnStats {
            Button {
                Haptics.selection()
                showDetails = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.accent.opacity(0.9))

                    if let tps = s.tokensPerSecond {
                        Text(verbatim: LiveTelemetryFormat.compactSpeed(tps))
                            .foregroundStyle(Theme.textSecondary)
                    }

                    if let hit = s.cacheHitRate {
                        if s.tokensPerSecond != nil {
                            Text(verbatim: "·").foregroundStyle(Theme.textTertiary.opacity(0.6))
                        }
                        Text(verbatim: "\(Int((hit * 100).rounded()))%")
                            .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textSecondary)
                    }

                    if s.tokensPerSecond == nil && s.cacheHitRate == nil, let out = s.outputTokens, out > 0 {
                        Text(verbatim: "↓\(compactNumber(out))")
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .font(.footnote.monospacedDigit())
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(height: 32)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                TelemetryPopoverView(store: store, onDismiss: { showDetails = false })
                    .presentationCompactAdaptation(.popover)
            }
        }
    }
}
#endif
