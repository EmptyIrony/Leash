import Accessibility
import Charts
import SwiftUI

/// Who worked when: a step area of how many agents ran at once over one lane per task, on the same time axis. Pointing
/// at (or dragging over) either chart names the tasks at work then.
struct ProjectLanesChart: View {
    let lanes: [ProjectLane]
    let until: Date
    var tint: ProjectTint = .indigo
    /// The charts are wiped in from the leading edge when this turns true.
    var drawn = true
    var onOpenTask: ((String) -> Void)? = nil

    @State private var width: CGFloat = 0
    @State private var selected: Date?
    @State private var all = false
    @ScaledMetric(relativeTo: .caption) private var type: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize

    private static let most = 12

    private var titlesBeside: Bool { width >= 520 && !typeSize.isAccessibilitySize }
    private var gutter: CGFloat { titlesBeside ? min(180, width * 0.3) : 0 }
    private var row: CGFloat {
        if titlesBeside { return 28 }
        #if os(iOS)
        return 22 + 22 * type
        #else
        return 40
        #endif
    }

    var body: some View {
        let layout = ProjectLanesLayout(lanes, until: until)
        let shown = all ? layout.lanes.count : min(Self.most, layout.lanes.count)
        VStack(alignment: .leading, spacing: 12) {
            readout(layout)
            if shown > 0 {
                activity(layout)
                rows(layout, shown)
                ProjectLaneLegend(statuses: ProjectTaskStatus.reportOrder.filter { s in layout.lanes.contains { $0.status == s } })
                    .padding(.leading, gutter)
            }
            if shown < layout.lanes.count { showAll(layout.lanes.count) }
            if !layout.idle.isEmpty {
                Text("No turns: \(layout.idle.map(\.title).formatted(.list(type: .and, width: .narrow)))")
                    .font(ProjectReportFont.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    // MARK: what is pointed at

    /// One line that keeps its height, so nothing moves under the pointer.
    private func readout(_ layout: ProjectLanesLayout) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let selected {
                let at = layout.rows(at: selected)
                Text(selected, format: layout.timeFormat).fontWeight(.semibold).foregroundStyle(Theme.textPrimary)
                Text("\(at.count) at work")
                Text(verbatim: at.map { layout.lanes[$0].title }.formatted(.list(type: .and, width: .narrow)))
                    .foregroundStyle(Theme.textTertiary)
                    .truncationMode(.tail)
            } else {
                Text(verbatim: summary(layout))
            }
            Spacer(minLength: 0)
        }
        .font(ProjectReportFont.caption)
        .monospacedDigit()
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1)
        .accessibilityHidden(true)
    }

    private func summary(_ layout: ProjectLanesLayout) -> String {
        String(localized: "\(layout.lanes.count) tasks · \(durationText(layout.active)) of agent time")
    }

    // MARK: how many at once

    private func activity(_ layout: ProjectLanesLayout) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Agents at Work")
                .font(ProjectReportFont.caption.weight(.semibold))
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, gutter)
            HStack(alignment: .top, spacing: 0) {
                if titlesBeside { scale(layout.peak).frame(width: gutter - 8, height: 44).padding(.trailing, 8) }
                ProjectActivityPlot(layout: layout, tint: tint.color, selected: $selected)
                    .frame(height: 44)
                    .modifier(ProjectWipe(drawn: drawn))
                    .overlay(alignment: .topLeading) { if !titlesBeside { scale(layout.peak).frame(height: 44) } }
            }
        }
        .accessibilityHidden(true)
    }

    private func scale(_ peak: Int) -> some View {
        VStack(alignment: .trailing) {
            Text(verbatim: "\(peak)")
            Spacer(minLength: 0)
            Text(verbatim: "0")
        }
        .font(ProjectReportFont.axis)
        .monospacedDigit()
        .foregroundStyle(Theme.textTertiary)
        .frame(maxWidth: titlesBeside ? .infinity : nil, alignment: .trailing)
        .allowsHitTesting(false)
    }

    // MARK: the lanes

    private func rows(_ layout: ProjectLanesLayout, _ shown: Int) -> some View {
        let atWork = selected.map { Set(layout.rows(at: $0)) }
        let titles = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(layout.lanes.prefix(shown).enumerated()), id: \.element.id) { i, lane in
                title(lane, layout)
                    .opacity(atWork.map { $0.contains(i) } ?? true ? 1 : 0.45)
                    .frame(height: row, alignment: titlesBeside ? .leading : .topLeading)
            }
        }
        let plot = ProjectLanesPlot(layout: layout, shown: shown, row: row, centred: titlesBeside, tint: tint.color, atWork: atWork, selected: $selected)
            .modifier(ProjectWipe(drawn: drawn))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Task timeline"))
            .accessibilityValue(Text(verbatim: summary(layout)))
            .accessibilityChartDescriptor(ProjectLanesDescriptor(layout: layout, summary: spoken(layout)))
        return Group {
            if titlesBeside {
                HStack(alignment: .top, spacing: 0) {
                    titles.frame(width: gutter - 12, alignment: .leading).padding(.trailing, 12)
                    plot
                }
            } else {
                plot.overlay(alignment: .topLeading) { titles }
            }
        }
        .animation(Motion.quick, value: atWork)
    }

    private func title(_ lane: ProjectLane, _ layout: ProjectLanesLayout) -> some View {
        Button { onOpenTask?(lane.taskId) } label: {
            HStack(spacing: 6) {
                AgentIcon(agent: lane.agent, size: 12)
                Text(verbatim: lane.title)
                    .font(ProjectReportFont.lane)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
        .allowsHitTesting(onOpenTask != nil)
        .help(Text(verbatim: lane.title))
        .accessibilityLabel(Text(verbatim: spoken(lane, layout)))
    }

    private func showAll(_ n: Int) -> some View {
        Button { withAnimation(Motion.disclose) { all = true } } label: {
            Text("Show All \(n)").font(ProjectReportFont.caption.weight(.semibold)).foregroundStyle(Theme.accent)
                .frame(minHeight: ProjectReportFont.target).contentShape(Rectangle())
        }
        .buttonStyle(.pressable(scale: 1))
    }

    // MARK: VoiceOver

    private func spoken(_ layout: ProjectLanesLayout) -> String {
        let from = layout.start.formatted(layout.timeFormat), to = layout.end.formatted(layout.timeFormat)
        return String(localized: "\(layout.lanes.count) tasks, \(durationText(layout.active)) of agent time, \(from) to \(to)")
    }

    private func spoken(_ lane: ProjectLane, _ layout: ProjectLanesLayout) -> String {
        let first = lane.spans.first.map { Date(ms: $0.start) } ?? layout.start
        let last = lane.spans.last?.end.map { Date(ms: $0) } ?? layout.end
        return [lane.title, ProjectsModel.shared.agentLabel(lane.agent), lane.status.title, String(localized: "\(lane.spans.count) turns"),
                String(localized: "\(first.formatted(layout.timeFormat)) to \(last.formatted(layout.timeFormat))")].joined(separator: ", ")
    }
}

/// Uncovers its content from the leading edge, once.
struct ProjectWipe: ViewModifier {
    let drawn: Bool

    func body(content: Content) -> some View {
        content
            .mask {
                Rectangle()
                    .padding(-20)
                    .scaleEffect(x: drawn ? 1 : 0.0001, anchor: .leading)
            }
            .animation(Motion.draw, value: drawn)
    }
}

// MARK: - the two plots

/// Marks end 7 pt before the edge: the status mark of a lane that reaches the report's own time has room there. Both
/// plots do so, and stay aligned.
private let plotInset: CGFloat = 7

/// Where the pointer (or the finger) is.
private struct ProjectTimeRule: ChartContent {
    let at: Date

    var body: some ChartContent {
        RuleMark(x: .value(String(localized: "Time"), at))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .foregroundStyle(Theme.textTertiary)
    }
}

private struct ProjectActivityPlot: View {
    let layout: ProjectLanesLayout
    let tint: Color
    @Binding var selected: Date?

    private let time = String(localized: "Time")
    private let agents = String(localized: "Agents at Work")

    var body: some View {
        Chart {
            area
            line
            if let selected {
                ProjectTimeRule(at: selected)
            }
        }
        .chartXScale(domain: layout.start...layout.end)
        .chartYScale(domain: 0...layout.peak)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: [0, layout.peak]) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [3, 4])).foregroundStyle(Theme.hairline)
            }
        }
        .chartLegend(.hidden)
        .chartXSelection(value: $selected)
        .padding(.trailing, plotInset)
    }

    @ChartContentBuilder private var area: some ChartContent {
        ForEach(layout.steps) { step in
            AreaMark(x: .value(time, step.at), y: .value(agents, step.count))
                .interpolationMethod(.stepEnd)
                .foregroundStyle(tint.opacity(0.25))
        }
    }

    @ChartContentBuilder private var line: some ChartContent {
        ForEach(layout.steps) { step in
            LineMark(x: .value(time, step.at), y: .value(agents, step.count))
                .interpolationMethod(.stepEnd)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
                .foregroundStyle(tint)
        }
    }
}

