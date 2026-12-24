import CoreGraphics
import Foundation

/// Where everything in a dispatch graph goes: tasks as branches off the coordinator's trunk, on a time axis that ends
/// at now. Pure: the same tasks, `now` and size always give the same graph.
struct DispatchGraphLayout: Equatable {
    /// The sizes of one style.
    struct Metrics: Equatable {
        /// Seconds from now back to the leading edge.
        let window: Double
        let maxLanes: Int
        let leading: CGFloat
        /// The trunk's distance from the bottom edge.
        let trunkInset: CGFloat
        let trunkWidth: CGFloat
        let railWidth: CGFloat
        let spanWidth: CGFloat
        let elbow: CGFloat
        let headRadius: CGFloat
        let hasTicks: Bool

        static let compact = Metrics(window: 6 * 3600, maxLanes: 5, leading: 4, trunkInset: 6, trunkWidth: 2, railWidth: 1, spanWidth: 3,
                                     elbow: 6, headRadius: 3, hasTicks: false)
        static let hero = Metrics(window: 24 * 3600, maxLanes: 10, leading: 12, trunkInset: 26, trunkWidth: 3, railWidth: 1.5, spanWidth: 6,
                                  elbow: 14, headRadius: 9, hasTicks: true)

        static let compactHeight: CGFloat = 44
        static func heroHeight(lanes: Int) -> CGFloat { min(262, max(96, 42 + 22 * CGFloat(lanes))) }

        /// Compact lanes spread out while there are few, so one or two tasks do not cling to the trunk.
        func pitch(lanes: Int) -> CGFloat { hasTicks ? 22 : min(11, max(7, 34 / CGFloat(max(1, lanes)))) }
    }

    struct Axis: Equatable {
        let x0: CGFloat
        let x1: CGFloat
        let window: Double

        /// 0 at now, 1 at the window's far end and before it: the last minutes get the room, yesterday a sliver.
        static func depth(age: Double, window: Double) -> Double {
            min(1, log(1 + max(0, age) / 90) / log(1 + window / 90))
        }

        func x(age: Double) -> CGFloat { x1 - CGFloat(Self.depth(age: age, window: window)) * (x1 - x0) }
    }

    /// One stretch of work on a lane.
    struct Bar: Equatable {
        let x0: CGFloat
        let x1: CGFloat
        /// The turn is under way.
        let live: Bool
    }

    struct Branch: Equatable, Identifiable {
        let id: String
        let lane: Int
        let y: CGFloat
        /// Where it leaves the trunk; the leading edge for one handed out before the window, which comes in on its lane.
        let fork: CGFloat
        let entersAtEdge: Bool
        /// How wide its bends are.
        let elbow: CGFloat
        /// Where its head stands; for a done one, where it is back on the trunk.
        let head: CGFloat
        /// The last x it takes on its lane.
        let end: CGFloat
        let merges: Bool
        /// Done long ago or in no time: only its dot on the trunk is left.
        let folded: Bool
        let bars: [Bar]

        var railStart: CGFloat { entersAtEdge ? fork : fork + elbow }
        var railEnd: CGFloat { merges ? head - elbow : head }
    }

    struct Tick: Equatable {
        /// Seconds before now.
        let age: Double
        let x: CGFloat
    }

    let metrics: Metrics
    let axis: Axis
    let trunkY: CGFloat
    let lanes: Int
    /// By when they were handed out.
    let branches: [Branch]
    let ticks: [Tick]
    /// Tasks left out because every lane is taken.
    let hidden: Int

