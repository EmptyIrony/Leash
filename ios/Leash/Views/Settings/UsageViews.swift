import SwiftUI

/// Tab inside the Quota & Usage sheet (shared by iOS and macOS).
enum QuotaSheetTab: String, CaseIterable, Identifiable {
    case quota
    case usage

    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .quota: return "Quota"
        case .usage: return "Usage"
        }
    }
}

/// Interactive stacked periodic spend chart (USD per hour / day / month, colored by agent).
struct UsageBarChart: View {
    let buckets: [UsageBucket]
    let agentOrder: [String]
    var barHeight: CGFloat = 112
    @State private var selectedId: String?

    private var maxCost: Double { max(buckets.map(\.costUsd).max() ?? 0, 0.0001) }

    private var activeBucket: UsageBucket? {
        if let id = selectedId, let b = buckets.first(where: { $0.id == id }) { return b }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let b = activeBucket {
                    Text(verbatim: b.label)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                    Text(verbatim: UsageFormat.usd(b.costUsd))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.accent)
                    Text("· \(compactNumber(b.totalTokens)) tok · \(b.turns) turns")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Text("Equivalent USD by period")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 4)
                    if let peak = buckets.map(\.costUsd).max(), peak > 0 {
                        Text("Peak \(UsageFormat.usd(peak))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.82)

            GeometryReader { geo in
                HStack(alignment: .bottom, spacing: buckets.count > 20 ? 2 : 5) {
                    ForEach(buckets) { b in
                        barColumn(b)
                    }
                }
                .contentShape(Rectangle())
                #if os(iOS)
                .gesture(
                    LongPressGesture(minimumDuration: 0.12)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .onChanged { value in
                            guard case .second(true, let drag?) = value, !buckets.isEmpty, geo.size.width > 1 else { return }
                            let idx = min(max(Int((drag.location.x / geo.size.width) * CGFloat(buckets.count)), 0), buckets.count - 1)
                            let id = buckets[idx].id
                            if selectedId != id {
                                selectedId = id
                                Haptics.selection()
                            }
                        }
                )
                #endif
            }
            .frame(height: barHeight)

            xAxisLabels
        }
    }

