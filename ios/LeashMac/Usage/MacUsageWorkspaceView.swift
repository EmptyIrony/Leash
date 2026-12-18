import SwiftUI

/// First-class full-canvas macOS Token Usage & Equivalent USD Dashboard (`MacNavigation.usageTag`),
/// completely decoupled from the compact Quota utility sheet.
struct MacUsageWorkspaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(MacNavigation.self) private var navigation
    @State private var period: UsagePeriod = .days7
    @State private var selectedAgent: String?
    @State private var report: UsageReport?
    @State private var refreshing = false
    @State private var canvasWidth: CGFloat = 900
    @Namespace private var agentNS

    private var activeReport: UsageReport? {
        selectedAgent == nil ? (report ?? model.usageReports[period]) : report
    }

    private var agentOrder: [String] {
        let ids = model.agents.map(\.id)
        return ids.isEmpty ? ["agy", "claude", "codex"] : ids
    }

    private var agentLabels: [String: String] {
        Dictionary(uniqueKeysWithValues: model.agents.map { ($0.id, $0.label) })
    }

    private var isWide: Bool { canvasWidth >= 740 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                topMetaBar

                if let r = activeReport {
                    kpiGrid(r)
                    MacQuotaRunwayCard(report: r, selectedAgent: selectedAgent, isWide: isWide)
                    MacUsageChartCard(
                        report: r,
                        agentOrder: agentOrder,
                        agentLabels: agentLabels,
                        showAgentLegend: selectedAgent == nil
                    )
                    breakdownSection(r)
                    if !r.totals.unpricedModels.isEmpty {
                        MacSheetBanner(
                            text: Text("Unpriced models (\(r.totals.unpricedModels.joined(separator: ", "))): add custom rates in ~/.leash/pricing.json"),
                            systemImage: "info.circle.fill",
                            tint: Theme.attention
                        )
                    }
                } else if refreshing {
                    loadingState
                } else if let err = model.usageError {
                    MacSheetBanner(text: Text(verbatim: err), systemImage: "exclamationmark.triangle.fill", tint: Theme.danger)
                } else {
                    MacQuotaRunwayCard(report: nil, selectedAgent: selectedAgent, isWide: isWide)
                    emptyState
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 18)
            .padding(.bottom, 32)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.macCanvas)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            if abs(w - canvasWidth) > 1 { canvasWidth = w }
        }
        .navigationTitle("Token Usage & Cost")
        .navigationSubtitle(subtitleText)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Period", selection: $period) {
                    ForEach(UsagePeriod.allCases) { p in
                        Text(verbatim: p.shortLabel).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    navigation.showDailyReceipt = true
                } label: {
                    Label("Debrief Card", systemImage: "rectangle.portrait.and.arrow.forward")
                }
                .help(Text("Open Holographic Daily Debrief Card (⌘⇧D)"))
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await refreshAll() }
                } label: {
                    if refreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(refreshing || !model.isConnected)
                .help(Text("Refresh"))
            }
        }
        .task {
            await model.refreshQuotaIfStale(olderThan: 120)
        }
        .task(id: "\(period.rawValue)|\(selectedAgent ?? "")|\(model.usageVersion)") {
            await load()
        }
        .onChange(of: model.quotas) { _, _ in
            Task { await load() }
        }
    }

    private var subtitleText: String {
        if let r = activeReport, !r.timezone.isEmpty {
            return r.timezone
        }
        return model.statusText
    }

    private func load() async {
        refreshing = true
        defer { refreshing = false }
        if let fetched = await model.refreshUsage(period: period, agent: selectedAgent) {
            report = fetched
        }
    }

    private func refreshAll() async {
        refreshing = true
        defer { refreshing = false }
        await model.refreshQuota(force: true)
        if let fetched = await model.refreshUsage(period: period, agent: selectedAgent) {
            report = fetched
        }
    }

    // MARK: - Top Filter & Freshness Row

    private var topMetaBar: some View {
        HStack(spacing: 12) {
            if model.agents.count > 1 {
                HStack(spacing: 3) {
                    agentPill(title: String(localized: "All Agents"), agent: nil)
                    ForEach(model.agents) { a in
                        agentPill(title: a.label, agent: a.id)
                    }
                }
                .padding(3)
                .glassEffect(.regular, in: .capsule)
            }

            Spacer(minLength: 8)

            if let r = activeReport {
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text("Updated \(r.generatedDate.formatted(.relative(presentation: .named)))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
    }

    private func agentPill(title: String, agent: String?) -> some View {
        let active = selectedAgent == agent
        return Button {
            withAnimation(Motion.quick) { selectedAgent = agent }
        } label: {
            HStack(spacing: 5) {
                if let agent { AgentIcon(agent: agent, size: 12.5) }
                Text(verbatim: title)
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background {
                if active {
                    Capsule()
                        .fill(Theme.bgRaised.opacity(0.95))
                        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                        .matchedGeometryEffect(id: "usageAgentFilter", in: agentNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4-Up Responsive KPI Bento Row

    private func kpiGrid(_ r: UsageReport) -> some View {
        let cols = Array(repeating: GridItem(.flexible(), spacing: 14), count: isWide ? 4 : 2)
        let t = r.totals
        let avgPerTurn = t.turns > 0 ? t.totalTokens / t.turns : 0

        return LazyVGrid(columns: cols, spacing: 14) {
            // 1. Equivalent USD
            kpiCard(title: "Equivalent USD") {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: UsageFormat.usd(t.costUsd))
                        .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if let d = UsageFormat.delta(current: t.costUsd, previous: r.previous?.costUsd) {
                        Text(verbatim: d.text)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(d.increased ? Theme.attention : Theme.success)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((d.increased ? Theme.attention : Theme.success).opacity(0.12), in: Capsule())
                    }
                }
            } footer: {
                Text(verbatim: costSubline(t))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }

            // 2. Total Tokens
            kpiCard(title: "Total Tokens") {
                Text(verbatim: compactNumber(t.totalTokens))
                    .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
            } footer: {
                Text("\(t.turns) turns · avg \(compactNumber(avgPerTurn))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }

            // 3. Cache Hit Rate
            kpiCard(title: "Cache Hit") {
                HStack(spacing: 10) {
                    if let hit = t.cacheHitRate {
                        Text(verbatim: "\(Int((hit * 100).rounded()))%")
                            .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(hit >= 0.5 ? Theme.success : Theme.textPrimary)
                        Spacer(minLength: 4)
                        RingGauge(fraction: hit, size: 24, lineWidth: 3, tint: hit >= 0.5 ? Theme.success : Theme.accent)
                    } else {
                        Text(verbatim: "—")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            } footer: {
                Text("Read \(compactNumber(t.cachedReadTokens)) · Write \(compactNumber(t.cachedWriteTokens))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }

            // 4. Input / Output Split
            kpiCard(title: "Input / Output") {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "↑\(compactNumber(t.inputTokens))")
                        .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                    Text(verbatim: "↓\(compactNumber(t.outputTokens))")
                        .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.accent)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            } footer: {
                if t.thoughtTokens > 0 {
                    Text(verbatim: String(localized: "incl. \(compactNumber(t.thoughtTokens)) thought"))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                } else {
                    Text("Uncached input & output")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func kpiCard<Main: View, Footer: View>(
        title: LocalizedStringKey,
        @ViewBuilder main: () -> Main,
        @ViewBuilder footer: () -> Footer
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            main()
                .frame(minHeight: 34, alignment: .leading)
            footer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    private func costSubline(_ t: UsageTotals) -> String {
        if t.externalCostUsd > 0 {
            return String(localized: "incl. \(UsageFormat.usd(t.externalCostUsd)) external CLI")
        }
        if t.reportedCostUsd > 0 && t.estimatedCostUsd > 0 {
            return String(localized: "Exact \(UsageFormat.usd(t.reportedCostUsd)) · Est. \(UsageFormat.usd(t.estimatedCostUsd))")
        }
        if t.reportedCostUsd > 0 { return String(localized: "SDK exact USD") }
        return String(localized: "API-equivalent estimate")
    }

    // MARK: - 2-Column Breakdown Section

    @ViewBuilder private func breakdownSection(_ r: UsageReport) -> some View {
        let showAgents = !r.byAgent.isEmpty && selectedAgent == nil
        let showModels = !r.byModel.isEmpty
        if showAgents && showModels && isWide {
            HStack(alignment: .top, spacing: 14) {
                agentsCard(r).frame(maxWidth: .infinity)
                modelsCard(r).frame(maxWidth: .infinity)
            }
        } else {
            if showAgents { agentsCard(r) }
            if showModels { modelsCard(r) }
        }
    }

    private func agentsCard(_ r: UsageReport) -> some View {
        let total = max(r.totals.costUsd, 0.0001)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader("By Agent")
            Divider().overlay(Theme.hairline)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(r.byAgent.enumerated()), id: \.element.id) { idx, a in
                    if idx > 0 { Divider().overlay(Theme.hairline).padding(.horizontal, 16) }
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            AgentIcon(agent: a.id, size: 15)
                            Text(verbatim: a.label)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text("\(a.turns) turns")
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(Theme.textTertiary)
                            if a.externalTurns > 0 {
                                Text(verbatim: "CLI \(UsageFormat.usd(a.externalCostUsd))")
                                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                                    .foregroundStyle(Theme.textSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Theme.bgSunken, in: Capsule())
                                    .overlay { Capsule().strokeBorder(Theme.hairline) }
                            }
                            Spacer(minLength: 8)
                            Text(verbatim: "\(compactNumber(a.totalTokens)) tok")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(Theme.textSecondary)
                            Text(verbatim: UsageFormat.usd(a.costUsd))
                                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.textPrimary)
                                .frame(minWidth: 58, alignment: .trailing)
                        }
                        CapacityBar(fraction: a.costUsd / total, tint: UsageFormat.agentTint(a.id))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    private func modelsCard(_ r: UsageReport) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader("By Model")
            Divider().overlay(Theme.hairline)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(r.byModel.enumerated()), id: \.element.id) { idx, m in
                    if idx > 0 { Divider().overlay(Theme.hairline).padding(.horizontal, 16) }
                    HStack(alignment: .center, spacing: 9) {
                        AgentIcon(agent: m.agent, size: 14)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(verbatim: m.model)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Theme.textPrimary)
                                    .lineLimit(1)
                                Text(verbatim: UsageFormat.costSourceBadge(m.costSource))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(m.costSource == .unpriced ? Theme.attention : Theme.textSecondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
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
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.textPrimary)
                            .frame(minWidth: 58, alignment: .trailing)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                }
            }
        }
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.bgSunken.opacity(0.45))
    }

    // MARK: - Loading & Empty States

    private var loadingState: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.regular)
            Text("Loading usage…")
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No usage recorded yet", systemImage: "chart.bar.xaxis")
        } description: {
            Text("Token and equivalent USD consumption appears here in real time as turns finish through the bridge.")
        }
        .padding(.vertical, 60)
    }
}
