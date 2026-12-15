import SwiftUI

/// One pool as a table row: its name (with a dot when it runs low), then one metric per column; buckets outside the
/// columns follow underneath, each with its window's name.
struct MacQuotaPoolRow: View {
    let pool: QuotaPool
    let windows: [String]
    let extras: [QuotaBucket]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                HStack(spacing: 6) {
                    if let low = pool.minFraction, low < 0.40 {
                        Circle()
                            .fill(low < 0.15 ? Theme.danger : Theme.attention)
                            .frame(width: 5.5, height: 5.5)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: pool.label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.top, 1)
                .frame(width: MacQuotaSheet.poolColumn, alignment: .leading)
                Spacer().frame(width: MacQuotaSheet.poolGap)
                HStack(alignment: .top, spacing: MacQuotaSheet.metricGap) {
                    ForEach(windows, id: \.self) { w in
                        if let b = pool.buckets.first(where: { $0.window == w }) {
                            MacQuotaMetricCell(bucket: b)
                        } else {
                            Text(verbatim: "—")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.textTertiary.opacity(0.45))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            ForEach(extras) { b in
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: b.windowLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .frame(width: 64, alignment: .leading)
                        .padding(.top, 2)
                    MacQuotaMetricCell(bucket: b)
                }
                .padding(.leading, MacQuotaSheet.poolColumn + MacQuotaSheet.poolGap)
            }
        }
        .padding(.horizontal, MacQuotaSheet.inset)
        .padding(.vertical, 9)
    }
}

/// One window of a pool, borderless: a calm bar with the percentage right-aligned beside it, the reset under them.
struct MacQuotaMetricCell: View {
    let bucket: QuotaBucket

    var body: some View {
        let f = bucket.fraction
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                MacQuotaBar(fraction: f ?? 0, tint: Self.fill(f))
                Group {
                    if let f { Text(verbatim: "\(Int((f * 100).rounded()))%") } else { Text(verbatim: "—") }
                }
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(Self.ink(f))
                .contentTransition(.numericText())
                .lineLimit(1)
                // one fixed width: percentages line up down the sheet
                .frame(width: 38, alignment: .trailing)
            }
            // the countdown moves on while the sheet stays open
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                resetLine
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: bucket.windowLabel))
        .accessibilityValue(accessibilitySummary)
    }

    private var accessibilitySummary: Text {
        let pct: Text = if let f = bucket.fraction { Text("\(Int((f * 100).rounded()))% left") } else { Text("Quota unknown") }
        return Text("\(pct), \(resetLine)")
    }

    /// Every cell has this line, so the cells of a row stand level.
    private var resetLine: Text {
        if let r = bucket.reset {
            let s = r.timeIntervalSinceNow
            if s <= 0 { return Text("Resetting now") }
            let day = Calendar.current.isDateInToday(r) ? r.formatted(date: .omitted, time: .shortened)
                : r.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            let left = durationText(s)
            return Text("Resets \(day) · \(left)")
        }
        if (bucket.fraction ?? 0) >= 0.995 { return Text("Full capacity") }
        return Text(verbatim: " ")
    }

    /// Healthy numbers are crisp primary ink; low ones turn amber, then red.
    static func ink(_ f: Double?) -> Color {
        guard let f else { return Theme.textTertiary }
        if f < 0.15 { return Theme.danger }
        if f < 0.40 { return Theme.attention }
        return Theme.textPrimary
    }

    /// Healthy bars are a calm accent; low ones amber, then red.
    static func fill(_ f: Double?) -> Color {
        guard let f else { return Theme.accent.opacity(0.85) }
        if f < 0.15 { return Theme.danger }
        if f < 0.40 { return Theme.attention }
        return Theme.accent.opacity(0.85)
    }
}

/// A 4.5 pt capacity track; 0% draws no fill at all.
struct MacQuotaBar: View {
    let fraction: Double
    var tint: Color = Theme.accent

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.textTertiary.opacity(0.15))
                Capsule()
                    .fill(tint)
                    .frame(width: fraction <= 0 ? 0 : max(4.5, geo.size.width * min(1, fraction)))
            }
        }
        .frame(height: 4.5)
        .animation(Motion.layout, value: fraction)
        .accessibilityHidden(true)
    }
}
