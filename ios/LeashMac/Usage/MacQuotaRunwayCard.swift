import SwiftUI

/// Full-canvas macOS Quota Valuation & Burn Runway card for `MacUsageWorkspaceView`.
/// Shows per-harness 5-hour and weekly equivalent USD valuations (dynamically adjustable),
/// window-native burn velocity, and projected depletion time or remaining margin at reset.
struct MacQuotaRunwayCard: View {
    @Environment(AppModel.self) private var model
    let report: UsageReport?
    let selectedAgent: String?
    let isWide: Bool

    @State private var refreshingQuota = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { tl in
            let built = QuotaForecastEngine.build(
                report: report,
                quotas: model.quotas,
                agents: model.agents,
                drafts: model.quotaBudgetDrafts,
                selectedAgent: selectedAgent,
                now: tl.date
            )
            if !built.harnesses.isEmpty {
                cardContent(harnesses: built.harnesses, summary: built.summary, now: tl.date)
            }
        }
    }

    private func cardContent(
        harnesses: [QuotaHarnessForecast],
        summary: QuotaRunwaySummary,
        now: Date
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            headerBar(summary: summary)
            Divider().overlay(Theme.hairline)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(harnesses.enumerated()), id: \.element.id) { idx, harness in
                    if idx > 0 {
                        Divider().overlay(Theme.hairline).padding(.horizontal, 18)
                    }
                    harnessSection(harness, now: now)
                }
            }
        }
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline).allowsHitTesting(false) }
    }

    // MARK: - Card Header

    private func headerBar(summary: QuotaRunwaySummary) -> some View {
        HStack(spacing: 10) {
            Text("Quota Value & Runway")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)

            Spacer(minLength: 10)

            HStack(spacing: 12) {
                if summary.hasFiveHour {
                    summaryPill(
                        window: String(localized: "5H"),
                        remaining: summary.fiveHourRemainingUsd,
                        cap: summary.fiveHourCapUsd
                    )
                }
                if summary.hasWeekly {
                    summaryPill(
                        window: String(localized: "1W"),
                        remaining: summary.weeklyRemainingUsd,
                        cap: summary.weeklyCapUsd
                    )
                }
            }

            Button {
                guard !refreshingQuota, model.isConnected else { return }
                refreshingQuota = true
                Task {
                    await model.refreshQuota(force: true)
                    refreshingQuota = false
                }
            } label: {
                ZStack {
                    if refreshingQuota {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressable)
            .macHover(cornerRadius: 5)
            .disabled(refreshingQuota || !model.isConnected)
            .help(Text("Refresh live quota"))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Theme.bgSunken.opacity(0.45))
    }

    private func summaryPill(window: String, remaining: Double, cap: Double) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: window)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
            Text(verbatim: "≈ \(ForecastFormat.capUsd(remaining))")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
            Text(verbatim: "/ \(ForecastFormat.capUsd(cap))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Theme.bgRaised.opacity(0.8), in: Capsule())
        .overlay { Capsule().strokeBorder(Theme.hairline.opacity(0.85)) }
    }

    // MARK: - Per-Harness Section

    private func harnessSection(_ harness: QuotaHarnessForecast, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                AgentIcon(agent: harness.id, size: 15)
                Text(verbatim: harness.label)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                if let tier = harness.planTier, !tier.isEmpty {
                    metaBadge(tier)
                }
                if !harness.hasLiveQuota {
                    metaBadge(String(localized: "Ledger"))
                }
                Spacer(minLength: 8)
                if let fetched = model.quotas[harness.id]?.fetchedDate {
                    Text("Quota \(fetched.formatted(.relative(presentation: .named)))")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
            }

            ForEach(Array(harness.pools.enumerated()), id: \.element.id) { pIdx, pool in
                VStack(alignment: .leading, spacing: 9) {
                    if harness.pools.count > 1 {
                        Text(verbatim: pool.label)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.top, pIdx > 0 ? 4 : 0)
                    }
                    poolWindowsRow(pool.primaryWindows, now: now)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
    }

    private func metaBadge(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 1.5)
            .background(Theme.bgSunken, in: Capsule())
            .overlay { Capsule().strokeBorder(Theme.hairline) }
    }

    @ViewBuilder
    private func poolWindowsRow(_ windows: [QuotaWindowForecast], now: Date) -> some View {
        if isWide && windows.count == 2 {
            HStack(alignment: .top, spacing: 20) {
                MacQuotaWindowCell(forecast: windows[0], now: now)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Rectangle()
                    .fill(Theme.hairline.opacity(0.65))
                    .frame(width: 1)
                    .padding(.vertical, 2)
                MacQuotaWindowCell(forecast: windows[1], now: now)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if isWide && windows.count > 2 {
            let cols = [GridItem(.flexible(), spacing: 22), GridItem(.flexible(), spacing: 22)]
            LazyVGrid(columns: cols, alignment: .leading, spacing: 16) {
                ForEach(windows) { w in
                    MacQuotaWindowCell(forecast: w, now: now)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(windows) { w in
                    MacQuotaWindowCell(forecast: w, now: now)
                }
            }
        }
    }
}

/// One borderless window column (`5H` or `1W`) inside `MacQuotaRunwayCard`,
/// with click-to-calibrate popover on its `≈ $` capacity estimate.
private struct MacQuotaWindowCell: View {
    @Environment(AppModel.self) private var model
    let forecast: QuotaWindowForecast
    let now: Date

    @State private var showCalibration = false
    @State private var hoveringCap = false

    private var outcomeColor: Color {
        switch forecast.severity {
        case .critical: return Theme.danger
        case .warning: return Theme.attention
        case .healthy, .caution: return Theme.textPrimary
        case .neutral: return Theme.textSecondary
        }
    }

    private var remainingInk: Color {
        guard forecast.hasLiveQuota, let r = forecast.remainingFraction else { return Theme.textPrimary }
        if r < 0.15 { return Theme.danger }
        if r < 0.35 { return Theme.attention }
        return Theme.textPrimary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Row 1: Window tag + Remaining %  |  ≈ $Remaining / $Cap (clickable)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: forecast.shortWindowLabel)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.hairline.opacity(0.9)) }

                if forecast.hasLiveQuota, let rem = forecast.remainingFraction {
                    Text("\(Int((rem * 100).rounded()))% left")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(remainingInk)
                        .contentTransition(.numericText())
                } else {
                    Text(verbatim: UsageFormat.usd(forecast.windowSpendUsd))
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                }

                Spacer(minLength: 6)

                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(verbatim: "≈ \(ForecastFormat.capUsd(forecast.remainingUsd))")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                        .contentTransition(.numericText())

                    Button {
                        showCalibration.toggle()
                    } label: {
                        HStack(spacing: 3) {
                            Text(verbatim: "/ \(ForecastFormat.capUsd(forecast.capUsd))")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(hoveringCap || forecast.capSource == .custom ? Theme.textPrimary : Theme.textTertiary)
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(hoveringCap || forecast.capSource == .custom ? Theme.accent : Theme.textTertiary.opacity(0.75))
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(hoveringCap ? Theme.macHoverBg : (forecast.capSource == .custom ? Theme.accent.opacity(0.08) : Color.clear))
                        )
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveringCap = $0 }
                    .help(Text("Adjust estimated USD value for this window"))
                    .popover(isPresented: $showCalibration, arrowEdge: .bottom) {
                        QuotaCapCalibrationView(
                            forecast: forecast,
                            onPreview: { adj in model.previewQuotaBudget(key: forecast.id, adjustment: adj) },
                            onCommit: { adj in Task { await model.commitQuotaBudget(key: forecast.id, adjustment: adj) } }
                        )
                    }
                }
            }

            // Row 2: Signature Runway Track with solid fill, diagonal projection & Now time needle
            QuotaRunwayBar(forecast: forecast, barHeight: 6)

            // Row 3: Primary Forecast Outcome + Reset Countdown
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle()
                    .fill(forecast.severity.tint)
                    .frame(width: 5.5, height: 5.5)
                    .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 3 }
                Text(verbatim: QuotaForecastCopy.outcomeText(forecast, now: now))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(outcomeColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                Text(verbatim: QuotaForecastCopy.resetCaption(forecast))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }

            // Row 4: Window-native burn velocity & cap source
            HStack(spacing: 6) {
                if let vel = QuotaForecastCopy.velocityLine(forecast) {
                    Text(verbatim: vel)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                } else {
                    Text(verbatim: " ")
                        .font(.system(size: 11))
                }
                Spacer(minLength: 6)
                Button {
                    showCalibration.toggle()
                } label: {
                    Text(verbatim: forecast.capSource.badgeText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(forecast.capSource == .custom ? Theme.accent : Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