    private func barColumn(_ bucket: UsageBucket) -> some View {
        let isSelected = selectedId == bucket.id
        let ratio = min(1, max(0, bucket.costUsd / maxCost))
        let totalHeight = bucket.costUsd > 0 ? max(4, CGFloat(ratio) * (barHeight - 4)) : 2
        let orderedKeys = orderedAgents(for: bucket)

        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            if bucket.costUsd > 0 {
                VStack(spacing: 0.5) {
                    ForEach(orderedKeys.reversed(), id: \.self) { aid in
                        let share = (bucket.byAgent[aid] ?? 0) / bucket.costUsd
                        Rectangle()
                            .fill(UsageFormat.agentTint(aid).opacity(selectedId == nil || isSelected ? 0.92 : 0.42))
                            .frame(height: max(1.5, totalHeight * CGFloat(share)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: buckets.count > 20 ? 2 : 3.5, style: .continuous))
            } else {
                Capsule()
                    .fill(Theme.hairline.opacity(isSelected ? 1.0 : 0.55))
                    .frame(height: 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .contentShape(Rectangle())
        .onTapGesture {
            selectedId = (selectedId == bucket.id) ? nil : bucket.id
        }
        #if os(macOS)
        .onHover { inside in
            if inside {
                selectedId = bucket.id
            } else if selectedId == bucket.id {
                selectedId = nil
            }
        }
        #endif
    }

    private func orderedAgents(for bucket: UsageBucket) -> [String] {
        let keys = bucket.byAgent.filter { $0.value > 0 }.map(\.key)
        let known = agentOrder.filter { keys.contains($0) }
        let extra = keys.filter { !known.contains($0) }.sorted()
        return known + extra
    }

    @ViewBuilder private var xAxisLabels: some View {
        if !buckets.isEmpty {
            let strideStep = max(1, Int(ceil(Double(buckets.count) / 5.0)))
            let ticks: [UsageBucket] = buckets.enumerated().compactMap { idx, b in
                (idx == 0 || idx == buckets.count - 1 || idx % strideStep == 0) ? b : nil
            }
            HStack(spacing: 4) {
                ForEach(Array(ticks.enumerated()), id: \.element.id) { idx, b in
                    if idx > 0 { Spacer(minLength: 4) }
                    Text(verbatim: b.label)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(selectedId == b.id ? Theme.textPrimary : Theme.textTertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
    }
}

#if os(iOS)
/// iOS periodic Token & Equivalent USD Usage content inside `QuotaSheet`.
struct IOSUsageContentView: View {
    @Environment(AppModel.self) private var model
    @Binding var period: UsagePeriod
    @State private var selectedAgent: String?
    @State private var report: UsageReport?
    @State private var reportAgent: String?
    @State private var loading = false
    @State private var showReceipt = false

    private var activeReport: UsageReport? {
        if let r = report, r.period == period, reportAgent == selectedAgent { return r }
        return selectedAgent == nil ? model.usageReports[period] : nil
    }

    private var agentOrder: [String] {
        let configured = model.agents.map(\.id)
        return configured.isEmpty ? ["agy", "claude", "codex"] : configured
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Period", selection: $period) {
                ForEach(UsagePeriod.allCases) { p in
                    Text(verbatim: p.shortLabel).tag(p)
                }
            }
            .pickerStyle(.segmented)

            if model.agents.count > 1 {
                agentFilterRow
            }

            if let r = activeReport {
                summaryCard(r)
                IOSQuotaRunwayCard(report: r, selectedAgent: selectedAgent)
                chartCard(r)
                if !r.byAgent.isEmpty && selectedAgent == nil {
                    agentsCard(r)
                }
                if !r.byModel.isEmpty {
                    modelsCard(r)
                }
                if !r.totals.unpricedModels.isEmpty {
                    unpricedNotice(r.totals.unpricedModels)
                }
            } else if loading {
                HStack(spacing: 10) {
                    ActivitySpinner(size: 18)
                    Text("Loading usage…").font(.footnote).foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 16)
            } else if let err = model.usageError {
                Label(err, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Theme.attention)
            } else {
                IOSQuotaRunwayCard(report: nil, selectedAgent: selectedAgent)
                emptyCard
            }
        }
        .task {
            await model.refreshQuotaIfStale(olderThan: 120)
        }
        .task(id: "\(period.rawValue)|\(selectedAgent ?? "")|\(model.usageVersion)|\(model.quotas.count)") {
            await load(targetPeriod: period, targetAgent: selectedAgent)
        }
        .sheet(isPresented: $showReceipt) {
            IOSDailyReceiptSheet(initialPeriod: period == .today ? .today : .days7)
        }
    }

    private func load(targetPeriod: UsagePeriod, targetAgent: String?) async {
        loading = true
        defer { if period == targetPeriod && selectedAgent == targetAgent { loading = false } }
        if let fetched = await model.refreshUsage(period: targetPeriod, agent: targetAgent),
           !Task.isCancelled, period == targetPeriod, selectedAgent == targetAgent {
            report = fetched
            reportAgent = targetAgent
        }
    }

    private var agentFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterChip(title: String(localized: "All Agents"), agent: nil)
                ForEach(model.agents) { a in
                    filterChip(title: a.label, agent: a.id)
                }
            }
        }
    }

    private func filterChip(title: String, agent: String?) -> some View {
        let on = selectedAgent == agent
        return Button {
            Haptics.selection()
            selectedAgent = agent
        } label: {
            HStack(spacing: 5) {
                if let agent { AgentIcon(agent: agent, size: 13) }
                Text(verbatim: title).font(.caption.weight(.medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(on ? Theme.accent.opacity(0.18) : Theme.bgRaised, in: Capsule())
            .overlay(Capsule().stroke(on ? Theme.accent.opacity(0.6) : Theme.hairline, lineWidth: 1))
            .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
        }
        .buttonStyle(.plain)
    }

    private func summaryCard(_ r: UsageReport) -> some View {
        let t = r.totals
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: UsageFormat.usd(t.costUsd))
                        .font(.system(size: 32, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if let d = UsageFormat.delta(current: t.costUsd, previous: r.previous?.costUsd) {
                        Text(verbatim: "\(d.text) \(r.period.comparisonCaption)")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(d.increased ? Theme.attention : Theme.success)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    Haptics.selection()
                    showReceipt = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Debrief")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 34)
                    .background(Theme.accent.opacity(0.14), in: Capsule())
                    .overlay(Capsule().stroke(Theme.accent.opacity(0.32), lineWidth: 0.8))
                    .contentShape(Capsule())
                }
                .buttonStyle(.pressable)
            }

            HStack(spacing: 12) {
                Text("\(compactNumber(t.totalTokens)) tok · \(t.turns) turns")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                if let hit = t.cacheHitRate {
                    Text("Cache \(Int((hit * 100).rounded()))%")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(Theme.success)
                }
            }

            if t.externalCostUsd > 0 {
                Text("incl. \(UsageFormat.usd(t.externalCostUsd)) external CLI · \(t.externalTurns) turns")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            } else if t.reportedCostUsd > 0 && t.estimatedCostUsd > 0 {
                Text("SDK exact \(UsageFormat.usd(t.reportedCostUsd)) · Est. \(UsageFormat.usd(t.estimatedCostUsd))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            } else if t.estimatedCostUsd > 0 {
                Text("API-equivalent estimate from per-model token rates")
                    .font(.caption2)
                    .foregroundStyle(Theme.textTertiary)
            }

            Divider().overlay(Theme.hairline)

            HStack(spacing: 0) {
                metricCell(label: "Input", value: compactNumber(t.inputTokens))
                metricCell(label: "Cache Read", value: compactNumber(t.cachedReadTokens))
                metricCell(label: "Cache Write", value: compactNumber(t.cachedWriteTokens))
                metricCell(label: "Output", value: compactNumber(t.outputTokens))
            }
        }
        .padding(16)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
    }

    private func metricCell(label: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption2).foregroundStyle(Theme.textTertiary).lineLimit(1).minimumScaleFactor(0.8)
            Text(verbatim: value).font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(Theme.textPrimary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chartCard(_ r: UsageReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            UsageBarChart(buckets: r.buckets, agentOrder: agentOrder, barHeight: 110)
            if r.byAgent.count > 1 && selectedAgent == nil {
                HStack(spacing: 12) {
                    ForEach(r.byAgent) { a in
                        HStack(spacing: 5) {
                            Circle().fill(UsageFormat.agentTint(a.id)).frame(width: 7, height: 7)
                            Text(verbatim: a.label).font(.caption2).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
    }

    private func agentsCard(_ r: UsageReport) -> some View {
        let total = max(r.totals.costUsd, 0.0001)
        return VStack(alignment: .leading, spacing: 12) {
            Text("By Agent").font(.headline)
            ForEach(r.byAgent) { a in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        AgentIcon(agent: a.id, size: 15)
                        Text(verbatim: a.label).font(.subheadline.weight(.medium))
                        if a.externalTurns > 0 {
                            Text(verbatim: "CLI")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Theme.hairline.opacity(0.6), in: Capsule())
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Text(verbatim: compactNumber(a.totalTokens) + " tok")
                            .font(.caption.monospacedDigit()).foregroundStyle(Theme.textTertiary)
                        Text(verbatim: UsageFormat.usd(a.costUsd))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                    CapacityBar(fraction: a.costUsd / total, tint: UsageFormat.agentTint(a.id))
                }
            }
        }
        .padding(16)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
    }

    private func modelsCard(_ r: UsageReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("By Model").font(.headline)
            ForEach(Array(r.byModel.enumerated()), id: \.element.id) { idx, m in
                if idx > 0 { Divider().overlay(Theme.hairline) }
                HStack(alignment: .top, spacing: 8) {
                    AgentIcon(agent: m.agent, size: 14).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(verbatim: m.model).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(verbatim: UsageFormat.costSourceBadge(m.costSource))
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Theme.hairline.opacity(0.6), in: Capsule())
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Text("↑\(compactNumber(m.inputTokens)) · cache \(compactNumber(m.cachedReadTokens)) · ↓\(compactNumber(m.outputTokens)) · \(m.turns) turns")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.textTertiary)
                    }
                    Spacer(minLength: 6)
                    Text(verbatim: UsageFormat.usd(m.costUsd))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                }
            }
        }
        .padding(16)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
    }

    private func unpricedNotice(_ models: [String]) -> some View {
        Label("Unpriced models (\(models.joined(separator: ", "))): add custom rates in ~/.leash/pricing.json", systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(Theme.textSecondary)
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No usage recorded yet").font(.headline)
            Text("Token and equivalent USD consumption appears here in real time as turns finish through the bridge.")
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
    }
}
#endif
