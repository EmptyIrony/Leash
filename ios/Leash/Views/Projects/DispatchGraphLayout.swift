import CoreGraphics
import Foundation

/// Where everything in a dispatch graph goes: a quiet coordinator trunk along the bottom, up to six open task strands
/// fanning softly upward (newest nearest the trunk, oldest on top), and quiet marks on the trunk for finished tasks.
/// Pure: the same tasks, `now`, calendar and size always give the same layout.
struct DispatchGraphLayout: Equatable {
    struct Metrics: Equatable {
        let maxLanes: Int
        let leading, trunkWidth, strandWidth, headRadius, lanePitch, trunkGap, topPad, axisHeight: CGFloat
        let hasTicks, hasIcons: Bool

        static let compact = Metrics(maxLanes: 4, leading: 3, trunkWidth: 1.25, strandWidth: 2.0, headRadius: 3.0,
                                     lanePitch: 7.5, trunkGap: 8.0, topPad: 5.0, axisHeight: 5.0, hasTicks: false, hasIcons: false)
        static let hero = Metrics(maxLanes: 6, leading: 4, trunkWidth: 1.5, strandWidth: 2.65, headRadius: 7.0,
                                  lanePitch: 16.0, trunkGap: 16.0, topPad: 11.0, axisHeight: 22.0, hasTicks: true, hasIcons: true)

        static let compactHeight: CGFloat = 44
        static func heroHeight(lanes: Int) -> CGFloat {
            hero.topPad + CGFloat(max(0, lanes - 1)) * hero.lanePitch + hero.trunkGap + hero.axisHeight
        }

        func pitch(lanes: Int) -> CGFloat { hasTicks ? lanePitch : min(10, max(6.5, 28 / CGFloat(max(1, lanes)))) }
        func gap(lanes: Int) -> CGFloat { hasTicks ? trunkGap : min(11, max(7.5, 28 / CGFloat(max(1, lanes)))) }
    }

    struct Axis: Equatable {
        let x0, x1: CGFloat
        let startMs, endMs: Double
        /// When set, `[startMs, splitMs]` is compressed into the left `compressedShare` of the axis.
        let splitMs: Double?
        let compressedShare: CGFloat

        var splitX: CGFloat? { splitMs == nil ? nil : x0 + (x1 - x0) * compressedShare }

        func x(ms: Double) -> CGFloat {
            let clamped = min(max(ms, startMs), endMs)
            guard let sp = splitMs else {
                return x0 + CGFloat((clamped - startMs) / max(1000, endMs - startMs)) * (x1 - x0)
            }
            let sx = x0 + (x1 - x0) * compressedShare
            if clamped <= sp { return x0 + CGFloat((clamped - startMs) / max(1000, sp - startMs)) * (sx - x0) }
            return sx + CGFloat((clamped - sp) / max(1000, endMs - sp)) * (x1 - sx)
        }
    }

    struct SpanRange: Equatable { let x0, x1: CGFloat; let live: Bool }

    /// One open task strand: peels softly off the trunk (`fork` → `land`) with asymmetric cubic Bézier handles, then
    /// runs horizontally to its head.
    struct Branch: Equatable, Identifiable {
        let id: String
        let lane: Int
        let y, fork, land, trueStartX, head, end: CGFloat
        let entersAtEdge: Bool
        let spans: [SpanRange]

        /// Asymmetric Bézier handle ratios: gentle takeoff, long lazy ease into the lane.
        static let c1Frac: CGFloat = 0.36
        static let c2Frac: CGFloat = 0.88

        func curvePoint(t: CGFloat, trunkY: CGFloat) -> CGPoint {
            let run = max(0, land - fork)
            let c1x = fork + run * Self.c1Frac, c2x = land - run * Self.c2Frac
            let u = 1 - t, u2 = u * u, t2 = t * t
            return CGPoint(
                x: u2 * u * fork + 3 * u2 * t * c1x + 3 * u * t2 * c2x + t2 * t * land,
                y: u2 * u * trunkY + 3 * u2 * t * trunkY + 3 * u * t2 * y + t2 * t * y
            )
        }
    }

