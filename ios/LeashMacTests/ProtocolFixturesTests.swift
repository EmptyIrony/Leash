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
        "ProjectsPush": roundTrip(ProjectsPush.self),
        "ProjectsResult": roundTrip(ProjectsResult.self),
        "ProjectResult": roundTrip(ProjectResult.self),
        "ProjectTaskResult": roundTrip(ProjectTaskResult.self),
        "ProjectTaskDetail": roundTrip(ProjectTaskDetail.self),
        "ProjectContextResult": roundTrip(ProjectContextResult.self),
        "ProjectReport": roundTrip(ProjectReport.self),
        "ProjectCreateParams": roundTrip(ProjectCreateParams.self),
        "ProjectUpdateParams": roundTrip(ProjectUpdateParams.self),
        "ProjectIdParams": roundTrip(ProjectIdParams.self),
        "ProjectContextSetParams": roundTrip(ProjectContextSetParams.self),
        "ProjectTaskParams": roundTrip(ProjectTaskParams.self),
        "ProjectTaskReplyParams": roundTrip(ProjectTaskReplyParams.self),
        "ProjectTaskStatusParams": roundTrip(ProjectTaskStatusParams.self),
        "ProjectTaskHandoffParams": roundTrip(ProjectTaskHandoffParams.self),
        "ProjectTaskWorktreeParams": roundTrip(ProjectTaskWorktreeParams.self),
        "ProjectReportParams": roundTrip(ProjectReportParams.self),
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
        "AttachParams": roundTrip(AttachParams.self),
        "AttachResult": roundTrip(AttachResult.self),
        "HistoryParams": roundTrip(HistoryParams.self),
        "HistoryResult": roundTrip(HistoryResult.self),
        "UpdatePush": roundTrip(UpdatePush.self),
        "QuotaParams": roundTrip(QuotaParams.self),
        "MediaParams": roundTrip(MediaParams.self),
        "MediaChunk": roundTrip(MediaChunk.self),
        "BrowseParams": roundTrip(BrowseParams.self),
        "BrowseResult": roundTrip(BrowseResult.self),
        "ReadFileParams": roundTrip(ReadFileParams.self),
        "FileText": roundTrip(FileText.self),
        "FileData": roundTrip(FileData.self),
        "ReadFileChunkParams": roundTrip(ReadFileChunkParams.self),
        "FileChunk": roundTrip(FileChunk.self),
        "UploadParams": roundTrip(UploadParams.self),
        "UploadResult": roundTrip(UploadResult.self),
        "ShellParams": roundTrip(ShellParams.self),
        "ShellResult": roundTrip(ShellResult.self),
        "ShellPush": roundTrip(ShellPush.self),
        "BtwParams": roundTrip(BtwParams.self),
        "BtwAnswer": roundTrip(BtwAnswer.self),
        "AgentLogResult": roundTrip(AgentLogResult.self),
        "UsageChangedPush": roundTrip(UsageChangedPush.self),
        "NotificationPush": roundTrip(NotificationPush.self),
        "BridgeNotice": roundTrip(BridgeNotice.self),
        "ContextCompaction": roundTrip(ContextCompaction.self),
        "UndoPreviewParams": roundTrip(UndoPreviewParams.self),
        "UndoParams": roundTrip(UndoParams.self),
        "UndoPreview": roundTrip(UndoPreview.self),
        "UndoResult": roundTrip(UndoResult.self),
        "ForkParams": roundTrip(ForkParams.self),
        "ForkResult": roundTrip(ForkResult.self),
        "PhoneRequestPush": roundTrip(PhoneRequestPush.self),
        "PhoneResponse": roundTrip(PhoneResponse.self),
        "PhoneRelayFrame": roundTrip(PhoneRelayFrame.self),
        "PresenceFrame": roundTrip(PresenceFrame.self),
        "LinkPathPush": roundTrip(LinkPathPush.self),
        "WorkspaceAnnounceFrame": roundTrip(WorkspaceAnnounceFrame.self),
        "WorkspacesPush": roundTrip(WorkspacesPush.self),
        "WorkspaceRequestPush": roundTrip(WorkspaceRequestPush.self),
        "WorkspaceResponseFrame": roundTrip(WorkspaceResponseFrame.self),
        "WorkspaceCancelPush": roundTrip(WorkspaceCancelPush.self),
        "WorkspaceToolPayload": roundTrip(WorkspaceToolPayload.self),
        "WorkspaceReadResult": roundTrip(WorkspaceReadResult.self),
        "WorkspaceChangeResult": roundTrip(WorkspaceChangeResult.self),
        "WorkspaceGlobResult": roundTrip(WorkspaceGlobResult.self),
        "WorkspaceGrepResult": roundTrip(WorkspaceGrepResult.self),
        "WorkspaceBashResult": roundTrip(WorkspaceBashResult.self),
        "WorkspaceCommandState": roundTrip(WorkspaceCommandState.self),
        "WorkspaceContextArgs": roundTrip(WorkspaceContextArgs.self),
        "WorkspaceContext": roundTrip(WorkspaceContext.self),
        "WorkspaceSameComputerArgs": roundTrip(WorkspaceSameComputerArgs.self),
        "WorkspaceSameComputerResult": roundTrip(WorkspaceSameComputerResult.self),
        "SessionWorkspaceRef": roundTrip(SessionWorkspaceRef.self),
        "TurnPush": roundTrip(TurnPush.self),
        "QueuePush": roundTrip(QueuePush.self),
        "PromptCache": roundTrip(PromptCache.self),
        "PromptCachePush": roundTrip(PromptCachePush.self),
        "PromptParams": roundTrip(PromptParams.self),
        "PromptHandling": roundTrip(PromptHandling.self),
        "PromptBasis": roundTrip(PromptBasis.self),
        "PromptStatus": roundTrip(PromptStatus.self),
        "UnsendParams": roundTrip(UnsendParams.self),
        "UnsendResult": roundTrip(UnsendResult.self),
        "BulkPush": roundTrip(BulkPush.self),
        "ContinueParams": roundTrip(ContinueParams.self),
        "CancelParams": roundTrip(CancelParams.self),
        "UnqueueParams": roundTrip(UnqueueParams.self),
        "UnqueueResult": roundTrip(UnqueueResult.self),
        "RequeueParams": roundTrip(RequeueParams.self),
        "RequeueResult": roundTrip(RequeueResult.self),
        "AgentRequest": roundTrip(AgentRequest.self),
        "ResolvedPush": roundTrip(ResolvedPush.self),
        "ErrorPush": roundTrip(ErrorPush.self),
        "LeashMeta": roundTrip(LeashMeta.self),
        "CallProblem": roundTrip(CallProblem.self),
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

    /// The `update` push's hand-written fast path reads the shared sample as the generated decoder does, and as strictly.
    func testTheUpdateFastPathMatchesTheGeneratedDecoder() throws {
        let sample = try JSON.decode(Data(contentsOf: TestFixtures.protocolDirectory.appendingPathComponent("UpdatePush.json")))
        let content: JSON = ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Hi"]]
        let frame = sample.with("op", "update").with("update", content)
        XCTAssertEqual(try UpdatePush(frame: frame), try sample.decoded(as: UpdatePush.self, what: "update push"))
        for key in ["agentId", "sessionId", "epoch", "seq"] {
            XCTAssertThrowsError(try UpdatePush(frame: frame.without([key])), key) { XCTAssertTrue($0 is ProtocolError) }
        }
        XCTAssertThrowsError(try UpdatePush(frame: frame.with("seq", 1.5)), "a whole seq")
        XCTAssertThrowsError(try UpdatePush(frame: frame.with("seq", "58")), "a number")
    }

    /// The hot-path reader of `_meta.leash` reads what the generated decoder reads, and refuses what it refuses.
    func testTheLeashMetaFastPathMatchesTheGeneratedDecoder() throws {
        let sample = try JSON.decode(Data(contentsOf: TestFixtures.protocolDirectory.appendingPathComponent("LeashMeta.json")))
        let update: JSON = ["sessionUpdate": "tool_call", "_meta": ["leash": sample]]
        XCTAssertEqual(try LeashMeta.of(update), try sample.decoded(as: LeashMeta.self, what: "leash"))
        XCTAssertNil(try LeashMeta.of(["sessionUpdate": "agent_message_chunk"]))
        XCTAssertNil(try LeashMeta.of(["_meta": ["other": 1]]))
        XCTAssertEqual(try LeashMeta.of(["_meta": ["leash": ["synthetic": true, "later": 1]]])?.synthetic, true)
        let bad: [JSON] = [
            "yes", ["synthetic": "true"], ["clientId": 3],
            ["tool": ["adds": 1, "dels": 0, "created": false]],
            ["tool": ["adds": -1, "dels": 0, "created": false, "commit": false]],
            ["tool": ["adds": 1.5, "dels": 0, "created": false, "commit": false]],
        ]
        for l in bad {
            let u: JSON = ["_meta": ["leash": l]]
            XCTAssertThrowsError(try LeashMeta.of(u), "\(l)") { XCTAssertTrue($0 is ProtocolError) }
            XCTAssertNil(LeashMeta.orNil(u))
        }
    }

    /// The bridge/readFile results are read by hand (no Codable round trip of the payload), as the generated decoder reads
    /// them; their base64 is decoded strictly.
    func testTheFileResultsAreReadLikeTheGeneratedDecoderReadsThem() throws {
        let dir = TestFixtures.protocolDirectory
        let data = try JSON.decode(Data(contentsOf: dir.appendingPathComponent("FileData.json")))
        XCTAssertEqual(try FileData(result: data), try data.decoded(as: FileData.self, what: "file"))
        let chunk = try JSON.decode(Data(contentsOf: dir.appendingPathComponent("FileChunk.json")))
        XCTAssertEqual(try FileChunk(result: chunk), try chunk.decoded(as: FileChunk.self, what: "chunk"))
        for key in ["path", "size", "mimeType", "binary", "data"] {
            XCTAssertThrowsError(try FileData(result: data.without([key])), key) { XCTAssertTrue($0 is ProtocolError) }
        }
        XCTAssertThrowsError(try FileChunk(result: chunk.with("eof", 1)), "a bool")
        XCTAssertThrowsError(try FileChunk(result: chunk.with("offset", 0.5)), "a whole offset")

        XCTAssertEqual(try decodeBase64("", what: "file"), Data())
        XCTAssertEqual(try decodeBase64("aA==", what: "file"), Data("h".utf8))
        XCTAssertEqual(try decodeBase64("aGk=", what: "file"), Data("hi".utf8))
        XCTAssertEqual(try decodeBase64("aGlp", what: "file"), Data("hii".utf8))
        for bad in ["aGk", "aG=k", "aGk=\n", "aGk-", "YWJjZGVm\n\n\n\n", "====", "a===", "aG==aG==", "aGl=", "AB==", "aé=="] {
            XCTAssertThrowsError(try decodeBase64(bad, what: "file"), bad) { XCTAssertTrue($0 is ProtocolError) }
        }
    }

    /// A bridge error names its kind; the app words it, and its agent by the app's name for it.
    func testABridgeErrorIsWordedFromItsKind() throws {
        let sample = try JSON.decode(Data(contentsOf: TestFixtures.protocolDirectory.appendingPathComponent("CallProblem.json")))
        let p = try sample.decoded(as: CallProblem.self, what: "error")
        let e = BridgeError(code: -32041, message: "codex is not running", problem: p, agentName: "Codex")
        XCTAssertEqual(e.holder, "cli")
        XCTAssertTrue(e.localizedDescription.contains("Codex"), e.localizedDescription)
        XCTAssertEqual(BridgeError(code: -32602, message: "invalid params").localizedDescription, "invalid params", "an agent's own error stays as it is")
    }

    /// Messages with ACP content beside their typed fields decode without it, and the content stays as it came.
    func testLooseContentStaysBesideTheTypedFields() throws {
        let result = try JSON.decode(Data(contentsOf: TestFixtures.protocolDirectory.appendingPathComponent("AttachResult.json")))
        let events: JSON = [["seq": 57, "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "x"]]]]
        let full = result.with("events", events).with("configOptions", nil).with("pending", [])
        let a = try full.without(AppModel.attachContentKeys).decoded(as: AttachResult.self, what: "attach")
        XCTAssertEqual(a.lastSeq, 57)
        XCTAssertEqual(a.queue.map { QueuedMessage($0) }.map(\.imageCount), [1])
        XCTAssertEqual(full["events"], events)

        let request = try JSON.decode(Data(contentsOf: TestFixtures.protocolDirectory.appendingPathComponent("AgentRequest.json")))
        let r = try request.decoded(as: AgentRequest.self, what: "request")
        let req = PendingRequest(r, params: ["toolCall": ["title": "Bash"]])
        XCTAssertTrue(req.isPermission)
        XCTAssertEqual(req.toolTitle, "Bash")
        XCTAssertEqual(req.subagent?.agentType, "Explore")
        XCTAssertEqual(req.createdAt?.timeIntervalSince1970 ?? 0, 1797299200, accuracy: 0.001)

        let missingReason: JSON = ["key": "claude:r3", "sessionId": "s"]
        XCTAssertThrowsError(try missingReason.decoded(as: ResolvedPush.self, what: "resolved"), "the reason is required")
    }

    func testAbsentOptionalsAreLeftOut() throws {
        let sent = try JSON(encoding: UsageBudgetParams(key: "k", mode: .auto, usd: nil))
        XCTAssertEqual(sent, ["key": "k", "mode": "auto"])
        XCTAssertNil(try JSON(encoding: QuotaResult(quota: nil, error: "quota disabled"))["quota"])
    }
}
