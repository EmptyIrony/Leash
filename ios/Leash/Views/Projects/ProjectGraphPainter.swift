import SwiftUI

/// What just happened in a graph, played once: a new task's branch grows out of the trunk, a done one's bends back, a new
/// report rings the trunk's head, and the last task done sends one glint along the trunk.
struct ProjectGraphEvents: Equatable {
    var grown: [String: Date] = [:]
    var merged: [String: Date] = [:]
    var reported: Date?
    var finished: Date?

    static let drawTime: Double = 0.7
    var isEmpty: Bool { grown.isEmpty && merged.isEmpty && reported == nil && finished == nil }
}

/// Paints a DispatchGraphLayout: rails first, then the work on them, the trunk, the heads and what moves.
struct ProjectGraphPainter {
    let project: Project
    let tasks: [String: ProjectTask]
    let layout: DispatchGraphLayout
    let now: Date
    let events: ProjectGraphEvents
    /// Pulses, halos and events; off, the same graph stands still.
    let live: Bool
    let reduceMotion: Bool
    /// Only this task's branch (what the pointer or the finger picked).
    let only: String?

    private var m: DispatchGraphLayout.Metrics { layout.metrics }
    private var phase: Double { Shimmer.phase(at: now) }
    private var r: CGFloat { m.headRadius }
    private var isHero: Bool { m.hasTicks }

    func paint(_ ctx: GraphicsContext) {
        let branches = layout.branches.filter { only == nil || $0.id == only }
        if only == nil { paintTicks(ctx) }
        for b in branches { rail(ctx, b) }
        for b in branches { work(ctx, b) }
        paintTrunk(ctx)
        for b in branches { forkAndMerge(ctx, b) }
        paintTrunkHead(ctx)
        for b in branches { head(ctx, b) }
    }

    // MARK: branches

    private func rail(_ ctx: GraphicsContext, _ b: DispatchGraphLayout.Branch) {
        guard !b.folded, let t = tasks[b.id] else { return }
        let ink = GraphicsContext.Shading.color(Theme.textTertiary.opacity(0.5))
        let style = StrokeStyle(lineWidth: m.railWidth, dash: t.handoff == nil ? [] : [3, 2])
        var rise = Path()
        if b.entersAtEdge {
            rise.move(to: CGPoint(x: b.railStart, y: b.y))
        } else {
            let mid = b.fork + b.elbow / 2
            rise.move(to: CGPoint(x: b.fork, y: layout.trunkY))
            rise.addCurve(to: CGPoint(x: b.railStart, y: b.y), control1: CGPoint(x: mid, y: layout.trunkY), control2: CGPoint(x: mid, y: b.y))
        }
        rise.addLine(to: CGPoint(x: max(b.railStart, b.merges ? b.railEnd : b.railEnd - r), y: b.y))
        let grown = progress(events.grown[b.id])
        ctx.stroke(grown < 1 ? rise.trimmedPath(from: 0, to: grown) : rise, with: ink, style: style)

        guard b.merges else { return }
        let mid = b.railEnd + b.elbow / 2
        var bend = Path()
        bend.move(to: CGPoint(x: b.railEnd, y: b.y))
        bend.addCurve(to: CGPoint(x: b.head, y: layout.trunkY), control1: CGPoint(x: mid, y: b.y), control2: CGPoint(x: mid, y: layout.trunkY))
        let merged = progress(events.merged[b.id])
        ctx.stroke(merged < 1 ? bend.trimmedPath(from: 0, to: merged) : bend, with: ink, style: style)
    }

    private func work(_ ctx: GraphicsContext, _ b: DispatchGraphLayout.Branch) {
        var ctx = ctx
        ctx.opacity = progress(events.grown[b.id])
        let half = m.spanWidth / 2
        // one path, so stretches that touch do not darken each other
        var past = Path()
        for bar in b.bars where !bar.live {
            past.addRoundedRect(in: CGRect(x: bar.x0, y: b.y - half, width: bar.x1 - bar.x0, height: m.spanWidth), cornerSize: CGSize(width: half, height: half))
        }
        ctx.fill(past, with: .color(Theme.textSecondary.opacity(0.55)))
        for bar in b.bars where bar.live {
            let rect = CGRect(x: bar.x0, y: b.y - half, width: bar.x1 - bar.x0, height: m.spanWidth)
            ctx.fill(Path(roundedRect: rect, cornerRadius: half),
                     with: .linearGradient(Gradient(colors: [Theme.textSecondary.opacity(0.55), Theme.running]),
                                           startPoint: CGPoint(x: bar.x0, y: b.y), endPoint: CGPoint(x: bar.x1, y: b.y)))
        }
        if live, tasks[b.id]?.status == .working, tasks[b.id]?.running == true {
            pulse(ctx, y: b.y, from: b.railStart, to: b.head - r / 2, shift: 0.37 * Double(b.lane), size: m.spanWidth)
        }
    }

