#if os(iOS)
import SwiftUI

/// Compact, touch-friendly Quota Value & Burn Runway card for `IOSUsageContentView`.
struct IOSQuotaRunwayCard: View {
    @Environment(AppModel.self) private var model
    let report: UsageReport?
    let selectedAgent: String?

    @State private var calibratingKey: String?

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
                cardBody(harnesses: built.harnesses, summary: built.summary, now: tl.date)
                    .sheet(isPresented: Binding(
                        get: { calibratingKey != nil },
                        set: { if !$0 { calibratingKey = nil } }
                    )) {
                        if let key = calibratingKey,
                           let target = built.harnesses.flatMap(\.pools).flatMap(\.windows).first(where: { $0.id == key }) {
                            QuotaCapCalibrationView(
                                forecast: target,
                                onPreview: { adj in model.previewQuotaBudget(key: key, adjustment: adj) },
                                onCommit: { adj in Task { await model.commitQuotaBudget(key: key, adjustment: adj) } },
                                onDismiss: { calibratingKey = nil }
                            )
                            .presentationDetents([.medium])
                            .presentationDragIndicator(.visible)
                        }
                    }
            }
        }
    }

    private func cardBody(
        harnesses: [QuotaHarnessForecast],
        summary: QuotaRunwaySummary,
        now: Date
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Quota Value & Runway")
                    .font(.headline)
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 4)
                if summary.hasFiveHour {
                    Text(verbatim: "\(String(localized: "5H")) ≈ \(ForecastFormat.capUsd(summary.fiveHourRemainingUsd))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            ForEach(Array(harnesses.enumerated()), id: \.element.id) { idx, harness in
                if idx > 0 {
                    Divider().overlay(Theme.hairline)
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 7) {
                        AgentIcon(agent: harness.id, size: 15)
                        Text(verbatim: harness.label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                        if let tier = harness.planTier, !tier.isEmpty {
                            Text(verbatim: tier)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Theme.bgSunken, in: Capsule())
                        }
                        if !harness.hasLiveQuota {
                            Text("Ledger")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Theme.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Theme.bgSunken, in: Capsule())
                        }
                    }

                    ForEach(harness.pools) { pool in
                        if harness.pools.count > 1 {
                            Text(verbatim: pool.label)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Theme.textSecondary)
                        }
                        ForEach(pool.primaryWindows) { w in
                            windowRow(w, now: now)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).stroke(Theme.hairline, lineWidth: 1))
    }

    private func windowRow(_ f: QuotaWindowForecast, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: f.shortWindowLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

                if f.hasLiveQuota, let rem = f.remainingFraction {
                    Text("\(Int((rem * 100).rounded()))% left")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(rem < 0.15 ? Theme.danger : (rem < 0.35 ? Theme.attention : Theme.textPrimary))
                } else {
                    Text(verbatim: UsageFormat.usd(f.windowSpendUsd))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                }

                Spacer(minLength: 4)

                Button {
                    Haptics.selection()
                    calibratingKey = f.id
                } label: {
                    HStack(spacing: 3) {
                        Text(verbatim: "≈ \(ForecastFormat.capUsd(f.remainingUsd))")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(Theme.textPrimary)
                        Text(verbatim: "/ \(ForecastFormat.capUsd(f.capUsd))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(f.capSource == .custom ? Theme.accent : Theme.textTertiary)
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(f.capSource == .custom ? Theme.accent : Theme.textTertiary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Theme.bgSunken.opacity(0.8), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            QuotaRunwayBar(forecast: f, barHeight: 6)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle()
                    .fill(f.severity.tint)
                    .frame(width: 5, height: 5)
                Text(verbatim: QuotaForecastCopy.outcomeText(f, now: now))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(f.severity == .critical ? Theme.danger : (f.severity == .warning ? Theme.attention : Theme.textPrimary))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Text(verbatim: QuotaForecastCopy.resetCaption(f))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }

            if let vel = QuotaForecastCopy.velocityLine(f) {
                HStack {
                    Text(verbatim: vel)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                    Spacer()
                    Text(verbatim: f.capSource.badgeText)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(f.capSource == .custom ? Theme.accent : Theme.textTertiary)
                }
            }
        }
    }
}
#endif
