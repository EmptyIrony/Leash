#if os(iOS)
import SwiftUI

/// Floating Liquid Glass telemetry HUD docked right above the iOS composer slab:
/// - While AI is running: displays real-time sliding-window tok/s, 6-bar waveform, live ↓tok,
///   mid-turn prompt cache hit rate, and elapsed timer.
/// - Once the turn finishes: stays calmly in-place while reading (never vanishes abruptly when a turn ends),
///   settling into final tok/s, cache hit rate, tokens, and estimated USD.
/// - Left idle: says when the prompt cache is about to run out, then what the next message costs without it.
struct IOSLiveTelemetryPill: View {
    let store: ChatStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showDetails = false
    @State private var settlePulse = false
    @State private var settlePulseTask: Task<Void, Never>?

    private struct RunState: Equatable {
        let sessionId: String
        let running: Bool
    }

    private var tint: Color { Theme.agentTint(for: store.agent) }
    private var tickInterval: TimeInterval { IOSPowerPolicy.shared.isActive ? 0.25 : 1.0 }
    private var latest: TurnStats? { store.latestTurnStats }

    var body: some View {
        if store.running || store.hasTelemetry {
            Button {
                Haptics.selection()
                showDetails = true
            } label: {
                Group {
                    if store.running {
                        TimelineView(.periodic(from: .now, by: tickInterval)) { ctx in
                            liveContent(store.liveTelemetrySnapshot(at: ctx.date))
                        }
                    } else {
                        PromptCacheTimeline(cache: store.promptCache) { now in
                            settledContent(latest, hint: store.promptCache?.hint(at: now))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(minHeight: 34)
                .frame(maxWidth: .infinity)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(store.running ? tint.opacity(0.08) : .clear).interactive(), in: .capsule)
            .overlay {
                Capsule()
                    .fill(Theme.success.opacity(0.14))
                    .overlay {
                        Capsule()
                            .strokeBorder(Theme.success.opacity(0.55), lineWidth: 1.2)
                    }
                    .opacity(settlePulse ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .scaleEffect(settlePulse && !reduceMotion ? 1.04 : 1.0)
            .animation(Motion.quick, value: store.running)
            .animation(.spring(response: 0.34, dampingFraction: 0.54), value: settlePulse)
            .onChange(of: RunState(sessionId: store.sessionId, running: store.running)) { old, new in
                if old.sessionId != new.sessionId {
                    settlePulseTask?.cancel()
                    settlePulseTask = nil
                    settlePulse = false
                    showDetails = false
                    return
                }
                guard old.running && !new.running && store.lastStopReason != "cancelled" else { return }
                settlePulseTask?.cancel()
                settlePulse = true
                settlePulseTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(620))
                    guard !Task.isCancelled else { return }
                    settlePulse = false
                }
            }
            .onDisappear {
                settlePulseTask?.cancel()
                settlePulseTask = nil
                settlePulse = false
            }
            .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                TelemetryPopoverView(store: store, onDismiss: { showDetails = false })
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    private func liveContent(_ snap: LiveTelemetrySnapshot) -> some View {
        HStack(spacing: 6) {
            LiveTelemetryDot(phase: snap.phase, tint: tint)

            if let action = snap.carried {
                Text(verbatim: action)
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.textSecondary)
                    .truncationMode(.middle)
            } else if let tps = snap.instantTps {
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
                    .lineLimit(1)
            }

            if let hit = snap.cacheHitRate {
                dot
                Text("Cache \(Int((hit * 100).rounded()))%")
                    .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            LiveElapsedText(startedAt: store.turnStartedAt, fallbackSeconds: snap.elapsedSeconds)

            chevron
        }
        .font(.caption2.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.84)
    }

    private func settledContent(_ s: TurnStats?, hint: PromptCachePhase?) -> some View {
        HStack(spacing: 6) {
            if hint == .expired, let cache = store.promptCache {
                PromptCacheHintLabel(cache: cache, hint: .expired)
                Spacer(minLength: 4)
            } else {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 8.5))
                    .foregroundStyle(Theme.accent.opacity(0.85))
                if let s {
                    statsContent(s, hint: hint)
                } else {
                    if let cache = store.promptCache, let hint {
                        PromptCacheHintLabel(cache: cache, hint: hint)
                    } else {
                        Text("Context cached")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 4)
                }
            }
            chevron
        }
        .font(.caption2.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.84)
    }

    private func statsContent(_ s: TurnStats, hint: PromptCachePhase?) -> some View {
        let hit = s.cacheHitRate
        return HStack(spacing: 6) {
            if let tps = s.tokensPerSecond {
                Text(verbatim: LiveTelemetryFormat.speed(tps))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize()
            }

            if let cache = store.promptCache, let hint {
                if s.tokensPerSecond != nil { dot }
                PromptCacheHintLabel(cache: cache, hint: hint)
            } else if let hit {
                if s.tokensPerSecond != nil { dot }
                Text("Cache \(Int((hit * 100).rounded()))%")
                    .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textSecondary)
                    .lineLimit(1)
            }

            if let out = s.outputTokens, out > 0 {
                if s.tokensPerSecond != nil || hit != nil || hint != nil { dot }
                Text(verbatim: "↓\(compactNumber(out))")
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let cost = s.costUsd, cost > 0 {
                Text(verbatim: UsageFormat.usd(cost))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
        }
    }

    private var dot: some View {
        Text(verbatim: "·")
            .foregroundStyle(Theme.textTertiary.opacity(0.55))
    }

    private var chevron: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(Theme.textTertiary.opacity(0.65))
    }
}

/// Compact settled telemetry chip shown inside iOS `chipRow` only when typing (while the keyboard is up
/// and the floating pill above the composer tucks away to preserve reading room). With the prompt cache gone it says
/// what sending costs instead: this is the moment that matters.
struct IOSSettledTelemetryChip: View {
    let store: ChatStore
    @State private var showDetails = false

    var body: some View {
        if store.hasTelemetry {
            Button {
                Haptics.selection()
                showDetails = true
            } label: {
                PromptCacheTimeline(cache: store.promptCache) { now in
                    if let cache = store.promptCache, let hint = cache.hint(at: now) {
                        PromptCacheHintLabel(cache: cache, hint: hint)
                    } else if let s = store.latestTurnStats {
                        stats(s)
                    } else {
                        Text("Context cached")
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .font(.footnote.monospacedDigit())
                .lineLimit(1)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .frame(minHeight: 32)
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

    private func stats(_ s: TurnStats) -> some View {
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
    }
}
#endif