    /// A light that runs towards the head over the last third of the graph.
    private func pulse(_ ctx: GraphicsContext, y: CGFloat, from: CGFloat, to: CGFloat, shift: Double, size: CGFloat) {
        let start = max(from, to - 0.35 * (layout.axis.x1 - layout.axis.x0))
        guard to - start > size else { return }
        let p = (phase + shift).truncatingRemainder(dividingBy: 1)
        var ctx = ctx
        ctx.opacity *= sin(.pi * p)
        let at = CGPoint(x: start + (to - start) * CGFloat(p), y: y)
        ctx.fill(disc(at, size / 2), with: .color(Theme.running))
        ctx.fill(disc(at, size / 4), with: .color(.white.opacity(0.9)))
    }

    private func forkAndMerge(_ ctx: GraphicsContext, _ b: DispatchGraphLayout.Branch) {
        guard let t = tasks[b.id] else { return }
        if isHero, !b.entersAtEdge, !b.folded {
            ctx.fill(disc(CGPoint(x: b.fork, y: layout.trunkY), 2.5), with: .color(Theme.agentTint(for: t.agent)))
        }
        if b.merges {
            // it lands once the bend is there
            let landed = min(1, max(0, (progress(events.merged[b.id]) - 0.6) / 0.4))
            ctx.fill(disc(CGPoint(x: b.head, y: layout.trunkY), (isHero ? 2.5 : 1.5) * CGFloat(landed)), with: .color(Theme.success))
        }
    }

    // MARK: heads

