import Foundation

/// Pure alert and haptic decision rules for Projects, shared between `ProjectAlerts` (iOS/macOS local notifications)
/// and `IOSProjectFeedback` (iOS foreground haptics) so the policy is unit-tested on the Mac target.
///
/// Rule: one event, one signal, and it comes from the coordinator.
/// - Working coordinator: sub-task completion, failure, `waiting_on_you` decisions, and published reports are silent
///   here; the coordinator's own turn end signals once.
/// - Fallback (coordinator unavailable: wakes off, wake limit reached with news held, agent not ready, or conversation
///   gone): direct waiting (failed / agentDown) and round-through alerts fire once each.
/// - Permission / question requests (`requestKey != nil`) are alerted directly by `AppModel.addPending` / `LocalNotifier`.
enum ProjectAlertPolicy {
    enum FeedbackKind: Equatable {
        case warning
    }

    struct FeedbackMarks: Equatable {
        var sample = false
        /// The bridge (or the sample) has said what there is: only what comes after that is news.
        var known = false
        /// All non-request, non-stopped, non-decision waiting tasks (tracked across all projects so old waits never buzz
        /// later if the coordinator becomes unavailable).
        var waits: Set<String> = []
        /// Subset of `waits` whose project cannot reach a working coordinator right now.
        var fallbackWaits: Set<String> = []

        static func from(projects: [Project], known: Bool, sample: Bool, isAgentReady: (String) -> Bool) -> FeedbackMarks {
            var m = FeedbackMarks(sample: sample, known: known)
            for p in projects {
                let fallback = coordinatorUnavailable(project: p, agentReady: sample ? p.coordinator.sessionId != nil : isAgentReady(p.agent))
                for t in p.tasks {
                    guard t.status == .waitingOnYou,
                          let w = t.wait,
                          w.requestKey == nil,
                          w.reason != .stopped,
                          w.reason != .decision else { continue }
                    let at = p.id + "." + t.id + "." + String(Int(w.at))
                    m.waits.insert(at)
                    if fallback { m.fallbackWaits.insert(at) }
                }
            }
            return m
        }
    }

    struct AlertItem: Equatable {
        let title: String
        let subtitle: String
        let body: String
        let project: String
        var task: String?
        /// A round of tasks that is through: when its newest one was (milliseconds).
        var round: Int?
        /// The task whose conversation tells the bridge that Leash alerted (waiting: that task; a round: its newest).
        var aboutSessionId: String?
        var aboutAgent: String?
        /// True when the coordinator cannot answer and this alert should actually be posted.
        var fallback: Bool
    }

    struct AlertState: Equatable {
        /// What was there on the last board; nil until the first one.
        var known: Set<String>?
        /// The newest round seen for each project (tracked even when the coordinator is available so a later fallback
        /// never re-alerts an old round).
        var rounds: [String: Int] = [:]
    }

    struct AlertDiff: Equatable {
        var removed: [String] = []
        var toPost: [(key: String, item: AlertItem)] = []

        static func == (lhs: AlertDiff, rhs: AlertDiff) -> Bool {
            lhs.removed == rhs.removed
                && lhs.toPost.count == rhs.toPost.count
                && zip(lhs.toPost, rhs.toPost).allSatisfy { $0.key == $1.key && $0.item == $1.item }
        }
    }

    /// Whether the coordinator will not be told or cannot answer task news, so fallback task/round alerts apply.
    static func coordinatorUnavailable(project p: Project, agentReady: Bool) -> Bool {
        !p.wakes.enabled || p.wakes.held || p.coordinator.sessionId == nil || !agentReady
    }

    /// Whether `sid` is a project task conversation whose ordinary turn-end notification should be suppressed.
    /// Coordinator turns and task conversations the user wrote into directly behave like ordinary conversations.
    static func coversTurnEnd(of sid: String, board: ProjectsBoard?, userPrompted: Bool) -> Bool {
        if userPrompted { return false }
        guard let board else { return false }
        return board.projects.contains { p in
            p.tasks.contains { $0.sessionId == sid || $0.earlier.contains { $0.sessionId == sid } }
        }
    }

    /// Compares two snapshots of foreground project state. Only a newly failed/agent-down task in fallback mode buzzes.
    static func feedback(from old: FeedbackMarks, to new: FeedbackMarks) -> FeedbackKind? {
        guard old.known, new.known, old.sample == new.sample else { return nil }
        return !new.fallbackWaits.subtracting(old.waits).isEmpty ? .warning : nil
    }

    /// Builds trackable alert items for `board`. Items for working coordinators are still tracked (with `fallback: false`)
    /// so their keys and round timestamps enter `AlertState`, preventing stale re-alerts if the coordinator later fails.
    static func items(_ board: ProjectsBoard, isAgentReady: (String) -> Bool) -> [String: AlertItem] {
        var out: [String: AlertItem] = [:]
        for p in board.projects {
            let fallback = coordinatorUnavailable(project: p, agentReady: isAgentReady(p.agent))
            for t in p.tasks {
                guard t.status == .waitingOnYou,
                      let w = t.wait,
                      w.requestKey == nil,
                      w.reason != .stopped,
                      w.reason != .decision else { continue }
                out["waiting.\(p.id).\(t.id).\(Int(w.at))"] = AlertItem(
                    title: w.reason.title,
                    subtitle: p.name + " · " + t.title,
                    body: w.detail ?? "",
                    project: p.id,
                    task: t.id,
                    aboutSessionId: t.sessionId,
                    aboutAgent: t.agent,
                    fallback: fallback
                )
            }
            if p.counts.working == 0, p.counts.waiting == 0, p.counts.review > 0,
               let last = p.tasks(.readyForReview).first {
                out["through.\(p.id).\(Int(last.statusAt))"] = AlertItem(
                    title: String(localized: "\(p.counts.review) tasks ready for review"),
                    subtitle: p.name,
                    body: p.tasks(.readyForReview).prefix(3).map(\.title).joined(separator: "\n"),
                    project: p.id,
                    round: Int(last.statusAt),
                    aboutSessionId: last.sessionId,
                    aboutAgent: last.agent,
                    fallback: fallback
                )
            }
        }
        return out
    }

    /// Advances `state` for a new `board` and returns notifications to remove and (fallback-only) notifications to post.
    static func diff(board: ProjectsBoard, isAgentReady: (String) -> Bool, state: inout AlertState) -> AlertDiff {
        let items = Self.items(board, isAgentReady: isAgentReady)
        let last = state.known
        let told = state.rounds
        let now = Set(items.keys)
        state.known = now
        for item in items.values {
            if let round = item.round { state.rounds[item.project] = max(state.rounds[item.project] ?? 0, round) }
        }
        guard let last else { return AlertDiff() }

        let removed = Array(last.subtracting(now)).sorted()
        var toPost: [(key: String, item: AlertItem)] = []
        for key in now.subtracting(last).sorted() {
            guard let item = items[key], item.fallback else { continue }
            if let round = item.round, round <= told[item.project] ?? 0 { continue }
            toPost.append((key, item))
        }
        return AlertDiff(removed: removed, toPost: toPost)
    }
}
