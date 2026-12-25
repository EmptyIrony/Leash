import Foundation

/// How long the link to the bridge is waited for: when a silent one counts as dead, and how long one being opened gets.
/// Bytes still under way get their time at `slowestBytesPerSecond`, so a long upload or a large transcript on a slow link
/// is not taken for a dead one. The bridge measures its side the same way (bridge-rs server.rs).
struct LinkTiming {
    /// A ping's answer, on a link with nothing else under way.
    static let pong: TimeInterval = 10
    /// The same when there is a reason to doubt the link (back in front, another network).
    static let check: TimeInterval = 5
    /// Built-in Tailscale first has to find its way over the new network.
    static let checkThroughTailnet: TimeInterval = 10
    /// Until the WebSocket is open: an unreachable host is reported after this.
    static let open: TimeInterval = 20
    /// From there until the bridge's `ready`.
    static let ready: TimeInterval = 30
    static let slowestBytesPerSecond = 16.0 * 1024
    /// At most this much more for bytes under way.
    static let mostExtra: TimeInterval = 10 * 60
    static let mostExtraForReady: TimeInterval = 2 * 60
    /// The same when there is a reason to doubt the link: what was given to a dead one must not hide that for minutes.
    static let mostExtraForCheck: TimeInterval = 30
    /// The bridge announces frames from this size on (`bulk`).
    static let bulkFrame = 64 * 1024

    /// Bytes given to the socket so far, and how many of them a pong has confirmed.
    private(set) var sent = 0
    private(set) var confirmed = 0
    /// Announced by the bridge and not here yet.
    private(set) var announced = 0

    mutating func sending(_ bytes: Int) { sent += bytes }
    /// The answer to a ping sent when `sent` was `mark`: everything before it has arrived.
    mutating func confirmedUp(to mark: Int) { confirmed = max(confirmed, mark) }
    mutating func bulk(_ bytes: Int) { announced += max(0, bytes) }
    mutating func arrived(_ bytes: Int) { if bytes >= Self.bulkFrame { announced = max(0, announced - bytes) } }

    var extra: TimeInterval {
        min(Self.mostExtra, Double(sent - confirmed + announced) / Self.slowestBytesPerSecond)
    }

    /// When a link being opened is given up.
    func openingDeadline(started: Date, opened: Date?) -> Date {
        guard let opened else { return started.addingTimeInterval(Self.open) }
        return opened.addingTimeInterval(Self.ready + min(Self.mostExtraForReady, Double(announced) / Self.slowestBytesPerSecond))
    }

    /// When a link whose ping is still unanswered counts as dead. Any frame that arrives is a sign of life.
    func deadline(pinged: Date, heard: Date, patience: TimeInterval, mostExtra: TimeInterval = Self.mostExtra) -> Date {
        max(pinged, heard).addingTimeInterval(patience + min(mostExtra, extra))
    }
}

/// How much of a transcript is asked for at once. A page that did not come in time is asked for again in smaller ones,
/// until the network changes.
struct PageSize {
    /// The bridge's own page, and the smallest it makes (bridge-rs snapshot.rs).
    static let standard = 512 * 1024
    static let smallest = 64 * 1024
    /// A connection that goes sooner did not go because of the page.
    static let slow: TimeInterval = 10

    /// Nil: as large as the bridge makes them.
    private(set) var bytes: Int?

    mutating func missed(after waited: TimeInterval, timedOut: Bool) {
        guard timedOut || waited >= Self.slow else { return }
        bytes = max(Self.smallest, (bytes ?? Self.standard) / 4)
    }

    mutating func reset() { bytes = nil }
}

/// What a change of the network asks of the link. A path that flaps reports many changes: they are taken together, and
/// they start at most one connection every `spacing` (the back-off goes on as always).
struct NetworkChanges {
    static let settle: TimeInterval = 0.5
    static let spacing: TimeInterval = 3

    enum Action: Equatable {
        case none
        /// Connected: is the link still alive?
        case check
        /// Not connected: try now, or once `spacing` has passed.
        case connect(after: TimeInterval)
    }

    private var current: String?
    private var lastConnect = Date.distantPast
    var hasPath: Bool { current != nil }

    /// `path`: what tells one network from another. False for the first report, which is no change.
    mutating func note(_ path: String) -> Bool {
        defer { current = path }
        return current != nil && current != path
    }

    mutating func act(online: Bool, connected: Bool, now: Date) -> Action {
        if connected { return .check }
        guard online else { return .none }
        // one that is still to come stays where it is
        if lastConnect <= now { lastConnect = max(now, lastConnect.addingTimeInterval(Self.spacing)) }
        return .connect(after: lastConnect.timeIntervalSince(now))
    }
}