    private func head(_ ctx: GraphicsContext, _ b: DispatchGraphLayout.Branch) {
        guard !b.merges, let t = tasks[b.id] else { return }
        let at = CGPoint(x: b.head, y: b.y)
        let color = t.statusStyle.color
        let waits = t.status == .waitingOnYou
        var ctx = ctx
        ctx.opacity = max(0, progress(events.grown[b.id]) * 2 - 1)

        if waits {
            if b.end - at.x > r + 2 {
                var gap = Path()
                gap.move(to: CGPoint(x: at.x + r + 2, y: b.y))
                gap.addLine(to: CGPoint(x: b.end, y: b.y))
                ctx.stroke(gap, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            halo(ctx, at, color, radius: r)
        } else if t.status == .working, t.running {
            glow(ctx, at, Theme.running, radius: r)
        }

        let stopped = t.wait?.reason == .stopped
        if isHero {
            ctx.fill(disc(at, r), with: .color(Theme.bgRaised))
            if waits, !stopped { ctx.fill(disc(at, r), with: .color(color.opacity(0.22))) }
            let ring = StrokeStyle(lineWidth: 2, dash: t.handoff == nil ? [] : [3, 2])
            ctx.stroke(disc(at, r - 1), with: .color(color), style: ring)
            if let icon = ctx.resolveSymbol(id: t.agent) { ctx.draw(icon, at: at) }
        } else if (waits && !stopped) || (t.status == .working && t.running) {
            ctx.fill(disc(at, r), with: .color(color))
        } else {
            ctx.fill(disc(at, r), with: .color(Theme.bgRaised))
            ctx.stroke(disc(at, r - 0.75), with: .color(color), lineWidth: 1.5)
        }
    }

    private func glow(_ ctx: GraphicsContext, _ at: CGPoint, _ color: Color, radius: CGFloat) {
        guard !reduceMotion else { return }
        let reach = radius * 2.4
        ctx.fill(disc(at, reach), with: .radialGradient(Gradient(colors: [color.opacity(0.35), color.opacity(0)]), center: at, startRadius: 0, endRadius: reach))
    }

    /// The one thing that asks for attention: a ring that grows and fades. Reduce Motion gets a second, fixed ring.
    private func halo(_ ctx: GraphicsContext, _ at: CGPoint, _ color: Color, radius: CGFloat) {
        if reduceMotion {
            ctx.stroke(disc(at, radius + 3), with: .color(color), lineWidth: 1)
        } else if live {
            ctx.stroke(disc(at, radius * (1 + 1.6 * CGFloat(phase))), with: .color(color.opacity(0.6 * (1 - phase))), lineWidth: 1.5)
        }
    }

    // MARK: the trunk

    private func paintTrunk(_ ctx: GraphicsContext) {
        let y = layout.trunkY, axis = layout.axis
        var line = Path()
        line.move(to: CGPoint(x: axis.x0, y: y))
        line.addLine(to: CGPoint(x: axis.x1, y: y))
        ctx.stroke(line, with: .color(project.tint.color), style: StrokeStyle(lineWidth: m.trunkWidth, lineCap: .round))
        guard live else { return }
        if project.coordinator.running { pulse(ctx, y: y, from: axis.x0, to: axis.x1, shift: 0, size: m.trunkWidth + 1) }
        if let done = events.finished {
            let band = Shimmer.band(span: axis.x1 - axis.x0, phase: min(1, max(0, now.timeIntervalSince(done) / Shimmer.period)))
            let from = axis.x0 + band.lead
            ctx.stroke(line, with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(0.95), .white.opacity(0)]),
                                                   startPoint: CGPoint(x: from, y: y), endPoint: CGPoint(x: from + band.width, y: y)),
                       style: StrokeStyle(lineWidth: m.trunkWidth, lineCap: .round))
        }
    }

    private func paintTrunkHead(_ ctx: GraphicsContext) {
        let at = CGPoint(x: layout.axis.x1, y: layout.trunkY)
        let radius = r / 1.5
        let c = project.coordinator
        if c.pending > 0 {
            halo(ctx, at, Theme.attention, radius: radius)
        } else if c.running {
            glow(ctx, at, project.tint.color, radius: radius)
        }
        if live, let new = events.reported {
            let p = min(1, max(0, now.timeIntervalSince(new) / Shimmer.period))
            ctx.stroke(disc(at, radius * (1 + 2.4 * CGFloat(p))), with: .color(project.tint.color.opacity(0.7 * (1 - p))), lineWidth: 1.5)
        }
        ctx.fill(disc(at, radius), with: .color(c.pending > 0 ? Theme.attention : project.tint.color))
    }

    /// Marks under the trunk; a label that would touch another is left out with its mark.
    private func paintTicks(_ ctx: GraphicsContext) {
        let top = layout.trunkY + 7
        var used: [ClosedRange<CGFloat>] = []
        let inOrder: [Double] = [0, 86_400, 3600, 600, 21_600, 60]
        for tick in layout.ticks.sorted(by: { (inOrder.firstIndex(of: $0.age) ?? 9) < (inOrder.firstIndex(of: $1.age) ?? 9) }) {
            let label = ctx.resolve(Text(verbatim: Self.tickLabels[tick.age] ?? "").font(Theme.monoSmall).foregroundStyle(Theme.textTertiary))
            let width = label.measure(in: CGSize(width: 200, height: 40)).width
            let span = (tick.x - width / 2 - 4)...(tick.x + width / 2 + 4)
            guard !used.contains(where: { $0.overlaps(span) }) else { continue }
            used.append(span)
            var mark = Path()
            mark.move(to: CGPoint(x: tick.x, y: top))
            mark.addLine(to: CGPoint(x: tick.x, y: top + 3))
            ctx.stroke(mark, with: .color(Theme.textTertiary), lineWidth: 1)
            ctx.draw(label, at: CGPoint(x: tick.x, y: top + 5), anchor: .top)
        }
    }

    private static let tickLabels: [Double: String] = {
        var labels: [Double: String] = [0: String(localized: "now")]
        for age: Double in [60, 600, 3600, 21_600, 86_400] {
            labels[age] = Duration.seconds(age).formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 1))
        }
        return labels
    }()

    // MARK: helpers

    private func disc(_ at: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2))
    }

    /// How far something that began then has drawn itself in, eased like Motion.draw.
    private func progress(_ began: Date?) -> Double {
        guard live, let began else { return 1 }
        let left = 1 - min(1, max(0, now.timeIntervalSince(began) / ProjectGraphEvents.drawTime))
        return 1 - left * left * left
    }
}
