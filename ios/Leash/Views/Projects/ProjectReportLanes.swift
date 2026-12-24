import Foundation

/// A report's lanes on its time axis: the turns as bars, where each lane ended, and how many ran at once.
struct ProjectLanesLayout {
    struct Bar: Identifiable {
        let id: String
        let row: Int
        let start: Date
        let end: Date
    }

    struct End: Identifiable {
        let row: Int
        let at: Date
        let status: ProjectTaskStatus
        var id: Int { row }
    }

    struct Step: Identifiable {
        let id: Int
        let at: Date
        let count: Int
    }

    /// Those with a turn to draw, in the report's order.
    let lanes: [ProjectLane]
    let idle: [ProjectLane]
    let bars: [Bar]
    let ends: [End]
    let start: Date
    let end: Date
    /// The count from each step until the next.
    let steps: [Step]
    let peak: Int
    /// Agent time over all lanes; parallel turns each count.
    let active: TimeInterval

    init(_ all: [ProjectLane], until: Date) {
        let drawn = { (lane: ProjectLane) -> [(Date, Date)] in
            lane.spans.compactMap { span in
                let from = Date(ms: span.start)
                guard from < until else { return nil }
                return (from, min(until, max(from, span.end.map { Date(ms: $0) } ?? until)))
            }
        }
        let kept = all.filter { !drawn($0).isEmpty }
        let spans = kept.map(drawn)
        let first = spans.joined().map(\.0).min() ?? until.addingTimeInterval(-60)
        let last = max(until, first.addingTimeInterval(60))
        // a turn of seconds in a day of work is still there to see
        let least = last.timeIntervalSince(first) * 0.006

        lanes = kept
        idle = all.filter { drawn($0).isEmpty }
        start = first
        end = last
        active = spans.joined().reduce(0) { $0 + $1.1.timeIntervalSince($1.0) }
        bars = spans.enumerated().flatMap { row, list in
            list.enumerated().map { i, s in
                Bar(id: "\(row).\(i)", row: row, start: s.0, end: min(last, max(s.1, s.0.addingTimeInterval(least))))
            }
        }
        ends = spans.enumerated().compactMap { row, list in
            list.map(\.1).max().map { End(row: row, at: $0, status: kept[row].status) }
        }

        var changes: [Date: Int] = [first: 0]
        for s in spans.joined() {
            changes[s.0, default: 0] += 1
            changes[s.1, default: 0] -= 1
        }
        var count = 0
        var out: [Step] = []
        for at in changes.keys.sorted() {
            count += changes[at] ?? 0
            out.append(Step(id: out.count, at: at, count: count))
        }
        // the last count holds to the end of the axis
        if let tail = out.last, tail.at < last { out.append(Step(id: out.count, at: last, count: tail.count)) }
        steps = out
        peak = max(1, out.map(\.count).max() ?? 1)
    }

    /// The rows with a turn under way at `date`.
    func rows(at date: Date) -> [Int] {
        var out: [Int] = []
        for b in bars where b.start <= date && date <= b.end && out.last != b.row { out.append(b.row) }
        return out
    }

    /// A clock within a day, the day with it beyond.
    var timeFormat: Date.FormatStyle {
        end.timeIntervalSince(start) < 24 * 3600 ? .dateTime.hour().minute() : .dateTime.month(.defaultDigits).day().hour()
    }
}
