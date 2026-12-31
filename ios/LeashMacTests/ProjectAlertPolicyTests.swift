import XCTest
@testable import Leash

/// Verifies "one event, one signal, from the coordinator" across foreground haptics (`IOSProjectFeedback`),
/// off-screen project alerts (`ProjectAlerts`), and turn-end suppression (`coversTurnEnd`).
@MainActor
final class ProjectAlertPolicyTests: XCTestCase {
    private func task(
        _ id: String,
        status: ProjectTaskStatus,
        sessionId: String? = "s-task-1",
        agent: String = "claude",
        statusAt: Double = 1000,
        wait: ProjectTaskWait? = nil
    ) -> ProjectTask {
        ProjectTask(
            id: id,
            title: "Task \(id)",
            agent: agent,
            sessionId: sessionId,
            earlier: [],
            status: status,
            statusAt: statusAt,
            wait: wait,
            running: status == .working,
            step: "",
            summary: nil,
            isolation: .shared,
            worktree: nil,
            handoff: nil,
            outputs: [],
            spans: [],
            stats: ProjectStats(turns: 1, tools: 1, activeMs: 1000, files: 0, adds: 0, dels: 0, commits: 0, checksPassed: 0, checksFailed: 0),
            createdAt: 500,
            updatedAt: statusAt
        )
    }

    private func project(
        id: String = "p1",
        agent: String = "claude",
        coordinatorSession: String? = "s-coord",
        tasks: [ProjectTask],
        reports: [ProjectReportHead] = [],
        wakesEnabled: Bool = true,
        wakesUsed: Int = 0,
        wakesHeld: Bool = false
    ) -> Project {
        let count: (ProjectTaskStatus) -> Int = { s in tasks.filter { $0.status == s }.count }
        return Project(
            id: id,
            name: "Leash",
            tint: .indigo,
            agent: agent,
            cwd: "/repo",
            workspace: nil,
            coordinator: ProjectCoordinator(
                sessionId: coordinatorSession,
                since: 100,
                running: false,
                pending: 0,
                step: "",
                contextUsed: nil,
                contextSize: nil,
                crowded: false,
                earlier: [],
                error: nil
            ),
            tasks: tasks,
            counts: ProjectCounts(
                working: count(.working),
                waiting: count(.waitingOnYou),
                review: count(.readyForReview),
                done: count(.done)
            ),
            stats: ProjectStats(turns: 0, tools: 0, activeMs: 0, files: 0, adds: 0, dels: 0, commits: 0, checksPassed: 0, checksFailed: 0),
            context: ProjectContextInfo(revision: 1, chars: 0, preview: "", updatedAt: nil, by: nil),
            reports: reports,
            wakes: ProjectWakes(enabled: wakesEnabled, used: wakesUsed, limit: 12, held: wakesHeld),
            createdAt: 100,
            updatedAt: 1000
        )
    }

    private func board(_ projects: [Project]) -> ProjectsBoard {
        ProjectsBoard(projects: projects, archived: [], waiting: projects.reduce(0) { $0 + $1.counts.waiting }, updatedAt: 1000)
    }

    private func marks(_ projects: [Project], agentReady: Bool = true) -> ProjectAlertPolicy.FeedbackMarks {
        ProjectAlertPolicy.FeedbackMarks.from(projects: projects, known: true, sample: false, isAgentReady: { _ in agentReady })
    }

    // MARK: - Working coordinator (no signal from sub-tasks, decisions, or reports)