private struct ProjectLanesPlot: View {
    let layout: ProjectLanesLayout
    let shown: Int
    let row: CGFloat
    /// The bar sits in the middle of its row, else at its foot under the title.
    let centred: Bool
    let tint: Color
    let atWork: Set<Int>?
    @Binding var selected: Date?

    private let time = String(localized: "Time")
    private let task = String(localized: "Task")

    /// Rows count down from the top of a scale that goes up.
    private func y(_ i: Int) -> Double {
        let within: Double = centred ? 0.5 : Double(1 - 9 / row)
        return Double(shown) - Double(i) - within
    }

    private func dimmed(_ i: Int) -> Bool { atWork.map { !$0.contains(i) } ?? false }

    var body: some View {
        Chart {
            bars
            ends
            if let selected {
                ProjectTimeRule(at: selected)
            }
        }
        .chartXScale(domain: layout.start...layout.end)
        .chartYScale(domain: 0...Double(max(1, shown)))
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [3, 4])).foregroundStyle(Theme.hairline)
                AxisValueLabel(format: layout.timeFormat)
                    .font(ProjectReportFont.axis.monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { plot in plot.frame(height: CGFloat(shown) * row) }
        .chartXSelection(value: $selected)
        .padding(.trailing, plotInset)
    }

    @ChartContentBuilder private var bars: some ChartContent {
        ForEach(layout.bars.filter { $0.row < shown }) { bar in
            BarMark(xStart: .value(time, bar.start), xEnd: .value(time, bar.end), y: .value(task, y(bar.row)), height: .fixed(10))
                .cornerRadius(3)
                .foregroundStyle(tint.opacity(dimmed(bar.row) ? 0.3 : 0.85))
        }
    }

    @ChartContentBuilder private var ends: some ChartContent {
        ForEach(layout.ends.filter { $0.row < shown }) { end in
            PointMark(x: .value(time, end.at), y: .value(task, y(end.row)))
                .symbol { ProjectLaneMark(status: end.status).opacity(dimmed(end.row) ? 0.45 : 1) }
        }
    }
}

