import SwiftUI

extension ProjectTone {
    /// The mark before a value; a neutral one has none.
    var symbol: String? {
        switch self {
        case .neutral: nil
        case .good: "checkmark.circle.fill"
        case .attention: "exclamationmark.circle.fill"
        case .bad: "xmark.circle.fill"
        }
    }

    var spoken: String? {
        switch self {
        case .neutral: nil
        case .good: String(localized: "Good")
        case .attention: String(localized: "Needs attention")
        case .bad: String(localized: "Bad")
        }
    }
}

/// A number the coordinator picked for its report, in its own words. The tone colours the mark, never the value.
struct ProjectMetricTile: View {
    let metric: ProjectMetric

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let symbol = metric.tone.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(metric.tone.color)
                }
                Text(verbatim: metric.value)
                    .font(ProjectReportFont.value)
                    .monospacedDigit()
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Text(verbatim: metric.label)
                .font(ProjectReportFont.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bgSunken, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: metric.label))
        .accessibilityValue(Text(verbatim: [metric.value, metric.tone.spoken].compactMap { $0 }.joined(separator: ", ")))
    }
}

/// The metrics in rows of equal height.
struct ProjectMetricGrid: View {
    let metrics: [ProjectMetric]
    let columns: Int
    var shown = true

    private var rows: [[Int]] {
        let step = max(1, columns)
        return stride(from: 0, to: metrics.count, by: step).map { Array($0..<min($0 + step, metrics.count)) }
    }

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(rows, id: \.first) { row in
                GridRow {
                    ForEach(row, id: \.self) { i in tile(i) }
                    // an unfinished last row keeps the columns' widths
                    ForEach(row.count..<max(row.count, columns), id: \.self) { _ in Color.clear.frame(height: 1) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ i: Int) -> some View {
        let scale: CGFloat = shown ? 1 : 0.9
        return ProjectMetricTile(metric: metrics[i])
            .scaleEffect(scale)
            .opacity(shown ? 1 : 0)
            .animation(Motion.stagger(i), value: shown)
    }
}
