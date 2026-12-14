import XCTest
@testable import Leash

final class BackgroundKeepAliveTests: XCTestCase {
    func testSimulatedProgressCreepsSmoothlyWithoutStallingOrCompleting() {
        var current = BackgroundKeepAliveProgress.initialUnits
        let total = Double(BackgroundKeepAliveProgress.totalUnits)
        XCTAssertEqual(Double(current) / total, 0.02, accuracy: 0.0001)

        var atOneMinute = 0.0
        var atFiveMinutes = 0.0
        var atTenMinutes = 0.0

        // Simulate 2,000 ticks (100 minutes at 3s per tick)
        for tick in 1...2000 {
            let next = BackgroundKeepAliveProgress.nextCompletedUnits(after: current)
            XCTAssertGreaterThan(next, current, "Progress must strictly advance on tick \(tick) so iOS does not stall-expire it")
            XCTAssertLessThan(next, BackgroundKeepAliveProgress.totalUnits, "Simulated progress must never hit 100% before real completion")
            current = next
            if tick == 20 { atOneMinute = Double(current) / total }
            if tick == 100 { atFiveMinutes = Double(current) / total }
            if tick == 200 { atTenMinutes = Double(current) / total }
        }

        // Expect natural easing across typical agent turn durations
        XCTAssertGreaterThan(atOneMinute, 0.20)
        XCTAssertLessThan(atOneMinute, 0.40)
        XCTAssertGreaterThan(atFiveMinutes, 0.65)
        XCTAssertLessThan(atFiveMinutes, 0.88)
        XCTAssertGreaterThan(atTenMinutes, 0.85)
        XCTAssertLessThanOrEqual(atTenMinutes, 0.95)
    }

    func testPolicyUserInitiatedStartsImmediately() {
        let copy = BackgroundKeepAliveCopy(title: "Fix bug", subtitle: "Claude Code is working")
        let action = BackgroundKeepAlivePolicy.decide(
            enabled: true,
            hasRunningTurns: true,
            trigger: .userInitiated,
            isActiveOrPending: false,
            canSubmitInCurrentState: true,
            copy: copy
        )
        XCTAssertEqual(action, .start(copy))
    }

    func testPolicyExistingRemoteTurnStartsOnBackgroundingNotPassiveUpdate() {
        let copy = BackgroundKeepAliveCopy(title: "Mac session", subtitle: "Antigravity is working")

        // Opening app and seeing a turn started on Mac does not prematurely start while active
        let passive = BackgroundKeepAlivePolicy.decide(
            enabled: true,
            hasRunningTurns: true,
            trigger: .stateUpdate,
            isActiveOrPending: false,
            canSubmitInCurrentState: true,
            copy: copy
        )
        XCTAssertEqual(passive, .none)

        // Swiping home (.active -> .inactive) submits the continued background task
        let backgrounding = BackgroundKeepAlivePolicy.decide(
            enabled: true,
            hasRunningTurns: true,
            trigger: .backgrounding,
            isActiveOrPending: false,
            canSubmitInCurrentState: true,
            copy: copy
        )
        XCTAssertEqual(backgrounding, .start(copy))
    }

    func testPolicyUpdatesWhenAlreadyRunningAndFinishesWhenIdleOrDisabled() {
        let updated = BackgroundKeepAliveCopy(title: "2 tasks running", subtitle: "Working in background")

        XCTAssertEqual(
            BackgroundKeepAlivePolicy.decide(
                enabled: true,
                hasRunningTurns: true,
                trigger: .stateUpdate,
                isActiveOrPending: true,
                canSubmitInCurrentState: false,
                copy: updated
            ),
            .update(updated)
        )

        XCTAssertEqual(
            BackgroundKeepAlivePolicy.decide(
                enabled: true,
                hasRunningTurns: false,
                trigger: .stateUpdate,
                isActiveOrPending: true,
                canSubmitInCurrentState: false,
                copy: updated
            ),
            .finish
        )

        XCTAssertEqual(
            BackgroundKeepAlivePolicy.decide(
                enabled: false,
                hasRunningTurns: true,
                trigger: .stateUpdate,
                isActiveOrPending: true,
                canSubmitInCurrentState: true,
                copy: updated
            ),
            .finish
        )
    }

    func testPolicyNeverSubmitsWhenAlreadyInBackground() {
        let copy = BackgroundKeepAliveCopy(title: "Chat", subtitle: "Working in background")
        XCTAssertEqual(
            BackgroundKeepAlivePolicy.decide(
                enabled: true,
                hasRunningTurns: true,
                trigger: .backgrounding,
                isActiveOrPending: false,
                canSubmitInCurrentState: false,
                copy: copy
            ),
            .none
        )
    }

    func testCopyFormatsSingleMultiAndPhoneUseSessions() {
        let titled = BackgroundKeepAliveCopy.make(
            runningCount: 1,
            singleTitle: "Refactor keep-alive",
            agentLabel: "Claude Code",
            isPhoneUse: false
        )
        XCTAssertEqual(titled.title, "Refactor keep-alive")
        XCTAssertTrue(titled.subtitle.contains("Claude Code"))

        let untitled = BackgroundKeepAliveCopy.make(
            runningCount: 1,
            singleTitle: "   ",
            agentLabel: "Antigravity",
            isPhoneUse: false
        )
        XCTAssertEqual(untitled.title, "Antigravity")

        let phoneUseUntitled = BackgroundKeepAliveCopy.make(
            runningCount: 1,
            singleTitle: nil,
            agentLabel: "Claude Code",
            isPhoneUse: true
        )
        XCTAssertFalse(phoneUseUntitled.title.isEmpty)
        XCTAssertFalse(phoneUseUntitled.subtitle.isEmpty)

        let multi = BackgroundKeepAliveCopy.make(
            runningCount: 3,
            singleTitle: "Ignored",
            agentLabel: "Claude Code",
            isPhoneUse: false
        )
        XCTAssertTrue(multi.title.contains("3"))
    }
}
