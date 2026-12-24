import SwiftUI

extension ProjectTaskStatus {
    /// In a report done is what was achieved, so it leads in green and review is its lighter step; on a board done steps back.
    var reportColor: Color {
        switch self {
        case .done: Theme.success
        case .readyForReview: Theme.success.opacity(0.45)
        case .working, .waitingOnYou: color
        }
    }

    /// Clockwise from the top.
    static let reportOrder: [ProjectTaskStatus] = [.done, .readyForReview, .working, .waitingOnYou]
}

/// How a project's tasks stand: one arc per status, "done of total" in the middle. `counts` nil draws a dashed track.
struct ProjectStatusRing: View {
    let counts: ProjectCounts?
    var size: CGFloat = ProjectStatusRing.standardSize
    /// The arcs are swept to their lengths (animate the change with `Motion.draw`).
    var drawn = true

    #if os(iOS)
    static let standardSize: CGFloat = 88
    #else
    static let standardSize: CGFloat = 96
    #endif

    struct Arc: Equatable {
        let status: ProjectTaskStatus
        let from: Double
        let to: Double
    }

    private var line: CGFloat { size * 0.105 }

    /// The arcs as shares of the circle. Round caps reach past an arc's ends, so each gives up a cap's width and 2 pt of
    /// surface; a small share keeps enough to be seen.
    static func arcs(_ counts: ProjectCounts, size: CGFloat, line: CGFloat) -> [Arc] {
        let present = ProjectTaskStatus.reportOrder.filter { counts[$0] > 0 }
        guard present.count > 1 else { return present.map { Arc(status: $0, from: 0, to: 1) } }
        let gap = Double((line + 2) / (.pi * (size - line)))
        let weights = present.map { max(Double(counts[$0]) / Double(counts.total), gap + 0.006) }
        let sum = weights.reduce(0, +)
        var at = 0.0
        var out: [Arc] = []
        for (status, weight) in zip(present, weights) {
            let share = weight / sum
            out.append(Arc(status: status, from: at + gap / 2, to: at + max(share - gap / 2, gap / 2 + 0.002)))
            at += share
        }
        return out
    }

    var body: some View {
        ZStack {
            track
            if let counts {
                ForEach(Self.arcs(counts, size: size, line: line), id: \.status) { arc in
                    Circle()
                        .trim(from: arc.from, to: drawn ? arc.to : arc.from)
                        .stroke(arc.status.reportColor, style: StrokeStyle(lineWidth: line, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(line / 2)
                        .opacity(drawn ? 1 : 0)
                }
                centre(counts)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: counts.map(Self.spoken) ?? ""))
        .accessibilityHidden(counts == nil)
    }

    private var track: some View {
        Circle()
            .stroke(counts == nil ? Theme.textTertiary.opacity(0.4) : Theme.hairline,
                    style: StrokeStyle(lineWidth: counts == nil ? 2 : line, dash: counts == nil ? [4, 5] : []))
            .padding(line / 2)
    }

    private func centre(_ counts: ProjectCounts) -> some View {
        VStack(spacing: 0) {
            Text(verbatim: "\(drawn ? counts.done : 0)/\(counts.total)")
                .font(.system(size: size * 0.235, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Theme.textPrimary)
                .contentTransition(.numericText())
            Text("done")
                .font(.system(size: size * 0.12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(width: size - line * 2 - 10)
    }

    static func spoken(_ c: ProjectCounts) -> String {
        var parts = [String(localized: "\(c.done) of \(c.total) tasks done")]
        if c.review > 0 { parts.append(String(localized: "\(c.review) ready for review")) }
        if c.working > 0 { parts.append(String(localized: "\(c.working) working")) }
        if c.waiting > 0 { parts.append(String(localized: "\(c.waiting) waiting on you")) }
        return parts.formatted(.list(type: .and, width: .narrow))
    }
}

/// The ring's key: one row per status that has tasks. VoiceOver hears it from the ring.
struct ProjectStatusLegend: View {
    let counts: ProjectCounts
    var font: Font = ProjectReportFont.caption

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
            ForEach(ProjectTaskStatus.reportOrder.filter { counts[$0] > 0 }, id: \.self) { status in
                GridRow {
                    Circle().fill(status.reportColor).frame(width: 8, height: 8)
                    Text(verbatim: status.title).foregroundStyle(Theme.textSecondary)
                    Text(verbatim: "\(counts[status])")
                        .monospacedDigit()
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.textPrimary)
                        .gridColumnAlignment(.trailing)
                }
            }
        }
        .font(font)
        .accessibilityHidden(true)
    }
}
