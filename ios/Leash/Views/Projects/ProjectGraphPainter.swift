import SwiftUI

/// Short-lived graph transitions: a new strand growing out of the trunk, a finished strand settling into its trunk
/// mark, and existing strands gliding up smoothly when a new task takes lane 0.
struct ProjectGraphEvents: Equatable {
    struct Shift: Equatable { let fromY: CGFloat; let at: Date }

    var grown: [String: Date] = [:]
    var shifted: [String: Shift] = [:]
    var finished: [String: Date] = [:]

    static let drawTime: Double = 0.7
    static let shiftTime: Double = 0.34
    var isEmpty: Bool { grown.isEmpty && shifted.isEmpty && finished.isEmpty }

    mutating func prune(at now: Date) {
        grown = grown.filter { now.timeIntervalSince($0.value) < Self.drawTime }
        shifted = shifted.filter { now.timeIntervalSince($0.value.at) < Self.shiftTime }
        finished = finished.filter { now.timeIntervalSince($0.value) < Self.drawTime }
    }
}

/// Paints a `DispatchGraphLayout` with constant-width flowing Bézier strands, seamless trunk-to-work brightening,
/// gentle breath-like pauses, quiet trunk done marks, and collision-free clock labels.
struct ProjectGraphPainter {
    let project: Project
    let tasks: [String: ProjectTask]
    let layout: DispatchGraphLayout
    let stops: [String: [Gradient.Stop]]
    let now: Date
    let events: ProjectGraphEvents
    let live, reduceMotion, dark, highContrast, differentiateWithoutColor: Bool
    let focused: String?
    /// When true, running heads' breathing ring/disc is painted by the GPU overlay layer instead of the static canvas.
    var omitBreathingHeads = false

    private var m: DispatchGraphLayout.Metrics { layout.metrics }
    private var isHero: Bool { m.hasTicks }
    private var cardSurface: Color {
        #if os(macOS)
        Theme.bgRaised
        #else
        Color(paletteHex: dark ? 0x11131B : 0xFFFFFF)
        #endif
    }

    func paint(_ ctx: GraphicsContext) {
        if isHero { paintGrid(ctx) }
        paintTrunk(ctx)
        paintDoneMarks(ctx)
        for b in layout.branches.reversed() { paintBranch(ctx, b) }
        if isHero { paintTicks(ctx) }
    }

    // MARK: - Grid, trunk & finished marks

    private func paintGrid(_ ctx: GraphicsContext) {
        let color = Theme.hairline.opacity(highContrast ? 1.0 : 0.78)
        let nowColor = Theme.textTertiary.opacity(highContrast ? 0.36 : 0.24)
        for tick in layout.ticks where tick.kind != .earlier && tick.x > layout.axis.x0 + 2 {
            var line = Path()
            line.move(to: CGPoint(x: tick.x, y: 4))
            line.addLine(to: CGPoint(x: tick.x, y: layout.trunkY))
            let isNow = tick.kind == .now
            ctx.stroke(line, with: .color(isNow ? nowColor : color), style: StrokeStyle(lineWidth: 0.75, dash: isNow ? [] : [2, 3.5]))
        }
    }

    private func paintTrunk(_ ctx: GraphicsContext) {
        let y = layout.trunkY, axis = layout.axis
        let op = (dark ? 0.34 : 0.42) + (highContrast ? 0.14 : 0)
        if let sx = axis.splitX {
            var a = Path(); a.move(to: CGPoint(x: axis.x0, y: y)); a.addLine(to: CGPoint(x: max(axis.x0, sx - 4), y: y))
            ctx.stroke(a, with: .color(Theme.textTertiary.opacity(op * 0.72)), style: StrokeStyle(lineWidth: m.trunkWidth, lineCap: .round, dash: [2, 3]))
            var b = Path(); b.move(to: CGPoint(x: min(axis.x1, sx + 2), y: y)); b.addLine(to: CGPoint(x: axis.x1, y: y))
            ctx.stroke(b, with: .color(Theme.textTertiary.opacity(op)), style: StrokeStyle(lineWidth: m.trunkWidth, lineCap: .round))
        } else {
            var line = Path(); line.move(to: CGPoint(x: axis.x0, y: y)); line.addLine(to: CGPoint(x: axis.x1, y: y))
            ctx.stroke(line, with: .color(Theme.textTertiary.opacity(op)), style: StrokeStyle(lineWidth: m.trunkWidth, lineCap: .round))
        }
        let capCol = project.coordinator.pending > 0 ? Theme.attention : Theme.textTertiary.opacity(op + 0.12)
        ctx.fill(disc(CGPoint(x: axis.x1, y: y), isHero ? 2.4 : 1.75), with: .color(capCol))
    }

