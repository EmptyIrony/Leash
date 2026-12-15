import SwiftUI

/// macOS periodic Token & Equivalent USD Usage panel rendered inside `MacQuotaSheet`.
struct MacUsageView: View {
    @Environment(AppModel.self) private var model
    @Binding var period: UsagePeriod
    @Binding var selectedAgent: String?
    @Binding var refreshing: Bool
    @State private var report: UsageReport?

    private var activeReport: UsageReport? {
        selectedAgent == nil ? (report ?? model.usageReports[period]) : report
    }

    private var agentOrder: [String] {
        let ids = model.agents.map(\.id)
        return ids.isEmpty ? ["agy", "claude", "codex"] : ids
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            controlsBar

            if let r = activeReport {
                summaryCard(r)
                chartCard(r)
                if !r.byAgent.isEmpty && selectedAgent == nil {
                    agentsCard(r)
                }
                if !r.byModel.isEmpty {
                    modelsCard(r)
                }
                if !r.totals.unpricedModels.isEmpty {
                    unpricedBanner(r.totals.unpricedModels)
                }
            } else if refreshing {
                loadingCard
            } else if let err = model.usageError {
                MacSheetBanner(text: Text(verbatim: err), systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
            } else {
                emptyCard
            }
        }
        .task(id: "\(period.rawValue)|\(selectedAgent ?? "")|\(model.usageVersion)") {
            await load()
        }
    }

    func load() async {
        refreshing = true
        defer { refreshing = false }
        if let fetched = await model.refreshUsage(period: period, agent: selectedAgent) {
            report = fetched
        }
    }

    // MARK: Controls

