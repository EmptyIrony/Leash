import SwiftUI

/// Metric mode for the spacious full-canvas usage chart.
enum MacUsageChartMetric: String, CaseIterable, Identifiable {
    case cost
    case tokens

    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .cost: return "Cost ($)"
        case .tokens: return "Tokens"
        }
    }
}

/// Spacious editorial stacked bar chart card for `MacUsageWorkspaceView`:
/// - Subtle horizontal reference lines (max / 50% / 0) with tabular Y-axis labels.
/// - Toggle between Equivalent USD ($) and Token volume.
/// - Hovering any bar reveals its exact date/hour, total USD, tokens, turns, and per-agent breakdown.
struct MacUsageChartCard: View {
    let report: UsageReport
    let agentOrder: [String]
    let agentLabels: [String: String]
    let showAgentLegend: Bool

    @State private var metric: MacUsageChartMetric = .cost
    @State private var hoveredId: String?

    private let chartHeight: CGFloat = 176

    private var buckets: [UsageBucket] { report.buckets }

    private var maxValue: Double {
        let peak = buckets.map { value(of: $0) }.max() ?? 0
        return max(peak, metric == .cost ? 0.001 : 100)
    }

    private var hoveredBucket: UsageBucket? {
        guard let id = hoveredId else { return nil }
        return buckets.first { $0.id == id }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            headerRow

            ZStack(alignment: .bottomLeading) {
                gridOverlay
                HStack(alignment: .bottom, spacing: 0) {
                    HStack(alignment: .bottom, spacing: buckets.count > 20 ? 3 : 7) {
                        ForEach(buckets) { b in
                            barColumn(b)
                        }
                    }
                    .frame(height: chartHeight)

                    yAxisLabels
                        .frame(width: 56, height: chartHeight)
                }
            }

            HStack(spacing: 0) {
                xAxisLabels
                Spacer().frame(width: 56)
            }

            if showAgentLegend && report.byAgent.count > 1 {
                Divider().overlay(Theme.hairline.opacity(0.6))
                legendRow
            }
        }
        .padding(18)
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    // MARK: - Header & Hover Inspection

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
            if let b = hoveredBucket {
                HStack(spacing: 8) {
                    Text(verbatim: b.label)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                    Text(verbatim: UsageFormat.usd(b.costUsd))
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                        .foregroundStyle(Theme.accent)
                    Text("· \(compactNumber(b.totalTokens)) tok · \(b.turns) turns")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)

                    let activeAgents = orderedAgents(for: b)
                    if activeAgents.count > 1 {
                        ForEach(activeAgents, id: \.self) { aid in
                            if let amt = b.byAgent[aid], amt > 0 {
                                HStack(spacing: 4) {
                                    Circle().fill(UsageFormat.agentTint(aid)).frame(width: 6, height: 6)
                                    Text(verbatim: UsageFormat.usd(amt))
                                        .font(.system(size: 11).monospacedDigit())
                                        .foregroundStyle(Theme.textTertiary)
                                }
                            }
                        }
                    }
                }
                .lineLimit(1)
            } else {
                Text(metric == .cost ? LocalizedStringKey("Equivalent USD by period") : LocalizedStringKey("Token volume by period"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }

            Spacer(minLength: 10)

            Picker("Metric", selection: $metric) {
                ForEach(MacUsageChartMetric.allCases) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 148)
        }
    }

    // MARK: - Grid & Axes

    private var gridOverlay: some View {
        VStack(spacing: 0) {
            gridLine
            Spacer()
            gridLine
            Spacer()
            Rectangle().fill(Theme.hairline.opacity(0.9)).frame(height: 0.75)
        }
        .frame(height: chartHeight)
        .padding(.trailing, 56)
        .allowsHitTesting(false)
    }

    private var gridLine: some View {
        GeometryReader { geo in
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0.5))
                p.addLine(to: CGPoint(x: geo.size.width, y: 0.5))
            }
            .stroke(Theme.hairline.opacity(0.65), style: StrokeStyle(lineWidth: 0.75, dash: [3, 4]))
        }
        .frame(height: 1)
    }

    private var yAxisLabels: some View {
        VStack(alignment: .trailing) {
            Text(verbatim: formatY(maxValue))
            Spacer()
            Text(verbatim: formatY(maxValue * 0.5))
            Spacer()
            Text(verbatim: metric == .cost ? "$0" : "0")
        }
        .font(.system(size: 10.5).monospacedDigit())
        .foregroundStyle(Theme.textTertiary)
        .padding(.leading, 8)
    }

    private func formatY(_ v: Double) -> String {
        if metric == .cost { return UsageFormat.usd(v) }
        return compactNumber(Int(v.rounded()))
    }

    @ViewBuilder private var xAxisLabels: some View {
        if !buckets.isEmpty {
            let strideStep = max(1, Int(ceil(Double(buckets.count) / 8.0)))
            HStack(spacing: 0) {
                ForEach(Array(buckets.enumerated()), id: \.element.id) { idx, b in
                    let show = idx == 0 || idx == buckets.count - 1 || idx % strideStep == 0
                    Text(verbatim: show ? b.label : "")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(hoveredId == b.id ? Theme.textPrimary : Theme.textTertiary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: idx == 0 ? .leading : (idx == buckets.count - 1 ? .trailing : .center))
                }
            }
        }
    }

    // MARK: - Bars

    private func value(of b: UsageBucket) -> Double {
        metric == .cost ? b.costUsd : Double(b.totalTokens)
    }

    private func barColumn(_ bucket: UsageBucket) -> some View {
        let isHovered = hoveredId == bucket.id
        let val = value(of: bucket)
        let ratio = min(1, max(0, val / maxValue))
        let totalHeight = val > 0 ? max(5, CGFloat(ratio) * (chartHeight - 6)) : 2
        let keys = orderedAgents(for: bucket)
        let corner: CGFloat = buckets.count > 20 ? 2.5 : 4.5

        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            if val > 0 {
                if metric == .cost && bucket.costUsd > 0 && !keys.isEmpty {
                    VStack(spacing: 0.75) {
                        ForEach(keys.reversed(), id: \.self) { aid in
                            let share = (bucket.byAgent[aid] ?? 0) / bucket.costUsd
                            Rectangle()
                                .fill(UsageFormat.agentTint(aid).opacity(hoveredId == nil || isHovered ? 0.92 : 0.38))
                                .frame(height: max(2, totalHeight * CGFloat(share)))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(Theme.accent.opacity(hoveredId == nil || isHovered ? 0.88 : 0.36))
                        .frame(height: totalHeight)
                }
            } else {
                Capsule()
                    .fill(Theme.hairline.opacity(isHovered ? 1.0 : 0.45))
                    .frame(height: 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, buckets.count <= 7 ? 10 : 0)
        .background {
            if isHovered {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.textTertiary.opacity(0.06))
            }
        }
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(Motion.quick) {
                if inside {
                    hoveredId = bucket.id
                } else if hoveredId == bucket.id {
                    hoveredId = nil
                }
            }
        }
    }

    private func orderedAgents(for bucket: UsageBucket) -> [String] {
        let keys = bucket.byAgent.filter { $0.value > 0 }.map(\.key)
        let known = agentOrder.filter { keys.contains($0) }
        let extra = keys.filter { !known.contains($0) }.sorted()
        return known + extra
    }

    private var legendRow: some View {
        HStack(spacing: 16) {
            ForEach(report.byAgent) { a in
                HStack(spacing: 6) {
                    Circle().fill(UsageFormat.agentTint(a.id)).frame(width: 7.5, height: 7.5)
                    Text(verbatim: agentLabels[a.id] ?? a.label)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                    Text(verbatim: UsageFormat.usd(a.costUsd))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            Spacer()
        }
    }
}
