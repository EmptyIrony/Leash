import SwiftUI

/// Calm, glanceable telemetry strip inside the chat composer card:
/// - While generating: real-time estimated tok/s and elapsed time (0.5s tick, zero transcript invalidation).
/// - At rest: settled tok/s, prompt cache hit rate, ↑input/↓output tokens, and equivalent USD.
/// - Clicking/tapping opens a full breakdown popover for the last turn and cumulative session totals.
struct ComposerTelemetryRail: View {
    let store: ChatStore
    var onOpenUsage: (() -> Void)? = nil

    @State private var showDetails = false
    #if os(macOS)
    @State private var hovering = false
    #endif

    private var latest: TurnStats? { store.latestTurnStats }
    private var session: SessionTelemetrySummary? { store.sessionTelemetry }
    private var visible: Bool { store.running || latest != nil }

    var body: some View {
        if visible {
            VStack(spacing: 0) {
                Button {
                    Haptics.selection()
                    showDetails.toggle()
                } label: {
                    Group {
                        if store.running {
                            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                                liveRow(now: ctx.date)
                            }
                        } else if let s = latest {
                            settledRow(s)
                        }
                    }
                    #if os(macOS)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(hovering || showDetails ? Theme.textTertiary.opacity(0.06) : Color.clear)
                    .contentShape(Rectangle())
                    .onHover { hovering = $0 }
                    .animation(Motion.quick, value: hovering)
                    #else
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    #endif
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showDetails, arrowEdge: .top) {
                    telemetryPopover
                }

                #if os(macOS)
                Divider().overlay(Theme.hairline.opacity(0.55))
                #else
                Divider().overlay(Theme.hairline.opacity(0.45)).padding(.top, 2)
                #endif
            }
        }
    }

    // MARK: - Live Streaming Row

    private func liveRow(now: Date) -> some View {
        let tps = store.liveTokensPerSecond(at: now)
        let elapsed = store.turnStartedAt.map { max(0, now.timeIntervalSince($0)) }
        let hit = session?.cacheHitRate ?? latest?.cacheHitRate

        return HStack(spacing: 8) {
            Circle()
                .fill(Theme.running)
                .frame(width: 6, height: 6)
                .shadow(color: Theme.running.opacity(0.55), radius: 3)

            if let tps {
                Text(verbatim: String(format: "~%.0f tok/s", tps))
                    .foregroundStyle(Theme.textPrimary)
                    .fontWeight(.medium)
            } else {
                Text("Generating…")
                    .foregroundStyle(Theme.textSecondary)
            }

            if let elapsed, elapsed >= 0.5 {
                Text(verbatim: String(format: "%.1fs", elapsed))
                    .foregroundStyle(Theme.textTertiary)
            }

            if let hit {
                dot
                Text("Cache \(Int((hit * 100).rounded()))%")
                    .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textTertiary)
            }

            Spacer(minLength: 4)

            if let cost = session?.costUsd, cost > 0 {
                Text(verbatim: UsageFormat.usd(cost))
                    .foregroundStyle(Theme.textTertiary)
            }
            chevron
        }
        .font(railFont)
        .lineLimit(1)
    }

    // MARK: - Settled Row

    private func settledRow(_ s: TurnStats) -> some View {
        let hit = s.cacheHitRate
        return HStack(spacing: 7) {
            if let tps = s.tokensPerSecond {
                HStack(spacing: 3) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8.5))
                        .foregroundStyle(Theme.accent.opacity(0.85))
                    Text(verbatim: String(format: "%.0f tok/s", tps))
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            if let hit {
                if s.tokensPerSecond != nil { dot }
                Text("Cache \(Int((hit * 100).rounded()))%")
                    .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textSecondary)
            }

            if s.inputTokens != nil || s.outputTokens != nil {
                if s.tokensPerSecond != nil || hit != nil { dot }
                Text(verbatim: tokenPair(s))
                    .foregroundStyle(Theme.textTertiary)
            }

            Spacer(minLength: 4)

            if let cost = s.costUsd, cost > 0 {
                Text(verbatim: UsageFormat.usd(cost))
                    .foregroundStyle(Theme.textSecondary)
            }

            chevron
        }
        .font(railFont)
        .lineLimit(1)
    }

    private func tokenPair(_ s: TurnStats) -> String {
        var parts: [String] = []
        if let i = s.inputTokens { parts.append("↑\(compactNumber(i))") }
        if let o = s.outputTokens { parts.append("↓\(compactNumber(o))") }
        return parts.joined(separator: " ")
    }

    private var dot: some View {
        Text(verbatim: "·").foregroundStyle(Theme.textTertiary.opacity(0.55))
    }

    private var chevron: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(Theme.textTertiary.opacity(0.65))
    }

    private var railFont: Font {
        #if os(macOS)
        .system(size: 11).monospacedDigit()
        #else
        .caption2.monospacedDigit()
        #endif
    }

    // MARK: - Telemetry Popover

    private var telemetryPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let s = latest {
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

            if let sess = session {
                if latest != nil { Divider().overlay(Theme.hairline) }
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

            if let onOpenUsage {
                Divider().overlay(Theme.hairline)
                Button {
                    showDetails = false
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
        .frame(minWidth: 250, maxWidth: 300)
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