    func testFinishedAndFailedTasksAndReportsWithWorkingCoordinatorGiveNoSignal() {
        let initial = project(tasks: [task("t1", status: .working)])
        let afterReady = project(tasks: [task("t1", status: .readyForReview, statusAt: 2000)])
        let afterFailed = project(tasks: [task("t1", status: .waitingOnYou, statusAt: 3000, wait: ProjectTaskWait(reason: .failed, at: 3000, requestKey: nil, detail: "boom"))])
        let afterDecision = project(tasks: [task("t1", status: .waitingOnYou, statusAt: 4000, wait: ProjectTaskWait(reason: .decision, at: 4000, requestKey: nil, detail: "A or B?"))])
        let afterReport = project(
            tasks: [task("t1", status: .done, statusAt: 5000)],
            reports: [ProjectReportHead(id: "r1", at: 5000, title: "Milestone", headline: "All done")]
        )

        // Foreground haptics: none for readyForReview, failed (working coordinator), decision, done, or report.
        XCTAssertNil(ProjectAlertPolicy.feedback(from: marks([initial]), to: marks([afterReady])))
        XCTAssertNil(ProjectAlertPolicy.feedback(from: marks([afterReady]), to: marks([afterFailed])))
        XCTAssertNil(ProjectAlertPolicy.feedback(from: marks([afterFailed]), to: marks([afterDecision])))
        XCTAssertNil(ProjectAlertPolicy.feedback(from: marks([afterDecision]), to: marks([afterReport])))

        // Off-screen ProjectAlerts: none posted while coordinator is working.
        var state = ProjectAlertPolicy.AlertState()
        _ = ProjectAlertPolicy.diff(board: board([initial]), isAgentReady: { _ in true }, state: &state)
        for next in [afterReady, afterFailed, afterDecision, afterReport] {
            let diff = ProjectAlertPolicy.diff(board: board([next]), isAgentReady: { _ in true }, state: &state)
            XCTAssertTrue(diff.toPost.isEmpty, "expected no alert while coordinator is working")
        }

        // Ordinary turn-end notification is suppressed for the sub-task, NOT for the coordinator.
        let b = board([afterReady])
        XCTAssertTrue(ProjectAlertPolicy.coversTurnEnd(of: "s-task-1", board: b, userPrompted: false))
        XCTAssertFalse(ProjectAlertPolicy.coversTurnEnd(of: "s-coord", board: b, userPrompted: false))
    }

    // MARK: - Direct user task conversation & permission/question requests

    func testUserPromptedTaskBehavesLikeOrdinaryConversationAndRequestsAreLeftToRequestPath() {
        let withRequest = project(
            tasks: [task("t1", status: .waitingOnYou, statusAt: 2000, wait: ProjectTaskWait(reason: .permission, at: 2000, requestKey: "req-1", detail: "bash"))],
            wakesEnabled: false
        )
        let b = board([withRequest])

        // Direct user prompt in a task conversation opts it out of turn-end suppression.
        XCTAssertFalse(ProjectAlertPolicy.coversTurnEnd(of: "s-task-1", board: b, userPrompted: true))

        // Permission/question requests have requestKey and are handled once by AppModel.addPending / LocalNotifier.request.
        let initial = project(tasks: [task("t1", status: .working)], wakesEnabled: false)
        XCTAssertNil(ProjectAlertPolicy.feedback(from: marks([initial]), to: marks([withRequest])))
        var state = ProjectAlertPolicy.AlertState()
        _ = ProjectAlertPolicy.diff(board: board([initial]), isAgentReady: { _ in true }, state: &state)
        let diff = ProjectAlertPolicy.diff(board: b, isAgentReady: { _ in true }, state: &state)
        XCTAssertTrue(diff.toPost.isEmpty)
    }

    // MARK: - Fallbacks (wakes off, held, agent down, coordinator conversation gone)

