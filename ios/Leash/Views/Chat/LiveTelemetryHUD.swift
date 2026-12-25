import SwiftUI

/// 6-bar mini speed waveform driven by the sliding-window tok/s ring buffer.
struct LiveSpeedBars: View {
    let bars: [Double]
    let tint: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.8) {
            ForEach(Array(bars.enumerated()), id: \.offset) { idx, level in
                let clamped = min(1.0, max(0.24, level))
                Capsule(style: .continuous)
                    .fill(tint.opacity(0.48 + 0.52 * clamped))
                    .frame(width: 2.2, height: max(3.0, 12.0 * clamped))
                    .animation(.easeOut(duration: 0.22), value: clamped)
                    .id(idx)
            }
        }
        .frame(height: 12, alignment: .bottom)
    }
}

/// Breathing status dot used on live telemetry pills (Mac toolbar & iOS floating HUD).
struct LiveTelemetryDot: View {
    let phase: LiveTelemetryPhase
    let tint: Color
    @State private var pulsing = false
    @Environment(\.isWindowVisible) private var windowVisible

    private var color: Color {
        switch phase {
        case .streaming: return Theme.running
        case .tools: return tint
        case .thinking: return tint.opacity(0.85)
        }
    }

    var body: some View {
        #if os(macOS)
        MacLiveTelemetryDotLayer(color: color, animate: windowVisible)
            .frame(width: 10, height: 10)
        #else
        ZStack {
            Circle()
                .fill(color.opacity(0.32))
                .frame(width: 10, height: 10)
                .scaleEffect(pulsing ? 1.25 : 0.72)
                .opacity(pulsing ? 0.12 : 0.55)
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
        }
        .frame(width: 10, height: 10)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
        #endif
    }
}

/// Silky 10Hz local stopwatch anchored to `startedAt` so tenths of a second (`8.1s → 8.2s → 8.3s`)
/// never skip frames while leaving `tok/s` and waveform updates at a calm 4Hz.
struct LiveElapsedText: View {
    let startedAt: Date?
    var fallbackSeconds: Double = 0
    @Environment(\.isWindowVisible) private var windowVisible
    #if os(iOS)
    private var interval: TimeInterval { IOSPowerPolicy.shared.isActive ? 0.1 : 1.0 }
    #endif

    var body: some View {
        #if os(macOS)
        if let start = startedAt {
            MacLiveElapsedTextView(startedAt: start, animate: windowVisible)
                .fixedSize()
        } else {
            Text(verbatim: LiveTelemetryFormat.elapsed(fallbackSeconds))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
        }
        #else
        if let start = startedAt {
            TimelineView(.periodic(from: start, by: interval)) { ctx in
                Text(verbatim: LiveTelemetryFormat.elapsed(max(0, ctx.date.timeIntervalSince(start))))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
            }
        } else {
            Text(verbatim: LiveTelemetryFormat.elapsed(fallbackSeconds))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
        }
        #endif
    }
}

/// Shared concise formatting helpers for Mac toolbar & iOS floating HUD pills.
enum LiveTelemetryFormat {
    static func speed(_ tps: Double) -> String {
        tps >= 100 ? String(format: "%.0f tok/s", tps) : String(format: "%.0f tok/s", tps)
    }

    static func compactSpeed(_ tps: Double) -> String {
        String(format: "%.0f/s", tps)
    }

    static func outputCount(_ count: Int, estimated: Bool) -> String {
        estimated ? "↓~\(compactNumber(count))" : "↓\(compactNumber(count))"
    }

    static func elapsed(_ seconds: Double) -> String {
        if seconds >= 60 {
            let mins = Int(seconds) / 60
            let secs = Int(seconds) % 60
            return "\(mins)m \(secs)s"
        }
        return String(format: "%.1fs", seconds)
    }

    static func shortened(_ s: String, to limit: Int) -> String {
        guard s.count > limit else { return s }
        let tail = limit / 2
        return s.prefix(limit - tail - 1) + "…" + s.suffix(tail)
    }

    static func phaseLabel(_ phase: LiveTelemetryPhase) -> LocalizedStringKey {
        switch phase {
        case .streaming: return "Streaming"
        case .tools: return "Running tools"
        case .thinking: return "Thinking…"
        }
    }
}