// MARK: - how a lane ended

/// A status as a shape and a colour, on a ring of the surface so it stands off its bar.
struct ProjectLaneMark: View {
    let status: ProjectTaskStatus
    var size: CGFloat = 9
    var surface: Color = Theme.bgRaised

    var body: some View {
        mark
            .frame(width: size, height: size)
            .padding(2)
            .background(surface, in: Circle())
    }

    @ViewBuilder private var mark: some View {
        switch status {
        case .done: Circle().fill(Theme.success)
        case .readyForReview: Circle().strokeBorder(Theme.success, lineWidth: 2)
        case .working: Rectangle().fill(status.color).frame(width: size * 0.72, height: size * 0.72).rotationEffect(.degrees(45))
        case .waitingOnYou: Image(systemName: "triangle.fill").resizable().scaledToFit().foregroundStyle(status.color)
        }
    }
}

struct ProjectLaneLegend: View {
    let statuses: [ProjectTaskStatus]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { items }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                ForEach(Array(stride(from: 0, to: statuses.count, by: 2)), id: \.self) { i in
                    GridRow {
                        item(statuses[i])
                        if i + 1 < statuses.count { item(statuses[i + 1]) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) { items }
        }
        .font(ProjectReportFont.caption)
        .foregroundStyle(Theme.textSecondary)
        .accessibilityHidden(true)
    }

    private var items: some View { ForEach(statuses, id: \.self) { item($0) } }

    private func item(_ s: ProjectTaskStatus) -> some View {
        HStack(spacing: 4) {
            ProjectLaneMark(status: s, size: 8)
            Text(verbatim: s.title).lineLimit(1)
        }
    }
}

/// The lanes for VoiceOver's audio graph: each task over the time it worked.
private struct ProjectLanesDescriptor: AXChartDescriptorRepresentable {
    let layout: ProjectLanesLayout
    let summary: String

    func makeChartDescriptor() -> AXChartDescriptor {
        let from = layout.start.timeIntervalSince1970, to = layout.end.timeIntervalSince1970
        let format = layout.timeFormat
        let x = AXNumericDataAxisDescriptor(title: String(localized: "Time"), range: from...to, gridlinePositions: []) { value in
            Date(timeIntervalSince1970: value).formatted(format)
        }
        let y = AXNumericDataAxisDescriptor(title: String(localized: "Agents at Work"), range: 0...Double(layout.peak), gridlinePositions: []) { value in
            "\(Int(value))"
        }
        let points = layout.steps.map { AXDataPoint(x: $0.at.timeIntervalSince1970, y: Double($0.count)) }
        let series = AXDataSeriesDescriptor(name: String(localized: "Agents at Work"), isContinuous: true, dataPoints: points)
        return AXChartDescriptor(title: String(localized: "Task timeline"), summary: summary, xAxis: x, yAxis: y, additionalAxes: [], series: [series])
    }
}