    struct DoneMark: Equatable, Identifiable {
        let id: String
        let x: CGFloat
        let count: Int
        let taskIds: [String]
    }

    struct Tick: Equatable {
        enum Kind: Equatable { case earlier, clock(Date), now }
        let kind: Kind
        let x: CGFloat
        let priority: Int
    }

    let metrics: Metrics
    let axis: Axis
    let trunkY: CGFloat
    let lanes: Int
    let branches: [Branch]
    let doneMarks: [DoneMark]
    let ticks: [Tick]
    let hidden: Int

    static func make(tasks: [ProjectTask], now: Date, size: CGSize, metrics m: Metrics, calendar: Calendar = .current) -> DispatchGraphLayout {
        let plan = Plan(tasks: tasks, now: now, metrics: m)
        let nowMs = now.timeIntervalSince1970 * 1000
        let x0 = m.leading
        let x1 = max(x0 + 1, size.width - m.headRadius - (m.hasTicks ? 4 : 2))
        let topSpan = m.topPad + m.gap(lanes: plan.lanes) + CGFloat(max(0, plan.lanes - 1)) * m.pitch(lanes: plan.lanes)
        let trunkY = max(topSpan, size.height - m.axisHeight)
        let (axis, ticks) = makeAxis(plan: plan, nowMs: nowMs, x0: x0, x1: x1, metrics: m, width: size.width, calendar: calendar)
        let doneMarks = makeDoneMarks(plan.done, axis: axis, x0: x0, x1: x1, metrics: m)
        let rightmostDone = doneMarks.map { $0.x + ($0.count > 1 ? 13 : 6) }.max() ?? x0
        let branches = makeBranches(plan.open, axis: axis, nowMs: nowMs, trunkY: trunkY,
                                    x0: x0, x1: x1, rightmostDone: rightmostDone, width: size.width, metrics: m)
        return DispatchGraphLayout(metrics: m, axis: axis, trunkY: trunkY, lanes: plan.lanes,
                                   branches: branches, doneMarks: doneMarks, ticks: ticks, hidden: plan.hidden)
    }

    static func lanes(tasks: [ProjectTask], now: Date, metrics: Metrics) -> Int { Plan(tasks: tasks, now: now, metrics: metrics).lanes }

    /// Nearest open strand under a tap or pointer.
    func branch(at p: CGPoint) -> Branch? {
        let reach = max(metrics.lanePitch * 0.85, 14), slack = metrics.headRadius + 8
        var best: (branch: Branch, dist: CGFloat)?
        for b in branches where p.x >= b.fork - slack && p.x <= b.end + slack {
            let d = abs(p.y - b.y)
            if d <= reach, best.map({ d < $0.dist }) ?? true { best = (b, d) }
        }
        return best?.branch
    }

    // MARK: - Axis (stepped windows, round clock ticks, honest compression)

