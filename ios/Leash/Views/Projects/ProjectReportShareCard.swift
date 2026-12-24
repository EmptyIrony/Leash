import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// A report as a picture to send: always dark, on the Debrief card's obsidian surface, without the long text. Rendered by
/// `ProjectReportPicture`, never on screen.
struct ProjectReportShareCard: View {
    let report: ProjectReport
    let name: String
    let tint: ProjectTint

    static let width: CGFloat = 390
    private static let mostLanes = 12
    private static let ink = Color.white.opacity(0.95)
    private static let soft = Color.white.opacity(0.68)
    private static let faint = Color.white.opacity(0.46)

    private var layout: ProjectLanesLayout { ProjectLanesLayout(report.lanes, until: Date(ms: report.head.at)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            words
            HStack(spacing: 18) {
                ProjectStatusRing(counts: report.counts, size: 92)
                ProjectStatusLegend(counts: report.counts, font: .system(size: 12))
            }
            if !report.metrics.isEmpty { ProjectMetricGrid(metrics: Array(report.metrics.prefix(6)), columns: 2) }
            if !layout.lanes.isEmpty { lanes }
            rule
            Text(verbatim: line).font(.system(size: 11, design: .monospaced)).foregroundStyle(Self.soft)
            Text(verbatim: "LEASH")
                .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(2.4)
                .foregroundStyle(Self.faint)
                .frame(maxWidth: .infinity)
        }
        .padding(22)
        .frame(width: Self.width, alignment: .leading)
        .background { surface }
        .overlay { Rectangle().strokeBorder(Color.white.opacity(0.10), lineWidth: 1) }
        .environment(\.dynamicTypeSize, .large)
        .environment(\.colorScheme, .dark)
    }

    private var surface: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.085, green: 0.098, blue: 0.145), Color(red: 0.055, green: 0.063, blue: 0.095), Color(red: 0.035, green: 0.041, blue: 0.064)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [tint.color.opacity(0.26), .clear], center: .topTrailing, startRadius: 0, endRadius: 320)
            Canvas { ctx, size in
                var dots = Path()
                for y in stride(from: CGFloat(10), to: size.height, by: 14) {
                    for x in stride(from: CGFloat(10), to: size.width, by: 14) { dots.addEllipse(in: CGRect(x: x, y: y, width: 1.2, height: 1.2)) }
                }
                ctx.fill(dots, with: .color(Color.white.opacity(0.032)))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Circle().fill(tint.color).frame(width: 6, height: 6)
            Text(verbatim: "LEASH // PROJECT REPORT").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1.4).foregroundStyle(Self.ink)
            Spacer(minLength: 6)
            Text(verbatim: Date(ms: report.head.at).formatted(.dateTime.year().month().day()))
                .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(Self.soft)
        }
        .lineLimit(1)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                ProjectTintTile(tint: tint, name: name, size: 20)
                Text(verbatim: name).font(.system(size: 13, weight: .medium)).foregroundStyle(Self.soft).lineLimit(1)
            }
            Text(verbatim: report.head.title).font(.system(size: 22, weight: .bold)).foregroundStyle(Self.ink).lineLimit(3)
            Text(verbatim: report.head.headline).font(.system(size: 15)).foregroundStyle(Self.soft).lineLimit(4)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var lanes: some View {
        let plan = layout
        let shown = Array(plan.lanes.prefix(Self.mostLanes).enumerated())
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(shown, id: \.element.id) { i, lane in
                HStack(spacing: 6) {
                    AgentIcon(agent: lane.agent, size: 11)
                    Text(verbatim: lane.title).font(.system(size: 11)).foregroundStyle(Self.soft).lineLimit(1)
                        .frame(width: 112, alignment: .leading)
                    bars(plan, row: i)
                }
            }
            if plan.lanes.count > Self.mostLanes {
                Text("+\(plan.lanes.count - Self.mostLanes) more").font(.system(size: 11)).foregroundStyle(Self.faint)
            }
        }
    }

    private func bars(_ plan: ProjectLanesLayout, row: Int) -> some View {
        let whole = max(1, plan.end.timeIntervalSince(plan.start))
        let status = plan.ends.first { $0.row == row }?.status ?? .done
        let colour = status.reportColor
        return Canvas { ctx, size in
            let room = size.width - 10
            let x = { (d: Date) -> CGFloat in room * CGFloat(d.timeIntervalSince(plan.start) / whole) }
            let mid = size.height / 2
            ctx.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)), with: .color(Color.white.opacity(0.08)))
            var last: CGFloat = 0
            for b in plan.bars where b.row == row {
                let rect = CGRect(x: x(b.start), y: mid - 4, width: max(2, x(b.end) - x(b.start)), height: 8)
                ctx.fill(Path(roundedRect: rect, cornerRadius: 2.5), with: .color(tint.color.opacity(0.85)))
                last = max(last, rect.maxX)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: last - 1, y: mid - 4, width: 8, height: 8)), with: .color(colour))
        }
        .frame(height: 12)
    }

    private var rule: some View { Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1) }

    private var line: String {
        let s = report.stats
        var parts = [String(localized: "\(s.files) files"), "+\(s.adds) −\(s.dels)", String(localized: "\(s.commits) commits")]
        if s.checksPassed + s.checksFailed > 0 { parts.append("✓ \(s.checksPassed) ✗ \(s.checksFailed)") }
        parts.append(durationText(s.activeMs / 1000))
        return parts.joined(separator: " · ")
    }
}

/// The share card as a PNG, drawn when somebody takes it (the share sheet, the clipboard, a file).
struct ProjectReportPicture: Transferable, Sendable {
    let report: ProjectReport
    let name: String
    let tint: ProjectTint

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { (picture: ProjectReportPicture) in try await picture.png() }
            .suggestedFileName("leash-report.png")
    }

    @MainActor func image() -> PlatformImage? {
        let renderer = ImageRenderer(content: ProjectReportShareCard(report: report, name: name, tint: tint))
        #if os(iOS)
        renderer.scale = 3
        return renderer.uiImage
        #else
        guard let cg = bitmap(renderer) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
        #endif
    }

    @MainActor func png() throws -> Data {
        #if os(iOS)
        let data = image()?.pngData()
        #else
        let renderer = ImageRenderer(content: ProjectReportShareCard(report: report, name: name, tint: tint))
        let data = bitmap(renderer).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
        #endif
        guard let data else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    #if os(macOS)
    /// The colours are AppKit's dynamic ones: they follow the drawing appearance, not the view's colour scheme.
    @MainActor private func bitmap(_ renderer: ImageRenderer<ProjectReportShareCard>) -> CGImage? {
        renderer.scale = 2
        guard let dark = NSAppearance(named: .darkAqua) else { return renderer.cgImage }
        var cg: CGImage?
        dark.performAsCurrentDrawingAppearance { cg = renderer.cgImage }
        return cg
    }
    #endif
}