    private var controlsBar: some View {
        HStack(spacing: 10) {
            Picker("Period", selection: $period) {
                ForEach(UsagePeriod.allCases) { p in
                    Text(verbatim: p.shortLabel).tag(p)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 270)

            Spacer(minLength: 8)

            if model.agents.count > 1 {
                HStack(spacing: 4) {
                    agentPill(title: String(localized: "All"), agent: nil)
                    ForEach(model.agents) { a in
                        agentPill(title: a.label, agent: a.id)
                    }
                }
            }
        }
    }

    private func agentPill(title: String, agent: String?) -> some View {
        let on = selectedAgent == agent
        return Button {
            selectedAgent = agent
        } label: {
            HStack(spacing: 4) {
                if let agent { AgentIcon(agent: agent, size: 12) }
                Text(verbatim: title)
                    .font(.system(size: 11.5, weight: on ? .semibold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(on ? Theme.accent.opacity(0.16) : Theme.bgRaised, in: Capsule())
            .overlay { Capsule().strokeBorder(on ? Theme.accent.opacity(0.55) : Theme.hairline) }
            .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
        }
        .buttonStyle(.pressable)
    }

    // MARK: Summary Card

    private func summaryCard(_ r: UsageReport) -> some View {
        let t = r.totals
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: UsageFormat.usd(t.costUsd))
                    .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                if let d = UsageFormat.delta(current: t.costUsd, previous: r.previous?.costUsd) {
                    Text(verbatim: "\(d.text) \(r.period.comparisonCaption)")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(d.increased ? Theme.attention : Theme.success)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background((d.increased ? Theme.attention : Theme.success).opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(compactNumber(t.totalTokens)) tok · \(t.turns) turns")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                    HStack(spacing: 8) {
                        if let hit = t.cacheHitRate {
                            Text("Cache \(Int((hit * 100).rounded()))%")
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(Theme.success)
                        }
                        Text(verbatim: costCaption(t))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }

            Divider().overlay(Theme.hairline)

            HStack(spacing: 12) {
                tokenCell(label: "Input", value: compactNumber(t.inputTokens), sub: nil)
                tokenCell(label: "Cache Read", value: compactNumber(t.cachedReadTokens), sub: nil)
                tokenCell(label: "Cache Write", value: compactNumber(t.cachedWriteTokens), sub: nil)
                tokenCell(
                    label: "Output",
                    value: compactNumber(t.outputTokens),
                    sub: t.thoughtTokens > 0 ? String(localized: "incl. \(compactNumber(t.thoughtTokens)) thought") : nil
                )
            }
        }
        .padding(MacQuotaSheet.inset)
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    private func costCaption(_ t: UsageTotals) -> String {
        if t.reportedCostUsd > 0 && t.estimatedCostUsd > 0 {
            return String(localized: "Exact \(UsageFormat.usd(t.reportedCostUsd)) · Est. \(UsageFormat.usd(t.estimatedCostUsd))")
        }
        if t.reportedCostUsd > 0 {
            return String(localized: "SDK exact USD")
        }
        return String(localized: "API-equivalent estimate")
    }

    private func tokenCell(label: LocalizedStringKey, value: String, sub: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            Text(verbatim: value)
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
            if let sub {
                Text(verbatim: sub)
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Chart Card

    private func chartCard(_ r: UsageReport) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 10) {
            UsageBarChart(buckets: r.buckets, agentOrder: agentOrder, barHeight: 104)
            if r.byAgent.count > 1 && selectedAgent == nil {
                HStack(spacing: 14) {
                    ForEach(r.byAgent) { a in
                        HStack(spacing: 5) {
                            Circle().fill(UsageFormat.agentTint(a.id)).frame(width: 7, height: 7)
                            Text(verbatim: a.label)
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    Spacer()
                }
            }
        }
        .padding(MacQuotaSheet.inset)
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    // MARK: Agents Card

    private func agentsCard(_ r: UsageReport) -> some View {
        let total = max(r.totals.costUsd, 0.0001)
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            cardHeader("By Agent")
            Divider().overlay(Theme.hairline)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(r.byAgent.enumerated()), id: \.element.id) { idx, a in
                    if idx > 0 { Divider().overlay(Theme.hairline).padding(.horizontal, MacQuotaSheet.inset) }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            AgentIcon(agent: a.id, size: 14)
                            Text(verbatim: a.label)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                            Text("\(a.turns) turns")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(Theme.textTertiary)
                            Spacer(minLength: 8)
                            Text(verbatim: "\(compactNumber(a.totalTokens)) tok")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(Theme.textSecondary)
                            Text(verbatim: UsageFormat.usd(a.costUsd))
                                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.textPrimary)
                                .frame(minWidth: 56, alignment: .trailing)
                        }
                        CapacityBar(fraction: a.costUsd / total, tint: UsageFormat.agentTint(a.id))
                    }
                    .padding(.horizontal, MacQuotaSheet.inset)
                    .padding(.vertical, 9)
                }
            }
        }
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    // MARK: Models Card

    private func modelsCard(_ r: UsageReport) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            cardHeader("By Model")
            Divider().overlay(Theme.hairline)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(r.byModel.enumerated()), id: \.element.id) { idx, m in
                    if idx > 0 { Divider().overlay(Theme.hairline).padding(.horizontal, MacQuotaSheet.inset) }
                    HStack(alignment: .center, spacing: 8) {
                        AgentIcon(agent: m.agent, size: 13)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: m.model)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.textPrimary)
                                    .lineLimit(1)
                                Text(verbatim: UsageFormat.costSourceBadge(m.costSource))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(m.costSource == "unpriced" ? Theme.attention : Theme.textSecondary)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1)
                                    .background(Theme.bgSunken, in: Capsule())
                                    .overlay { Capsule().strokeBorder(Theme.hairline) }
                            }
                            Text("↑\(compactNumber(m.inputTokens)) · cache \(compactNumber(m.cachedReadTokens)) · write \(compactNumber(m.cachedWriteTokens)) · ↓\(compactNumber(m.outputTokens)) · \(m.turns) turns")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(verbatim: UsageFormat.usd(m.costUsd))
                            .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.textPrimary)
                            .frame(minWidth: 56, alignment: .trailing)
                    }
                    .padding(.horizontal, MacQuotaSheet.inset)
                    .padding(.vertical, 9)
                }
            }
        }
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    private func cardHeader(_ title: LocalizedStringKey) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
        }
        .padding(.horizontal, MacQuotaSheet.inset)
        .padding(.vertical, 8)
        .background(Theme.bgSunken.opacity(0.45))
    }

    private func unpricedBanner(_ models: [String]) -> some View {
        MacSheetBanner(
            text: Text("Unpriced models (\(models.joined(separator: ", "))): add custom rates in ~/.leash/pricing.json"),
            systemImage: "info.circle.fill",
            tint: Theme.attention
        )
    }

    private var loadingCard: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading usage…")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MacQuotaSheet.inset)
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    private var emptyCard: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            Text("No usage recorded yet")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("Token and equivalent USD consumption appears here in real time as turns finish through the bridge.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MacQuotaSheet.inset)
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }
}