    private static func makeAxis(plan: Plan, nowMs: Double, x0: CGFloat, x1: CGFloat,
                                 metrics m: Metrics, width: CGFloat, calendar: Calendar) -> (Axis, [Tick]) {
        let wide = width >= 520, dayMs = 24 * 3600_000.0
        let earliestMs = (plan.open + plan.done).map { min($0.createdAt, nowMs) }.min()
        func linear(_ winMs: Double, _ step: Int) -> (Axis, [Tick]) {
            let axis = Axis(x0: x0, x1: x1, startMs: nowMs - winMs, endMs: nowMs, splitMs: nil, compressedShare: 0)
            return (axis, m.hasTicks ? linearTicks(axis: axis, stepMinutes: step, calendar: calendar) : [])
        }
        guard let earliestMs else { return linear(3600_000, wide ? 15 : 30) }
        let totalSpan = max(0, nowMs - earliestMs)
        if plan.open.isEmpty || totalSpan <= 85 * 60_000 {
            let (w, s) = steppedWindow(spanMs: min(totalSpan, dayMs), wide: wide)
            return linear(w, s)
        }
        let recentStarts = plan.open.flatMap(\.spans).map { min($0.start, nowMs) }.filter { $0 >= nowMs - 2 * 3600_000 }
        if plan.done.isEmpty, let rMin = recentStarts.min(), nowMs - rMin <= 95 * 60_000, rMin - earliestMs >= 2.5 * 3600_000 {
            let (w, s) = steppedWindow(spanMs: nowMs - rMin, wide: wide)
            return linear(w, s)
        }
        if let openFirst = plan.open.map({ min($0.createdAt, nowMs) }).min(), !plan.done.isEmpty, nowMs - openFirst <= 3.5 * 3600_000 {
            let splitMs = floorMs(openFirst, stepMinutes: 60, calendar: calendar)
            if splitMs > earliestMs, plan.done.contains(where: { min($0.statusAt, nowMs) <= splitMs }) {
                let startMs = max(nowMs - dayMs, floorMs(earliestMs - 30 * 60_000, stepMinutes: 60, calendar: calendar))
                let axis = Axis(x0: x0, x1: x1, startMs: startMs, endMs: nowMs, splitMs: splitMs, compressedShare: wide ? 0.20 : 0.21)
                return (axis, m.hasTicks ? splitTicks(axis: axis, wide: wide, calendar: calendar) : [])
            }
        }
        let (w, s) = steppedWindow(spanMs: min(totalSpan, dayMs), wide: wide)
        return linear(w, s)
    }

    private static func steppedWindow(spanMs: Double, wide: Bool) -> (Double, Int) {
        let m = spanMs / 60_000
        if m <= 8 { return (10 * 60_000, 5) }
        if m <= 24 { return (30 * 60_000, 10) }
        if m <= 52 { return (60 * 60_000, 15) }
        if m <= 105 { return (120 * 60_000, 30) }
        if m <= 210 { return (240 * 60_000, 60) }
        if m <= 420 { return (480 * 60_000, wide ? 120 : 180) }
        return (24 * 3600_000, wide ? 240 : 360)
    }

    private static func floorMs(_ ms: Double, stepMinutes: Int, calendar: Calendar) -> Double {
        let d = Date(timeIntervalSince1970: ms / 1000)
        var c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        let floored = (((c.hour ?? 0) * 60 + (c.minute ?? 0)) / stepMinutes) * stepMinutes
        c.hour = floored / 60; c.minute = floored % 60; c.second = 0
        return (calendar.date(from: c) ?? d).timeIntervalSince1970 * 1000
    }

    private static func linearTicks(axis: Axis, stepMinutes: Int, calendar: Calendar) -> [Tick] {
        var out = [Tick(kind: .now, x: axis.x1, priority: 0)]
        let stepMs = Double(stepMinutes) * 60_000
        var cur = floorMs(axis.startMs, stepMinutes: stepMinutes, calendar: calendar)
        if cur < axis.startMs - 1 { cur += stepMs }
        var p = 2
        while cur < axis.endMs - stepMs * 0.25 {
            out.append(Tick(kind: .clock(Date(timeIntervalSince1970: cur / 1000)), x: axis.x(ms: cur), priority: p))
            cur += stepMs; p += 1
        }
        return out
    }

    private static func splitTicks(axis: Axis, wide: Bool, calendar: Calendar) -> [Tick] {
        guard let splitMs = axis.splitMs else { return [] }
        var out = [
            Tick(kind: .now, x: axis.x1, priority: 0),
            Tick(kind: .clock(Date(timeIntervalSince1970: splitMs / 1000)), x: axis.x(ms: splitMs), priority: 1),
            Tick(kind: .earlier, x: axis.x0, priority: 2),
        ]
        let stepMs = Double(wide ? 30 : 60) * 60_000
        var cur = splitMs + stepMs, p = 3
        while cur < axis.endMs - stepMs * 0.22 {
            out.append(Tick(kind: .clock(Date(timeIntervalSince1970: cur / 1000)), x: axis.x(ms: cur), priority: p))
            cur += stepMs; p += 1
        }
        return out
    }