/// Full telemetry breakdown popover shared by macOS Toolbar pill and iOS floating HUD / chip.
struct TelemetryPopoverView: View {
    let store: ChatStore
    var onOpenUsage: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        if store.running {
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                content(live: store.liveTelemetrySnapshot(at: ctx.date))
            }
        } else {
            content(live: nil)
        }
    }

    private func content(live: LiveTelemetrySnapshot?) -> some View {
        let latest = store.latestTurnStats
        let session = store.sessionTelemetry

        return VStack(alignment: .leading, spacing: 12) {
            if let live {
                liveSection(live)
            }

            if let s = latest {
                if live != nil { Divider().overlay(Theme.hairline) }
                lastTurnSection(s)
            }

            if live == nil, let cache = store.promptCache {
                if latest != nil { Divider().overlay(Theme.hairline) }
                PromptCacheSection(cache: cache)
            }

            if let sess = session {
                if live != nil || latest != nil { Divider().overlay(Theme.hairline) }
                sessionSection(sess)
            }

            if let onOpenUsage {
                Divider().overlay(Theme.hairline)
                Button {
                    onDismiss?()
                    onOpenUsage()
                } label: {
                    HStack {
                        Label("Open Usage Dashboard", systemImage: "chart.bar.xaxis")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .foregroundStyle(Theme.accent)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(minWidth: 256, maxWidth: 310)
    }

    private func liveSection(_ live: LiveTelemetrySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LiveTelemetryDot(phase: live.phase, tint: Theme.accent)
                Text("This Turn (Live)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                (live.carried.map { Text(verbatim: $0) } ?? Text(LiveTelemetryFormat.phaseLabel(live.phase)))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(live.phase == .streaming ? Theme.running : Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                if let tps = live.instantTps {
                    row("Live Speed", String(format: "%.1f tok/s", tps), tint: Theme.running)
                } else if let tps = live.displayTps {
                    row("Last Burst", String(format: "%.1f tok/s", tps), tint: Theme.accent)
                }
                if let peak = live.peakTps, peak > (live.instantTps ?? 0) + 1 {
                    row("Peak Speed", String(format: "%.1f tok/s", peak))
                }
                if let ttft = live.ttftSeconds {
                    row("First token", durationText(ttft))
                }
                row("Elapsed", LiveTelemetryFormat.elapsed(live.elapsedSeconds))
                if live.outputTokens > 0 {
                    let prefix = live.outputIsEstimated ? "~" : ""
                    row("Generated", "\(prefix)\(compactNumber(live.outputTokens)) tok")
                }
                if let inp = live.inputTokens {
                    row("Input", "\(compactNumber(inp)) tok")
                }
                if let hit = live.cacheHitRate, !live.cacheFromSession {
                    row("Cache Hit", "\(Int((hit * 100).rounded()))%", tint: hit >= 0.5 ? Theme.success : Theme.textPrimary)
                }
                if let cr = live.cachedReadTokens, cr > 0 {
                    row("Cache Read", "\(compactNumber(cr)) tok")
                }
                if let cw = live.cachedWriteTokens, cw > 0 {
                    row("Cache Write", "\(compactNumber(cw)) tok")
                }
                if let cost = live.costUsd, !live.costIsSessionTotal, cost > 0 {
                    row("Est. Cost", UsageFormat.usd(cost), tint: Theme.textPrimary)
                }
                if let u = store.usage, u.size > 0 {
                    let pct = Int((Double(u.used) / Double(u.size) * 100).rounded())
                    row("Context", "\(compactNumber(u.used)) / \(compactNumber(u.size)) (\(pct)%)")
                }
            }
        }
    }

    private func lastTurnSection(_ s: TurnStats) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Last Turn")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                if let m = s.model {
                    Text(verbatim: m)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                if let tps = s.tokensPerSecond {
                    row("Speed", String(format: "%.1f tok/s", tps), tint: Theme.accent)
                }
                if let ttft = s.ttftMs {
                    row("First token", durationText(Double(ttft) / 1000))
                }
                if let d = s.durationMs {
                    row("Duration", durationText(Double(d) / 1000))
                }
                if let g = s.generationMs, s.durationMs == nil || abs((s.durationMs ?? 0) - g) >= 500 {
                    row("Generation", durationText(Double(g) / 1000))
                }
                if let hit = s.cacheHitRate {
                    row("Cache Hit", "\(Int((hit * 100).rounded()))%", tint: hit >= 0.5 ? Theme.success : Theme.textPrimary)
                }
                if let i = s.inputTokens {
                    row("Input", "\(compactNumber(i)) tok")
                }
                if let cr = s.cachedTokens, cr > 0 {
                    row("Cache Read", "\(compactNumber(cr)) tok")
                }
                if let cw = s.cachedWriteTokens, cw > 0 {
                    row("Cache Write", "\(compactNumber(cw)) tok")
                }
                if let o = s.outputTokens {
                    let thoughtSuffix = (s.thoughtTokens ?? 0) > 0 ? " (\(compactNumber(s.thoughtTokens ?? 0)))" : ""
                    row("Output", "\(compactNumber(o)) tok\(thoughtSuffix)")
                }
                if let cost = s.costUsd, cost > 0 {
                    row("Est. Cost", UsageFormat.usd(cost), tint: Theme.textPrimary)
                }
            }
        }
    }

    private func sessionSection(_ sess: SessionTelemetrySummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This Session")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                row("Turns", "\(sess.turns)")
                row("Total Tokens", "\(compactNumber(sess.totalTokens)) tok")
                if let hit = sess.cacheHitRate {
                    row("Cache Hit", "\(Int((hit * 100).rounded()))%", tint: hit >= 0.5 ? Theme.success : Theme.textPrimary)
                }
                if sess.costUsd > 0 {
                    row("Est. Cost", UsageFormat.usd(sess.costUsd), tint: Theme.textPrimary)
                }
                if let u = store.usage, u.size > 0 {
                    let pct = Int((Double(u.used) / Double(u.size) * 100).rounded())
                    row("Context", "\(compactNumber(u.used)) / \(compactNumber(u.size)) (\(pct)%)")
                }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ val: String, tint: Color = Theme.textSecondary) -> some View {
        GridRow {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textTertiary)
            Text(verbatim: val)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(tint)
                .gridColumnAlignment(.trailing)
        }
    }
}