    private func paintDoneMarks(_ ctx: GraphicsContext) {
        let y = layout.trunkY, strokeCol = Theme.textTertiary.opacity(highContrast ? 0.85 : 0.65)
        for mark in layout.doneMarks {
            var mctx = ctx
            mctx.opacity = mark.taskIds.compactMap { events.finished[$0] }.map { easeProgress($0, duration: ProjectGraphEvents.drawTime) }.min() ?? 1
            if !isHero || mark.count == 1 {
                let r: CGFloat = isHero ? 4.2 : (mark.count > 1 ? 2.4 : 1.8)
                mctx.fill(disc(CGPoint(x: mark.x, y: y), r), with: .color(cardSurface))
                mctx.stroke(disc(CGPoint(x: mark.x, y: y), r), with: .color(strokeCol), lineWidth: isHero ? 1.2 : 1.1)
            } else {
                let pill = Path(roundedRect: CGRect(x: mark.x - 11, y: y - 6.75, width: 22, height: 13.5), cornerRadius: 6.75)
                mctx.fill(pill, with: .color(cardSurface))
                mctx.stroke(pill, with: .color(strokeCol), lineWidth: 1.1)
                let label = mctx.resolve(Text(verbatim: "✓\(mark.count)").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Theme.textTertiary))
                mctx.draw(label, at: CGPoint(x: mark.x, y: y), anchor: .center)
            }
        }
    }

    // MARK: - Strands & heads

    private func paintBranch(_ ctx: GraphicsContext, _ b: DispatchGraphLayout.Branch) {
        guard let t = tasks[b.id] else { return }
        let selected = focused == b.id, dimmed = focused != nil && !selected
        let y = animatedY(for: b), grown = easeProgress(events.grown[b.id], duration: ProjectGraphEvents.drawTime)
        let endX = max(b.land, b.head - m.headRadius + 0.5)

        var path = Path()
        if b.entersAtEdge {
            path.move(to: CGPoint(x: layout.axis.x0, y: y)); path.addLine(to: CGPoint(x: endX, y: y))
        } else {
            let run = max(0, b.land - b.fork)
            path.move(to: CGPoint(x: b.fork, y: layout.trunkY))
            path.addCurve(to: CGPoint(x: b.land, y: y),
                          control1: CGPoint(x: b.fork + run * DispatchGraphLayout.Branch.c1Frac, y: layout.trunkY),
                          control2: CGPoint(x: b.land - run * DispatchGraphLayout.Branch.c2Frac, y: y))
            if endX > b.land + 0.5 { path.addLine(to: CGPoint(x: endX, y: y)) }
        }

        let gradStart = b.entersAtEdge ? layout.axis.x0 : b.fork
        let gradStops = stops[b.id] ?? Self.makeStops(task: t, branch: b, axis: layout.axis, dark: dark,
                                                      highContrast: highContrast, dimmed: dimmed, selected: selected)
        ctx.stroke(grown < 1 ? path.trimmedPath(from: 0, to: grown) : path,
                   with: .linearGradient(Gradient(stops: gradStops), startPoint: CGPoint(x: gradStart, y: 0), endPoint: CGPoint(x: max(gradStart + 1, endX), y: 0)),
                   style: StrokeStyle(lineWidth: m.strandWidth, lineCap: .round, lineJoin: .round))

        let headAlpha = max(0, min(1, grown * 2.5 - 1.5)) * (dimmed ? (highContrast ? 0.60 : 0.50) : 1.0)
        guard headAlpha > 0.01 else { return }
        var hctx = ctx; hctx.opacity = headAlpha
        paintStatusTail(hctx, b, task: t, y: y)
        paintHead(hctx, b, task: t, y: y, selected: selected)
    }

    private func paintStatusTail(_ ctx: GraphicsContext, _ b: DispatchGraphLayout.Branch, task t: ProjectTask, y: CGFloat) {
        if t.status == .waitingOnYou {
            let col = t.statusColor
            let start = b.head + m.headRadius + (isHero ? 2.5 : 1.6)
            let end = isHero ? (layout.axis.x1 - 7.5) : (layout.axis.x1 - 2.6)
            if end - start >= (isHero ? 2.5 : 1.2) {
                var dash = Path(); dash.move(to: CGPoint(x: start, y: y)); dash.addLine(to: CGPoint(x: end, y: y))
                let pat: [CGFloat] = !isHero
                    ? ((end - start < 6) ? [1.6, 1.8] : [2.4, 2.6])
                    : ((end - start < 11) ? [2.0, 2.5] : [3.0, 3.5])
                ctx.stroke(dash, with: .color(col.opacity(0.95)), style: StrokeStyle(lineWidth: isHero ? 1.5 : 1.35, lineCap: .round, dash: pat))
            }
            if isHero, let sym = ctx.resolveSymbol(id: "wait:" + (t.wait?.reason.rawValue ?? "default")) {
                ctx.draw(sym, at: CGPoint(x: layout.axis.x1, y: y))
            } else if !isHero {
                ctx.fill(disc(CGPoint(x: layout.axis.x1, y: y), 1.9), with: .color(col))
            }
        } else if isHero, t.status == .readyForReview, layout.axis.x1 - (b.head + m.headRadius) >= 13,
                  let chk = ctx.resolveSymbol(id: "review:check") {
            ctx.draw(chk, at: CGPoint(x: b.head + m.headRadius + 6.5, y: y))
        }
    }

    private func paintHead(_ ctx: GraphicsContext, _ b: DispatchGraphLayout.Branch, task t: ProjectTask, y: CGFloat, selected: Bool) {
        let at = CGPoint(x: b.head, y: y), r = m.headRadius, col = t.statusColor
        let waits = t.status == .waitingOnYou, working = t.status == .working && t.running
        let breath = (live && working && !reduceMotion)
            ? 0.86 + 0.14 * (0.5 + 0.5 * sin(now.timeIntervalSinceReferenceDate * 2.4 + Double(b.lane) * 0.9)) : 1.0
        let strength = (selected ? 1.0 : Self.workStrength(t.status, highContrast: highContrast)) * breath

        if isHero {
            ctx.fill(disc(at, r), with: .color(cardSurface))
            if waits { ctx.fill(disc(at, r), with: .color(col.opacity(dark ? 0.20 : 0.14))) }
            if !(omitBreathingHeads && working) {
                let rw: CGFloat = (waits || selected || differentiateWithoutColor) ? 1.85 : 1.4
                ctx.stroke(disc(at, r - rw / 2), with: .color(col.opacity(strength)), style: StrokeStyle(lineWidth: rw, dash: t.handoff == nil ? [] : [2.5, 2]))
            }
            if let icon = ctx.resolveSymbol(id: "agent:" + t.agent) { ctx.draw(icon, at: at) }
        } else if waits {
            ctx.fill(disc(at, r + 0.9), with: .color(cardSurface))
            ctx.fill(disc(at, r), with: .color(col.opacity(dark ? 0.26 : 0.18)))
            ctx.stroke(disc(at, r - 0.7), with: .color(col.opacity(strength)), lineWidth: 1.4)
        } else if working {
            ctx.fill(disc(at, r + 0.9), with: .color(cardSurface))
            if !omitBreathingHeads { ctx.fill(disc(at, r), with: .color(col.opacity(strength))) }
        } else {
            ctx.fill(disc(at, r + 0.9), with: .color(cardSurface))
            ctx.stroke(disc(at, r - 0.65), with: .color(col.opacity(strength)), lineWidth: 1.3)
        }
    }

    private func paintTicks(_ ctx: GraphicsContext) {
        let top = layout.trunkY + 3
        var used: [ClosedRange<CGFloat>] = []
        for tick in layout.ticks.sorted(by: { $0.priority < $1.priority }) {
            let isNow = tick.kind == .now
            let label = ctx.resolve(Text(verbatim: Self.tickLabel(tick.kind))
                .font(.system(size: 11, weight: isNow ? .medium : .regular).monospacedDigit())
                .foregroundStyle(isNow ? Theme.textSecondary : Theme.textTertiary))
            let w = label.measure(in: CGSize(width: 140, height: 24)).width
            let anchor: UnitPoint = isNow ? .topTrailing : (tick.x <= layout.axis.x0 + 4 ? .topLeading : .top)
            let minX = anchor == .topLeading ? tick.x : (anchor == .topTrailing ? tick.x - w : tick.x - w / 2)
            guard minX >= 0 else { continue }
            let span = (minX - 3)...(minX + w + 3)
            guard !used.contains(where: { $0.overlaps(span) }) else { continue }
            used.append(span)
            if tick.kind != .earlier {
                var mark = Path(); mark.move(to: CGPoint(x: tick.x, y: top)); mark.addLine(to: CGPoint(x: tick.x, y: top + 3))
                ctx.stroke(mark, with: .color(Theme.textTertiary.opacity(0.45)), lineWidth: 0.9)
            }
            ctx.draw(label, at: CGPoint(x: tick.x, y: top + 5), anchor: anchor)
        }
    }

    static func tickLabel(_ kind: DispatchGraphLayout.Tick.Kind) -> String {
        switch kind {
        case .now: String(localized: "now")
        case .earlier: String(localized: "Earlier")
        case .clock(let date): date.formatted(date: .omitted, time: .shortened)
        }
    }

    // MARK: - Smooth longitudinal colour stops (cached in ProjectGraphCache)

    static func workStrength(_ s: ProjectTaskStatus, highContrast: Bool) -> Double {
        let boost = highContrast ? 0.12 : 0
        switch s {
        case .waitingOnYou: return 1.0
        case .working: return min(1, 0.82 + boost)
        case .readyForReview: return min(1, 0.64 + boost)
        case .done: return min(1, 0.40 + boost)
        }
    }

    /// 6 pt fork fade-in -> seamless trunk-grey-to-agent climb reaching full strength at `trueStartX` -> gentle
    /// breath-like pauses, blending softly across agent hand-overs when `task.earlier` records prior stretches.
    static func makeStops(task: ProjectTask, branch b: DispatchGraphLayout.Branch, axis: DispatchGraphLayout.Axis,
                          dark: Bool, highContrast: Bool, dimmed: Bool, selected: Bool) -> [Gradient.Stop] {
        let xStart = b.entersAtEdge ? axis.x0 : b.fork, xEnd = max(xStart + 1, max(b.land, b.head - 4))
        let dimMult = dimmed ? (highContrast ? 0.60 : 0.50) : 1.0
        let trunkOp = ((dark ? 0.34 : 0.42) + (highContrast ? 0.12 : 0)) * dimMult
        let fullOp = (selected ? 1.0 : workStrength(task.status, highContrast: highContrast)) * dimMult
        let pauseFloor = fullOp * (highContrast ? 0.54 : 0.48), fadePx: CGFloat = 22
        let trunkRGB = paletteRGB(LeashPalette.textTertiary, dark: dark)
        let colorAt = makeAgentColorSampler(task: task, axis: axis, xStart: xStart, xEnd: xEnd, dark: dark)
        let gaps: [(x0: CGFloat, x1: CGFloat, w: CGFloat)] = b.spans.count < 2 ? [] : (0..<(b.spans.count - 1)).compactMap { i in
            let w = b.spans[i + 1].x0 - b.spans[i].x1
            return w > 0 ? (b.spans[i].x1, b.spans[i + 1].x0, w) : nil
        }

        func breathOp(_ x: CGFloat) -> Double {
            for g in gaps {
                let margin = min(fadePx, g.w * 0.5 + 8)
                guard x >= g.x0 - margin, x <= g.x1 + margin else { continue }
                let minOp = fullOp - (fullOp - pauseFloor) * min(1.0, Double(g.w / (fadePx * 2)))
                let dist = abs(x - (g.x0 + g.x1) * 0.5) / max(1, g.w * 0.5 + margin)
                return fullOp - (fullOp - minOp) * (1 - smoothstep(Double(dist)))
            }
            return fullOp
        }

        return (0...48).map { i in
            let frac = CGFloat(i) / 48, x = xStart + (xEnd - xStart) * frac
            let agentRGB = colorAt(x)
            let color: Color
            if b.entersAtEdge {
                let edge = x - xStart < 34 ? smoothstep(Double((x - xStart) / 34)) : 1.0
                let firstX = b.spans.first?.x0 ?? xEnd
                let op = x < firstX ? pauseFloor + (fullOp - pauseFloor) * smoothstep(Double((x - (firstX - fadePx)) / fadePx)) : breathOp(x)
                color = agentRGB.color(opacity: op * edge)
            } else {
                let forkFade = x - xStart < 6 ? smoothstep(Double((x - xStart) / 6)) : 1.0
                let climbEnd = max(xStart + 8, b.trueStartX)
                if x <= climbEnd {
                    let u = smoothstep(Double((x - xStart) / (climbEnd - xStart)))
                    color = trunkRGB.blended(to: agentRGB, t: u).color(opacity: (trunkOp + (fullOp - trunkOp) * u) * forkFade)
                } else {
                    color = agentRGB.color(opacity: breathOp(x) * forkFade)
                }
            }
            return Gradient.Stop(color: color, location: Double(frac))
        }
    }

    private struct RGB {
        let r, g, b: Double
        func blended(to o: RGB, t: Double) -> RGB { RGB(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t) }
        func color(opacity: Double) -> Color { Color(.sRGB, red: r, green: g, blue: b, opacity: opacity) }
    }

    private static func makeAgentColorSampler(task: ProjectTask, axis: DispatchGraphLayout.Axis,
                                              xStart: CGFloat, xEnd: CGFloat, dark: Bool) -> (CGFloat) -> RGB {
        var stretches: [(agent: String, endMs: Double?)] = []
        for past in task.earlier.sorted(by: { $0.until < $1.until }) where past.until > axis.startMs {
            if stretches.last?.agent == past.agent {
                stretches[stretches.count - 1].endMs = past.until
            } else {
                stretches.append((past.agent, past.until))
            }
        }
        if stretches.last?.agent == task.agent {
            stretches[stretches.count - 1].endMs = nil
        } else {
            stretches.append((task.agent, nil))
        }
        let rgbs = stretches.map { paletteRGB(agentPalette($0.agent), dark: dark) }
        guard rgbs.count > 1 else {
            let single = rgbs[0]
            return { _ in single }
        }
        let cuts: [CGFloat] = stretches.dropLast().compactMap { $0.endMs.map { min(axis.x(ms: $0), xEnd) } }
        let baseHalf = min(14, max(4, (xEnd - xStart) * 0.08))
        let halfWidths: [CGFloat] = cuts.indices.map { i in
            let left = i > 0 ? (cuts[i] - cuts[i - 1]) * 0.5 : .infinity
            let right = i + 1 < cuts.count ? (cuts[i + 1] - cuts[i]) * 0.5 : .infinity
            return min(baseHalf, left, right)
        }
        return { x in
            var cur = rgbs[0]
            for i in cuts.indices {
                let cx = cuts[i], hw = halfWidths[i], next = rgbs[i + 1]
                if hw <= 0.5 {
                    if x >= cx { cur = next } else { break }
                } else if x >= cx + hw {
                    cur = next
                } else if x > cx - hw {
                    return cur.blended(to: next, t: smoothstep(Double((x - (cx - hw)) / (2 * hw))))
                } else {
                    break
                }
            }
            return cur
        }
    }

    private static func paletteRGB(_ p: PaletteColor, dark: Bool) -> RGB {
        let h = dark ? p.dark : p.light
        return RGB(r: Double((h >> 16) & 0xFF) / 255, g: Double((h >> 8) & 0xFF) / 255, b: Double(h & 0xFF) / 255)
    }

    static func agentPalette(_ agent: String) -> PaletteColor {
        switch agent {
        case "claude": LeashPalette.agentClaude
        case "codex": LeashPalette.agentCodex
        case "agy": LeashPalette.agentAgy
        default: LeashPalette.accent
        }
    }

    private static func smoothstep(_ t: Double) -> Double { let c = min(1, max(0, t)); return c * c * (3 - 2 * c) }
    private func animatedY(for b: DispatchGraphLayout.Branch) -> CGFloat {
        guard live, !reduceMotion, let sh = events.shifted[b.id] else { return b.y }
        return sh.fromY + (b.y - sh.fromY) * CGFloat(easeProgress(sh.at, duration: ProjectGraphEvents.shiftTime))
    }
    private func easeProgress(_ began: Date?, duration: Double) -> Double {
        guard live, !reduceMotion, let began else { return 1 }
        let left = 1 - min(1, max(0, now.timeIntervalSince(began) / duration))
        return 1 - left * left * left
    }
    private func disc(_ at: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2))
    }
}