    // MARK: - Trunk done marks & open strands

    private static func makeDoneMarks(_ done: [ProjectTask], axis: Axis, x0: CGFloat, x1: CGFloat, metrics m: Metrics) -> [DoneMark] {
        guard !done.isEmpty else { return [] }
        let minGap: CGFloat = m.hasTicks ? 22 : 12
        let lo = x0 + (m.hasTicks ? 10 : 5), hi = max(lo, (axis.splitX ?? x1) - (m.hasTicks ? 10 : 6))
        var groups: [[ProjectTask]] = [], xs: [CGFloat] = []
        for t in done {
            let tx = max(lo, min(hi, axis.x(ms: min(t.statusAt, axis.endMs))))
            if let last = xs.last, abs(tx - last) < minGap {
                groups[groups.count - 1].append(t)
                let avg = groups[groups.count - 1].map { max(lo, min(hi, axis.x(ms: min($0.statusAt, axis.endMs)))) }.reduce(0, +)
                xs[xs.count - 1] = avg / CGFloat(groups[groups.count - 1].count)
            } else {
                groups.append([t]); xs.append(tx)
            }
        }
        return zip(groups, xs).map { DoneMark(id: $0.map(\.id).joined(separator: "-"), x: $1, count: $0.count, taskIds: $0.map(\.id)) }
    }

