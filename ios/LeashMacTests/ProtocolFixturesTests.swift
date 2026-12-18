import Foundation
import XCTest
@testable import Leash

/// Every sample in the repo-root `fixtures/protocol` (written by bridge-rs from its types) decodes into the generated
/// type in BridgeProtocol.swift and encodes back to the same JSON, so the Rust, Swift and Kotlin copies agree on the
/// wire. See fixtures/README.md.
final class ProtocolFixturesTests: XCTestCase {
    private static let roundTrips: [String: (Data) throws -> Data] = [
        "UsageReport": roundTrip(UsageReport.self),
        "UsageQueryParams": roundTrip(UsageQueryParams.self),
        "UsageBudgetParams": roundTrip(UsageBudgetParams.self),
        "UsageBudgetResult": roundTrip(UsageBudgetResult.self),
        "QuotaInfo": roundTrip(QuotaInfo.self),
        "QuotaPush": roundTrip(QuotaPush.self),
        "QuotaResult": roundTrip(QuotaResult.self),
        "BoardSnapshot": roundTrip(BoardSnapshot.self),
        "TeamPush": roundTrip(TeamPush.self),
        "TeamThreadResult": roundTrip(TeamThreadResult.self),
        "TeamScheduleResult": roundTrip(TeamScheduleResult.self),
        "TeamSettingsResult": roundTrip(TeamSettingsResult.self),
        "TeamStartParams": roundTrip(TeamStartParams.self),
        "TeamSendParams": roundTrip(TeamSendParams.self),
        "TeamHandOverParams": roundTrip(TeamHandOverParams.self),
        "TeamThreadParams": roundTrip(TeamThreadParams.self),
        "TeamApproveParams": roundTrip(TeamApproveParams.self),
        "TeamRenameParams": roundTrip(TeamRenameParams.self),
        "TeamSettingsParams": roundTrip(TeamSettingsParams.self),
        "TeamScheduleParams": roundTrip(TeamScheduleParams.self),
        "TeamScheduleIdParams": roundTrip(TeamScheduleIdParams.self),
        "AgentFlagsPush": roundTrip(AgentFlagsPush.self),
        "AgentParams": roundTrip(AgentParams.self),
        "AgentPush": roundTrip(AgentPush.self),
        "AgentUpdatePush": roundTrip(AgentUpdatePush.self),
        "AgentUpdateResult": roundTrip(AgentUpdateResult.self),
        "AgentsResult": roundTrip(AgentsResult.self),
        "AutoApproveParams": roundTrip(AutoApproveParams.self),
        "AutoApproveResult": roundTrip(AutoApproveResult.self),
        "BridgeInfo": roundTrip(BridgeInfo.self),
        "DeskPush": roundTrip(DeskPush.self),
        "DetachParams": roundTrip(DetachParams.self),
        "NoticedParams": roundTrip(NoticedParams.self),
        "OkResult": roundTrip(OkResult.self),
        "OrchestratorParams": roundTrip(OrchestratorParams.self),
        "OrchestratorResult": roundTrip(OrchestratorResult.self),
        "ReadParams": roundTrip(ReadParams.self),
        "SessionCreatedPush": roundTrip(SessionCreatedPush.self),
        "SessionFlagsPush": roundTrip(SessionFlagsPush.self),
        "SessionInfoPush": roundTrip(SessionInfoPush.self),
        "SessionList": roundTrip(SessionList.self),
        "SessionLockedPush": roundTrip(SessionLockedPush.self),
        "SessionRead": roundTrip(SessionRead.self),
        "SessionRewoundPush": roundTrip(SessionRewoundPush.self),
        "SessionUnlockedPush": roundTrip(SessionUnlockedPush.self),
    ]

    private static func roundTrip<T: Codable>(_ type: T.Type) -> (Data) throws -> Data {
        { data in try JSONEncoder().encode(JSONDecoder().decode(T.self, from: data)) }
    }

