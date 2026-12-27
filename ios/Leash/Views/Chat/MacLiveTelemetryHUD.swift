#if os(macOS)
import SwiftUI

/// Floating Liquid Glass telemetry capsule centered right above the macOS composer:
/// - While AI is running: displays real-time sliding-window tok/s, 6-bar waveform, live ↓tok,
///   mid-turn prompt cache hit rate, and elapsed timer.
/// - Once the turn finishes: stays calmly in-place (never vanishes or teleports), settling into the
///   exact final tok/s, cache hit rate, ↑in/↓out tokens, and estimated USD cost.
/// - Left idle: says when the prompt cache is about to run out, then what the next message costs without it.
struct MacLiveTelemetryPill: View {
    let store: ChatStore
    var compact: Bool = false
    var onOpenUsage: (() -> Void)? = nil

    @State private var showDetails = false
    @State private var hovering = false
    @State private var settlePulse = false
    @State private var settlePulseTask: Task<Void, Never>?
    @State private var liveSnapshot: LiveTelemetrySnapshot?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isWindowVisible) private var windowVisible

    private struct PollKey: Equatable {
        let running: Bool
        let visible: Bool
        let sessionId: String
    }

    private struct RunState: Equatable {
        let sessionId: String
        let running: Bool
    }

    private var aura: Color { AgentAura.color(for: store.agent) }
    private var latest: TurnStats? { store.latestTurnStats }
    private var visible: Bool { store.running || store.hasTelemetry }

    var body: some View {
        if visible {
            Button {
                showDetails.toggle()
            } label: {
                Group {
                    if store.running {
                        liveLabel(liveSnapshot ?? store.liveTelemetrySnapshot(at: .now))
                            .transition(Motion.swap)
                    } else {
                        PromptCacheTimeline(cache: store.promptCache) { now in
                            settledLabel(latest, hint: store.promptCache?.hint(at: now))
                        }
                        .transition(Motion.swap)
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
            .overlay {
                Capsule()
                    .fill(Theme.success.opacity(0.10))
                    .overlay {
                        Capsule()
                            .strokeBorder(Theme.success.opacity(0.62), lineWidth: 1.2)
                    }
                    .opacity(settlePulse ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .scaleEffect(settlePulse && !reduceMotion ? 1.032 : 1.0)
            .animation(Motion.quick, value: store.running)
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.38, bounce: 0.26), value: settlePulse)
            .task(id: PollKey(running: store.running, visible: windowVisible, sessionId: store.sessionId)) {
                guard store.running else {
                    if liveSnapshot != nil { liveSnapshot = nil }
                    return
                }
                let initial = store.liveTelemetrySnapshot(at: .now)
                if Self.visibleFieldsDiffer(liveSnapshot, initial, hasTurnStart: store.turnStartedAt != nil) {
                    liveSnapshot = initial
                }
                guard windowVisible else { return }
                while !Task.isCancelled && store.running {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled && store.running else { break }
                    let next = store.liveTelemetrySnapshot(at: .now)
                    if Self.visibleFieldsDiffer(liveSnapshot, next, hasTurnStart: store.turnStartedAt != nil) {
                        liveSnapshot = next
                    }
                }
            }
            .onChange(of: RunState(sessionId: store.sessionId, running: store.running)) { old, new in
                if old.sessionId != new.sessionId {
                    settlePulseTask?.cancel()
                    settlePulseTask = nil
                    settlePulse = false
                    showDetails = false
                    liveSnapshot = nil
                    return
                }
                guard old.running && !new.running && store.lastStopReason != "cancelled" else { return }
                settlePulseTask?.cancel()
                settlePulse = true
                settlePulseTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(560))
                    guard !Task.isCancelled else { return }
                    settlePulse = false
                }
            }
            .onDisappear {
                settlePulseTask?.cancel()
                settlePulseTask = nil
                settlePulse = false
            }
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

    private static func visibleFieldsDiffer(_ a: LiveTelemetrySnapshot?, _ b: LiveTelemetrySnapshot, hasTurnStart: Bool) -> Bool {
        guard let a else { return true }
        if a.phase != b.phase || a.carried != b.carried || a.outputTokens != b.outputTokens || a.outputIsEstimated != b.outputIsEstimated {
            return true
        }
        if a.instantTps.map({ Int(($0 * 10).rounded()) }) != b.instantTps.map({ Int(($0 * 10).rounded()) }) { return true }
        if a.displayTps.map({ Int(($0 * 10).rounded()) }) != b.displayTps.map({ Int(($0 * 10).rounded()) }) { return true }
        if a.cacheHitRate.map({ Int(($0 * 100).rounded()) }) != b.cacheHitRate.map({ Int(($0 * 100).rounded()) }) { return true }
        if a.bars.count != b.bars.count { return true }
        for (x, y) in zip(a.bars, b.bars) where abs(x - y) > 0.015 { return true }
        if !hasTurnStart && Int((a.elapsedSeconds * 10).rounded()) != Int((b.elapsedSeconds * 10).rounded()) { return true }
        return false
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

            if let action = snap.carried {
                // the pill is as wide as its text: a long command keeps its two ends
                Text(verbatim: LiveTelemetryFormat.shortened(action, to: compact ? 24 : 40))
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize()
            } else if let tps = snap.instantTps {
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
            LiveElapsedText(startedAt: store.turnStartedAt, fallbackSeconds: snap.elapsedSeconds)
        }
        .font(.system(size: 11.5).monospacedDigit())
        .lineLimit(1)
        .fixedSize()
    }

    private func settledLabel(_ s: TurnStats?, hint: PromptCachePhase?) -> some View {
        HStack(spacing: 6) {
            if hint == .expired, let cache = store.promptCache {
                PromptCacheHintLabel(cache: cache, hint: .expired)
            } else {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 8.5))
                    .foregroundStyle(Theme.accent.opacity(0.85))
                if let s {
                    statsLabel(s, hint: hint)
                } else if let cache = store.promptCache, let hint {
                    PromptCacheHintLabel(cache: cache, hint: hint)
                } else {
                    Text("Context cached")
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .font(.system(size: 11.5).monospacedDigit())
        .lineLimit(1)
        .fixedSize()
    }

    private func statsLabel(_ s: TurnStats, hint: PromptCachePhase?) -> some View {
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
                    .fixedSize()
            }

            if s.inputTokens != nil || s.outputTokens != nil {
                if s.tokensPerSecond != nil || hit != nil || hint != nil { dot }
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