    static func make(tasks: [ProjectTask], now: Date, size: CGSize, metrics m: Metrics) -> DispatchGraphLayout {
        let plan = Plan(tasks: tasks, now: now, metrics: m)
        let axis = Axis(x0: m.leading, x1: max(m.leading, size.width - m.headRadius - 4), window: m.window)
        let trunkY = size.height - m.trunkInset
        let pitch = m.pitch(lanes: plan.lanes)
        var taken = [CGFloat](repeating: axis.x0, count: plan.lanes)
        var branches: [Branch] = []
        for slot in plan.slots {
            let floor = slot.folded ? axis.x0 : taken[slot.lane]
            let b = branch(slot, axis: axis, y: trunkY - pitch * CGFloat(slot.lane + 1), floor: floor, metrics: m)
            if !slot.folded { taken[slot.lane] = b.end }
            branches.append(b)
        }
        let ages: [Double] = size.width < 320 ? [0, 600, 3600, 86_400] : [0, 60, 600, 3600, 21_600, 86_400]
        return DispatchGraphLayout(metrics: m, axis: axis, trunkY: trunkY, lanes: plan.lanes, branches: branches,
                                   ticks: m.hasTicks ? ages.map { Tick(age: $0, x: axis.x(age: $0)) } : [], hidden: plan.hidden)
    }

    /// How many lanes the tasks take, whatever the width.
    static func lanes(tasks: [ProjectTask], now: Date, metrics: Metrics) -> Int { Plan(tasks: tasks, now: now, metrics: metrics).lanes }

    /// The branch under a point: the nearest lane that is taken there.
    func branch(at p: CGPoint) -> Branch? {
        let reach = metrics.pitch(lanes: lanes) * 0.75
        let slack = metrics.headRadius
        var best: (branch: Branch, distance: CGFloat)?
        for b in branches {
            let distance: CGFloat = b.folded ? hypot(p.x - b.head, p.y - trunkY) : abs(p.y - b.y)
            guard distance <= reach, p.x >= b.fork - slack, p.x <= b.end + slack else { continue }
            if best.map({ distance < $0.distance }) ?? true { best = (b, distance) }
        }
        return best?.branch
    }

    private static func branch(_ slot: Plan.Slot, axis: Axis, y: CGFloat, floor: CGFloat, metrics m: Metrics) -> Branch {
        let t = slot.task
        let done = t.status == .done
        let head = axis.x(age: slot.headAge)
        if slot.folded {
            return Branch(id: t.id, lane: slot.lane, y: y, fork: head, entersAtEdge: false, elbow: 0, head: head, end: head, merges: true, folded: true, bars: [])
        }
        let end = done ? head : axis.x1
        let entersAtEdge = slot.startAge > m.window
        // a task of the last seconds still gets its bend, as far as the one before it on the lane allows
        let room = done ? m.elbow : m.elbow + m.headRadius + m.spanWidth
        let fork = entersAtEdge ? axis.x0 : min(head, max(floor, min(axis.x(age: slot.startAge), head - room)))
        let bends: CGFloat = done && !entersAtEdge ? 2 : 1
        let elbow = min(m.elbow, max(0, (done ? head - fork : head - fork - m.headRadius) / bends))
        let railStart = entersAtEdge ? fork : fork + elbow
        let railEnd = done ? head - elbow : head
        return Branch(id: t.id, lane: slot.lane, y: y, fork: fork, entersAtEdge: entersAtEdge, elbow: elbow, head: head, end: end, merges: done,
                      folded: false, bars: bars(t, slot: slot, axis: axis, from: railStart, to: railEnd, thickness: m.spanWidth))
    }

    private static func bars(_ t: ProjectTask, slot: Plan.Slot, axis: Axis, from: CGFloat, to: CGFloat, thickness: CGFloat) -> [Bar] {
        guard to - from >= thickness else { return [] }
        return t.spans.compactMap { s in
            let start = slot.age(s.start), end = s.end.map(slot.age) ?? 0
            guard end <= axis.window else { return nil }
            var a = min(to, max(from, axis.x(age: start))), b = min(to, max(from, axis.x(age: end)))
            if b - a < thickness {   // never thinner than it is tall
                let mid = min(to - thickness / 2, max(from + thickness / 2, (a + b) / 2))
                a = mid - thickness / 2
                b = mid + thickness / 2
            }
            return Bar(x0: a, x1: b, live: s.end == nil && t.running && t.status == .working)
        }
    }
}