    func testEverySampleRoundTripsThroughItsType() throws {
        let dir = TestFixtures.protocolDirectory
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".json") }
            .map { String($0.dropLast(".json".count)) }
        XCTAssertEqual(Set(names), Set(Self.roundTrips.keys), "each sample needs a type here, and each type a sample")
        for (name, roundTrip) in Self.roundTrips {
            let data = try Data(contentsOf: dir.appendingPathComponent("\(name).json"))
            XCTAssertEqual(try JSON.decode(roundTrip(data)), try JSON.decode(data), name)
        }
    }

    func testDecodingIsStrict() throws {
        let missing: JSON = ["key": "claude:claude:5h"]
        XCTAssertThrowsError(try missing.decoded(as: UsageBudgetParams.self, what: "params")) { XCTAssertTrue($0 is ProtocolError) }
        let unknownKind: JSON = ["key": "claude:claude:5h", "mode": "sometimes"]
        XCTAssertThrowsError(try unknownKind.decoded(as: UsageBudgetParams.self, what: "params"))
        let wrongType: JSON = ["key": "claude:claude:5h", "mode": "custom", "usd": "12"]
        XCTAssertThrowsError(try wrongType.decoded(as: UsageBudgetParams.self, what: "params"))

        let extra: JSON = ["key": "k", "mode": "custom", "usd": nil, "later": 1]
        let read = try extra.decoded(as: UsageBudgetParams.self, what: "params")
        XCTAssertEqual(read.mode, .custom)
        XCTAssertNil(read.usd, "null reads as absent; unknown keys are skipped")
    }

    /// The shared board sample as the views get it: kinds become the views' cases, words are the app's own.
    @MainActor
    func testTheBoardSampleBecomesTheViewsBoard() throws {
        let data = try Data(contentsOf: TestFixtures.protocolDirectory.appendingPathComponent("BoardSnapshot.json"))
        let snapshot = try JSONDecoder().decode(BoardSnapshot.self, from: data)
        let b = TeamModel.live(snapshot, app: AppModel.shared)
        XCTAssertEqual(b.members.map(\.id), ["claude", "codex"])
        XCTAssertEqual(b.presence(of: "claude"), .working)
        XCTAssertTrue(b.member("codex")?.isRemote == true)
        XCTAssertEqual(b.done.count, 1)
        XCTAssertTrue(b.done.allSatisfy(\.merged))
        let t = try XCTUnwrap(b.thread("a1b2c3"))
        XCTAssertEqual(t.approval?.reason, .offline)
        XCTAssertEqual(t.next, .handOver(to: "claude"))
        XCTAssertEqual(t.earlier["codex"], ["s-codex-1"])
        XCTAssertTrue(t.scheduled)
        XCTAssertEqual(t.entries.count, 8)
        guard case .you(_, let files, let images) = t.entries[0].kind else { return XCTFail("you") }
        XCTAssertEqual(files.map(\.path), ["/Users/me/game/save.json"])
        XCTAssertEqual(images, 1)
        guard case .passed(let from, let to, _) = t.entries[4].kind else { return XCTFail("passed") }
        XCTAssertEqual([from, to], ["codex", "codex"])
        guard case .problem = t.entries[7].kind else { return XCTFail("problem") }
        XCTAssertEqual(b.schedules.first?.repeatRule, .weekdays)
        XCTAssertEqual(b.schedules.first?.hour, 8)
        XCTAssertNil(b.schedules.last?.days)
    }

    /// The hello and list samples as the screens get them.
    func testTheHelloAndListSamplesBecomeTheScreensModels() throws {
        let info = try TestFixtures.protocolSample(BridgeInfo.self)
        let agents = info.agents.map { AgentInfo($0) }
        XCTAssertEqual(agents.map(\.id), info.agents.map(\.id))
        for (a, s) in zip(agents, info.agents) {
            XCTAssertEqual(a.state, s.state.rawValue)
            XCTAssertEqual(a.undo, s.undo)
            XCTAssertEqual(a.update, s.update)
            XCTAssertEqual(a.error, s.error)
        }

        // a missing agent says what to run, the bridge's command shown as it is
        let codex = try XCTUnwrap(TestFixtures.protocolSample(AgentsResult.self).agents.first { $0.id == "codex" }?.error)
        let run = try XCTUnwrap(codex.install?.first?.run)
        XCTAssertTrue(codex.text.contains(run))
        XCTAssertEqual(codex.text.components(separatedBy: "\n").count, 3, "the heading, then each way")

        let list = try TestFixtures.protocolSample(SessionList.self)
        let rows = list.sessions.map { SessionSummary($0) }
        XCTAssertEqual(rows.map(\.id), list.sessions.map(\.sessionId))
        for (row, e) in zip(rows, list.sessions) {
            XCTAssertEqual(row.agent, e.agent)
            XCTAssertEqual(row.running, e.running || e.subagents > 0)
            XCTAssertEqual(row.pendingCount, e.pending)
            XCTAssertEqual(row.thread, e.thread?.title)
            XCTAssertEqual(row.updatedAt == nil, e.updatedAt == nil, "updatedAt is ISO 8601")
            XCTAssertEqual(row.turnEndedAt?.timeIntervalSince1970 ?? -1, e.turnEndedAt.map { $0 / 1000 } ?? -1, accuracy: 0.001)
        }
    }

    func testAbsentOptionalsAreLeftOut() throws {
        let sent = try JSON(encoding: UsageBudgetParams(key: "k", mode: .auto, usd: nil))
        XCTAssertEqual(sent, ["key": "k", "mode": "auto"])
        XCTAssertNil(try JSON(encoding: QuotaResult(quota: nil, error: "quota disabled"))["quota"])
    }
}