    func testEachFallbackConditionAlertsOnceForFailedTaskAndRoundThrough() {
        let cases: [(name: String, make: ([ProjectTask]) -> Project, agentReady: Bool)] = [
            ("wakes off", { self.project(tasks: $0, wakesEnabled: false) }, true),
            ("wakes held", { self.project(tasks: $0, wakesEnabled: true, wakesUsed: 12, wakesHeld: true) }, true),
            ("agent down", { self.project(tasks: $0) }, false),
            ("coordinator session gone", { self.project(coordinatorSession: nil, tasks: $0) }, true),
        ]

        for c in cases {
            let working = c.make([task("t1", status: .working)])
            let failed = c.make([task("t1", status: .waitingOnYou, statusAt: 2000, wait: ProjectTaskWait(reason: .failed, at: 2000, requestKey: nil, detail: "err"))])
            let ready = c.make([task("t1", status: .readyForReview, statusAt: 3000)])
            let decision = c.make([task("t1", status: .waitingOnYou, statusAt: 4000, wait: ProjectTaskWait(reason: .decision, at: 4000, requestKey: nil, detail: "choose"))])

            // Foreground haptic: warning on failed task, nil on readyForReview or coordinator decision.
            XCTAssertEqual(ProjectAlertPolicy.feedback(from: marks([working], agentReady: c.agentReady), to: marks([failed], agentReady: c.agentReady)), .warning, c.name)
            XCTAssertNil(ProjectAlertPolicy.feedback(from: marks([working], agentReady: c.agentReady), to: marks([ready], agentReady: c.agentReady)), c.name)
            XCTAssertNil(ProjectAlertPolicy.feedback(from: marks([working], agentReady: c.agentReady), to: marks([decision], agentReady: c.agentReady)), c.name)

            // Off-screen ProjectAlerts: 1 alert for failed, 1 alert for round through, 0 for decision.
            var state = ProjectAlertPolicy.AlertState()
            _ = ProjectAlertPolicy.diff(board: board([working]), isAgentReady: { _ in c.agentReady }, state: &state)

            let failDiff = ProjectAlertPolicy.diff(board: board([failed]), isAgentReady: { _ in c.agentReady }, state: &state)
            XCTAssertEqual(failDiff.toPost.count, 1, c.name)
            XCTAssertEqual(failDiff.toPost.first?.item.aboutSessionId, "s-task-1", c.name)

            let throughDiff = ProjectAlertPolicy.diff(board: board([ready]), isAgentReady: { _ in c.agentReady }, state: &state)
            XCTAssertEqual(throughDiff.toPost.count, 1, c.name)
            XCTAssertEqual(throughDiff.toPost.first?.item.round, 3000, c.name)

            // Repeating the same board never double-alerts.
            let repeatDiff = ProjectAlertPolicy.diff(board: board([ready]), isAgentReady: { _ in c.agentReady }, state: &state)
            XCTAssertTrue(repeatDiff.toPost.isEmpty, c.name)

            // Decision waits never alert even in fallback (coordinator's own turn end signals).
            let decisionDiff = ProjectAlertPolicy.diff(board: board([decision]), isAgentReady: { _ in c.agentReady }, state: &state)
            XCTAssertTrue(decisionDiff.toPost.isEmpty, c.name)
        }
    }

    func testLaterFallbackDoesNotReAlertOldTasksFromWhenCoordinatorWasWorking() {
        let initial = project(tasks: [task("t1", status: .working)])
        let oldReady = project(tasks: [task("t1", status: .readyForReview, statusAt: 2000)])
        let oldFailed = project(tasks: [task("t1", status: .waitingOnYou, statusAt: 2500, wait: ProjectTaskWait(reason: .failed, at: 2500, requestKey: nil, detail: "err"))])
        let oldFailedNowWakesOff = project(tasks: [task("t1", status: .waitingOnYou, statusAt: 2500, wait: ProjectTaskWait(reason: .failed, at: 2500, requestKey: nil, detail: "err"))], wakesEnabled: false)
        let oldReadyNowWakesOff = project(tasks: [task("t1", status: .readyForReview, statusAt: 2000)], wakesEnabled: false)

        // Foreground feedback does not buzz for an old wait when wakes are toggled off later.
        XCTAssertNil(ProjectAlertPolicy.feedback(from: marks([oldFailed]), to: marks([oldFailedNowWakesOff])))

        // ProjectAlerts does not re-alert an old round when wakes are toggled off later.
        var state = ProjectAlertPolicy.AlertState()
        _ = ProjectAlertPolicy.diff(board: board([initial]), isAgentReady: { _ in true }, state: &state)
        XCTAssertTrue(ProjectAlertPolicy.diff(board: board([oldReady]), isAgentReady: { _ in true }, state: &state).toPost.isEmpty)
        XCTAssertTrue(ProjectAlertPolicy.diff(board: board([oldReadyNowWakesOff]), isAgentReady: { _ in true }, state: &state).toPost.isEmpty)
    }
}