// MARK: - which tasks, on which lanes

extension DispatchGraphLayout {
    /// The tasks a graph shows and the lane of each. By time alone, so a graph's height does not hang on its width.
    struct Plan {
        struct Slot {
            let task: ProjectTask
            let now: Double
            let start: Double
            /// When it gives its lane back; an open task keeps it.
            let end: Double
            let folded: Bool
            var lane = 0

            func age(_ ms: Double) -> Double { max(0, (now - ms) / 1000) }
            var startAge: Double { age(start) }
            var headAge: Double {
                switch task.status {
                case .working: 0
                case .waitingOnYou: age(task.wait?.at ?? task.statusAt)
                case .readyForReview, .done: age(task.statusAt)
                }
            }
        }

        /// A done branch narrower than this share of the axis is only a dot.
        private static let foldShare = 0.012

        private(set) var slots: [Slot] = []
        private(set) var lanes = 0
        private(set) var hidden = 0

        init(tasks: [ProjectTask], now: Date, metrics m: Metrics) {
            let ms = now.timeIntervalSince1970 * 1000
            let candidates: [Slot] = tasks.compactMap { t in
                guard t.status != .done || (ms - t.statusAt) / 1000 <= m.window else { return nil }
                let end = t.status == .done ? max(t.createdAt, t.statusAt) : Double.infinity
                return Slot(task: t, now: ms, start: t.createdAt, end: end, folded: t.status == .done && Self.folds(t, now: ms, window: m.window))
            }
            // the ones that matter first; a later one stays only where a lane is free
            var kept: [Slot] = []
            for s in candidates.sorted(by: Self.matters) {
                if s.folded || Self.fits(s, among: kept, lanes: m.maxLanes) { kept.append(s) }
            }
            hidden = candidates.count - kept.count
            kept.sort { $0.start == $1.start ? $0.task.id < $1.task.id : $0.start < $1.start }

            var free: [Double] = []   // when each lane's last task gave it back
            for i in kept.indices where !kept[i].folded {
                if let lane = free.firstIndex(where: { $0 <= kept[i].start }) {
                    kept[i].lane = lane
                    free[lane] = kept[i].end
                } else {
                    kept[i].lane = free.count
                    free.append(kept[i].end)
                }
            }
            slots = kept
            lanes = free.count
        }

        private static func folds(_ t: ProjectTask, now: Double, window: Double) -> Bool {
            let from = Axis.depth(age: (now - t.createdAt) / 1000, window: window)
            let to = Axis.depth(age: (now - t.statusAt) / 1000, window: window)
            return from - to < foldShare && now - t.statusAt > 60_000
        }

        /// As many tasks at any one time as there are lanes.
        private static func fits(_ s: Slot, among kept: [Slot], lanes: Int) -> Bool {
            let beside = kept.filter { !$0.folded && $0.start < s.end && s.start < $0.end }
            let moments = [s.start] + beside.map(\.start).filter { $0 > s.start }
            return moments.allSatisfy { at in beside.filter { $0.start <= at && at < $0.end }.count < lanes }
        }

        /// Waiting (the longest first), then working, then to review, then done (the newest first).
        private static func matters(_ a: Slot, _ b: Slot) -> Bool {
            let ra = rank(a.task.status), rb = rank(b.task.status)
            if ra != rb { return ra < rb }
            if a.task.statusAt != b.task.statusAt { return ra == 0 ? a.task.statusAt < b.task.statusAt : a.task.statusAt > b.task.statusAt }
            return a.task.id < b.task.id
        }

        private static func rank(_ s: ProjectTaskStatus) -> Int {
            switch s {
            case .waitingOnYou: 0
            case .working: 1
            case .readyForReview: 2
            case .done: 3
            }
        }
    }
}
