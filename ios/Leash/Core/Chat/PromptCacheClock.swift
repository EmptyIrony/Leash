import Foundation

/// Where a conversation's prompt cache stands at a moment. The bridge knows the cache; the time is each device's own.
enum PromptCachePhase: Equatable {
    case fresh
    /// The last minutes, rounded up (1 = under a minute).
    case expiring(minutes: Int)
    case expired
}

extension PromptCache {
    /// Before its last minutes nothing counts down.
    static let expiringMinutes = 10

    var expiry: Date { Date(timeIntervalSince1970: expiresAt / 1000) }

    func phase(at now: Date) -> PromptCachePhase {
        // a timeline fires on the mark or a hair before it
        let left = expiry.timeIntervalSince(now) - 0.25
        if left <= 0 { return .expired }
        let minutes = Int((left / 60).rounded(.up))
        return minutes < Self.expiringMinutes ? .expiring(minutes: minutes) : .fresh
    }

    /// What the capsule says unasked: only a difference worth money, and only once it is about to matter.
    func hint(at now: Date) -> PromptCachePhase? {
        guard notable else { return nil }
        let phase = phase(at: now)
        return phase == .fresh ? nil : phase
    }

    /// The moments the phase changes. The first is long past, so a view following them always has a current one.
    var phaseChanges: [Date] {
        [.distantPast] + (0..<Self.expiringMinutes).reversed().map { expiry.addingTimeInterval(-60 * Double($0)) }
    }
}

extension ChatStore {
    /// The idle capsule has something to say: the last turn's numbers or, in a conversation just reopened, its cache.
    var hasTelemetry: Bool { latestTurnStats != nil || promptCache?.notable == true }
}