    private static func makeBranches(_ open: [ProjectTask], axis: Axis, nowMs: Double, trunkY: CGFloat,
                                     x0: CGFloat, x1: CGFloat, rightmostDone: CGFloat, width: CGFloat, metrics m: Metrics) -> [Branch] {
        guard !open.isEmpty else { return [] }
        let wide = width >= 520, pitch = m.pitch(lanes: open.count), gap = m.gap(lanes: open.count)
        let runPerH: CGFloat = m.hasTicks ? (wide ? 3.5 : 2.9) : 1.9
        let minRun: CGFloat = m.hasTicks ? (wide ? 155 : 108) : 28
        let waitReserve: CGFloat = m.hasTicks ? (m.headRadius + 15) : (m.headRadius + 6)
        let floorX = axis.splitX != nil ? max(x0, rightmostDone + (m.hasTicks ? 4 : 2)) : x0

        struct Draft { let lane: Int; let task: ProjectTask; let y, trueStartX, headX, endX: CGFloat; let enters: Bool; var fork, land: CGFloat }

        var drafts: [Draft] = open.enumerated().map { i, t in
            let y = trunkY - gap - CGFloat(i) * pitch, createdMs = min(t.createdAt, nowMs), enters = createdMs < axis.startMs
            let trueStartX = axis.x(ms: createdMs)
            let headMs: Double = t.status == .working ? nowMs : min((t.status == .waitingOnYou ? t.wait?.at : nil) ?? t.statusAt, nowMs)
            let rawHead = axis.x(ms: headMs)
            let headX = t.status == .waitingOnYou ? max(x0 + m.headRadius + 4, min(rawHead, x1 - waitReserve)) : rawHead
            let endX: CGFloat = (t.status == .working || t.status == .waitingOnYou) ? x1 : headX
            if enters { return Draft(lane: i, task: t, y: y, trueStartX: x0, headX: headX, endX: endX, enters: true, fork: x0, land: x0) }
            let run = max(minRun, (trunkY - y) * runPerH)
            let maxLand = max(x0 + 8, headX - m.headRadius - (m.hasTicks ? 3 : 1))
            let targetLand = min(maxLand, trueStartX + run * 0.45)
            let fork = max(floorX, targetLand - run)
            let land = min(maxLand, max(targetLand, fork + run * 0.82))
            return Draft(lane: i, task: t, y: y, trueStartX: trueStartX, headX: headX, endX: endX, enters: false, fork: fork, land: land)
        }

        // Enforce non-crossing invariants: older higher strands satisfy fork_upper < fork_lower and land_upper <= land_lower.
        let minForkGap: CGFloat = m.hasTicks ? (wide ? 34 : 24) : 8
        let minCurveRun: CGFloat = m.hasTicks ? 42 : 12
        if drafts.count >= 2 {
            for i in 1..<drafts.count where !drafts[i].enters && !drafts[i - 1].enters && drafts[i].land > drafts[i - 1].land {
                let d = drafts[i].land - drafts[i - 1].land
                drafts[i].land = drafts[i - 1].land
                drafts[i].fork = max(floorX, drafts[i].fork - d)
            }
            for i in stride(from: drafts.count - 2, through: 0, by: -1) where !drafts[i].enters && !drafts[i + 1].enters {
                let olderFork = drafts[i + 1].fork
                if drafts[i].fork < olderFork + minForkGap {
                    let target = min(max(olderFork + 2, drafts[i].headX - m.headRadius - minCurveRun), olderFork + minForkGap)
                    if target > drafts[i].fork {
                        let d = target - drafts[i].fork
                        drafts[i].fork = target
                        let maxLand = max(target + 6, drafts[i].headX - m.headRadius - (m.hasTicks ? 3 : 1))
                        drafts[i].land = min(maxLand, max(target + 6, drafts[i].land + d * 0.55))
                    }
                }
            }
            for i in 1..<drafts.count where !drafts[i].enters && !drafts[i - 1].enters {
                if drafts[i].land > drafts[i - 1].land { drafts[i].land = drafts[i - 1].land }
                if drafts[i].fork >= drafts[i - 1].fork { drafts[i].fork = max(x0, drafts[i - 1].fork - 2) }
                if drafts[i].fork > drafts[i].land - 4 { drafts[i].fork = max(x0, drafts[i].land - 4) }
            }
        }

        return drafts.map { d in
            let limitX = max(d.fork, d.headX - m.headRadius + 0.5)
            let spans: [SpanRange] = d.task.spans.compactMap { sp in
                let s0 = min(sp.start, nowMs), s1 = min(sp.end ?? nowMs, nowMs)
                guard s1 > axis.startMs, s0 < nowMs else { return nil }
                let a = axis.x(ms: s0), b = min(limitX, axis.x(ms: s1))
                guard b > d.fork, a < limitX else { return nil }
                return SpanRange(x0: a, x1: max(a, b), live: sp.end == nil && d.task.running && d.task.status == .working)
            }
            return Branch(id: d.task.id, lane: d.lane, y: d.y, fork: d.fork, land: max(d.fork, d.land),
                          trueStartX: d.trueStartX, head: d.headX, end: d.endX, entersAtEdge: d.enters, spans: spans)
        }
    }
}

extension DispatchGraphLayout {
    struct Plan {
        let open, done: [ProjectTask]
        let hidden: Int
        var lanes: Int { open.count }

        init(tasks: [ProjectTask], now: Date, metrics m: Metrics) {
            let nowMs = now.timeIntervalSince1970 * 1000
            let allOpen = tasks.filter { $0.status != .done }
            let kept = Array(allOpen.sorted(by: Self.matters).prefix(m.maxLanes))
            hidden = max(0, allOpen.count - kept.count)
            open = kept.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt }
            done = tasks.filter { $0.status == .done && (nowMs - $0.statusAt) <= 24 * 3600_000 }
                .sorted { $0.statusAt == $1.statusAt ? $0.id < $1.id : $0.statusAt < $1.statusAt }
        }

        private static func matters(_ a: ProjectTask, _ b: ProjectTask) -> Bool {
            let ra = rank(a.status), rb = rank(b.status)
            if ra != rb { return ra < rb }
            return a.createdAt == b.createdAt ? a.id < b.id : a.createdAt > b.createdAt
        }

        private static func rank(_ s: ProjectTaskStatus) -> Int {
            switch s { case .waitingOnYou: 0; case .working: 1; case .readyForReview: 2; case .done: 3 }
        }
    }
}
