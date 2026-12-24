import SwiftUI

/// A report's type scale: Dynamic Type on iPhone, the Mac's named sizes there.
enum ProjectReportFont {
    #if os(iOS)
    static let title = Font.title2.bold()
    static let headline = Font.title3
    static let section = Font.headline
    static let detail = Font.subheadline
    static let caption = Font.caption
    static let lane = Font.caption
    static let axis = Font.caption2
    static let value = Font.system(.title3, design: .rounded, weight: .semibold)
    /// A page-level card, and the least height of a text button.
    static let radius: CGFloat = Theme.Radius.card
    static let target: CGFloat = 44
    #else
    static let title = Font.system(size: 22, weight: .semibold)
    static let headline = Font.system(size: 15.5)
    static let section = Font.system(size: 15, weight: .semibold)
    static let detail = Theme.MacFont.trayBody
    static let caption = Theme.MacFont.meta
    static let lane = Theme.MacFont.trayDetail
    static let axis = Font.system(size: 10.5)
    static let value = Font.system(size: 18, weight: .semibold, design: .rounded)
    static let radius: CGFloat = 14
    static let target: CGFloat = 28
    #endif
}

/// The top of a report: whose it is, what it comes to, how the tasks stand, and the coordinator's own numbers.
struct ProjectReportHero: View {
    let head: ProjectReportHead
    let name: String
    let tint: ProjectTint
    /// nil while the report is on its way: a dashed ring and redacted tiles.
    let report: ProjectReport?
    let wide: Bool
    var ringDrawn = true
    var metricsShown = true

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var large: Bool { typeSize.isAccessibilitySize }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ProjectReportFont.radius, style: .continuous)
        VStack(alignment: .leading, spacing: 18) {
            if wide && !large {
                HStack(alignment: .top, spacing: 28) {
                    words.frame(maxWidth: .infinity, alignment: .leading)
                    standing
                }
            } else {
                words
                standing
            }
            metrics
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { wash }
        .background(Theme.bgRaised)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Theme.hairline, lineWidth: 1).allowsHitTesting(false) }
    }

    @ViewBuilder private var wash: some View {
        if !reduceTransparency {
            RadialGradient(colors: [tint.color.opacity(0.10), .clear], center: .topTrailing, startRadius: 0, endRadius: 320)
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 10) {
            eyebrow
            Text(verbatim: head.title)
                .font(ProjectReportFont.title)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(large ? nil : 3)
                .accessibilityAddTraits(.isHeader)
            if !head.headline.isEmpty {
                Text(verbatim: head.headline)
                    .font(ProjectReportFont.headline)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(large ? nil : 4)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }

    private var eyebrow: some View {
        let when = Date(ms: head.at).formatted(.dateTime.month().day().hour().minute())
        return HStack(spacing: 7) {
            if !name.isEmpty {
                ProjectTintTile(tint: tint, name: name, size: 20)
                Text(verbatim: name).fontWeight(.medium).foregroundStyle(Theme.textPrimary)
                Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
            }
            Text("Report")
            Text(verbatim: "·").foregroundStyle(Theme.textTertiary)
            Text(verbatim: when).monospacedDigit().layoutPriority(1)
        }
        .font(ProjectReportFont.caption)
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var standing: some View {
        let ring = ProjectStatusRing(counts: report?.counts, drawn: ringDrawn)
        if let counts = report?.counts {
            if large {
                VStack(alignment: .leading, spacing: 12) { ring; ProjectStatusLegend(counts: counts) }
            } else {
                HStack(spacing: 18) { ring; ProjectStatusLegend(counts: counts) }
            }
        } else {
            ring
        }
    }

    @ViewBuilder private var metrics: some View {
        let columns = large ? 1 : (wide ? 3 : 2)
        if let report {
            if !report.metrics.isEmpty {
                ProjectMetricGrid(metrics: report.metrics, columns: min(columns, max(1, report.metrics.count)), shown: metricsShown)
            }
        } else {
            ProjectMetricGrid(metrics: Self.placeholder, columns: columns)
                .redacted(reason: .placeholder)
                .accessibilityHidden(true)
        }
    }

    private static let placeholder = (0..<3).map { _ in ProjectMetric(label: "Placeholder", value: "00", tone: .neutral) }
}
