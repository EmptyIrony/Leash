import Foundation

/// What triggered a background keep-alive re-evaluation.
enum KeepAliveTrigger: Equatable {
    /// Passive state sync (bridge `ready`, `turn`, `attach`, `session_info`, or turning the toggle off).
    case stateUpdate
    /// Explicit foreground user action that starts or resumes a turn (`send`, `continueTurn`, `sendQueued`, or toggling keep-alive on).
    case userInitiated
    /// The app is leaving active foreground (`.active -> .inactive`) while one or more turns are already running.
    case backgrounding
}

/// Title and subtitle shown by the system Live Activity for a `BGContinuedProcessingTask`.
struct BackgroundKeepAliveCopy: Equatable {
    let title: String
    let subtitle: String

    static func make(
        runningCount: Int,
        singleTitle: String?,
        agentLabel: String?,
        isPhoneUse: Bool
    ) -> BackgroundKeepAliveCopy {
        let trimmedTitle = singleTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleText = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        let label = (agentLabel?.isEmpty == false ? agentLabel : nil) ?? "Leash"

        if runningCount > 1 {
            return BackgroundKeepAliveCopy(
                title: String(localized: "\(runningCount) tasks running"),
                subtitle: String(localized: "Working in background")
            )
        }

        if isPhoneUse {
            if let titleText {
                return BackgroundKeepAliveCopy(
                    title: titleText,
                    subtitle: String(localized: "Phone Use · \(label)")
                )
            }
            return BackgroundKeepAliveCopy(
                title: String(localized: "Phone Use"),
                subtitle: String(localized: "An agent is operating this iPhone")
            )
        }

        if let titleText {
            return BackgroundKeepAliveCopy(
                title: titleText,
                subtitle: String(localized: "\(label) is working")
            )
        }

        return BackgroundKeepAliveCopy(
            title: label,
            subtitle: String(localized: "Working in background")
        )
    }
}

/// Asymptotic simulated progress curve for `BGContinuedProcessingTask`.
///
/// The system terminates continued tasks whose progress stalls, and agent turn durations are unknown in advance.
/// Progress begins at 2%, eases smoothly toward 95% over ~10–15 minutes, and then creeps toward 99.99% by small
/// strictly positive increments until real completion sets it to 100%.
enum BackgroundKeepAliveProgress {
    static let totalUnits: Int64 = 1_000_000
    static let initialUnits: Int64 = 20_000
    static let softCapUnits: Int64 = 950_000
    static let tickInterval: Duration = .seconds(3)

    static func nextCompletedUnits(after current: Int64) -> Int64 {
        let clamped = max(0, min(current, totalUnits - 1))
        if clamped < softCapUnits {
            let step = max(Int64(1), (softCapUnits - clamped) / 60)
            return min(softCapUnits, clamped + step)
        }
        if clamped < totalUnits - 1 {
            let step = max(Int64(1), (totalUnits - clamped) / 500)
            return min(totalUnits - 1, clamped + step)
        }
        return totalUnits - 1
    }
}

/// Pure state-transition policy deciding when to start, update, or finish the continued background task.
enum BackgroundKeepAlivePolicy {
    enum Action: Equatable {
        case none
        case start(BackgroundKeepAliveCopy)
        case update(BackgroundKeepAliveCopy)
        case finish
    }

    static func decide(
        enabled: Bool,
        hasRunningTurns: Bool,
        trigger: KeepAliveTrigger,
        isActiveOrPending: Bool,
        canSubmitInCurrentState: Bool,
        copy: BackgroundKeepAliveCopy
    ) -> Action {
        guard enabled && hasRunningTurns else {
            return isActiveOrPending ? .finish : .none
        }
        if isActiveOrPending {
            return .update(copy)
        }
        guard canSubmitInCurrentState else {
            return .none
        }
        switch trigger {
        case .userInitiated, .backgrounding:
            return .start(copy)
        case .stateUpdate:
            return .none
        }
    }
}
