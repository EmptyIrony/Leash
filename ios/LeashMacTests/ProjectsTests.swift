import XCTest
@testable import Leash

/// The sample projects the screens can be tried on, and the conversations that belong to a project.
@MainActor
final class ProjectsTests: XCTestCase {
    func testSampleProjectsAgreeWithThemselves() throws {
        let sample = SampleProjects()
        XCTAssertEqual(sample.board.waiting, sample.board.projects.reduce(0) { $0 + $1.counts.waiting })
        for p in sample.board.projects {
            XCTAssertEqual(p.counts.total, p.tasks.count)
            for t in p.tasks {
                XCTAssertEqual(t.wait != nil, t.status == .waitingOnYou, t.id)
                XCTAssertEqual(t.running, t.spans.last.map { $0.end == nil } ?? false, t.id)
                XCTAssertNoThrow(try sample.detail(t.id, in: p.id))
            }
            for r in p.reports { XCTAssertEqual(try sample.report(r.id).head, r) }
        }
    }

    func testSampleAnswerAndArchive() throws {
        var sample = SampleProjects()
        let (task, request) = try XCTUnwrap(sample.requests.first)
        sample.answered(request.key)
        XCTAssertNil(sample.requests[task])
        XCTAssertEqual(sample.board.projects.flatMap(\.tasks).first { $0.id == task }?.status, .working)

        let id = try XCTUnwrap(sample.board.projects.first?.id)
        sample.archive(id)
        XCTAssertFalse(sample.board.projects.contains { $0.id == id })
        sample.restore(id)
        XCTAssertTrue(sample.board.projects.contains { $0.id == id })
        XCTAssertFalse(sample.board.archived.contains { $0.id == id })
    }

    /// The bridge does not list a coordinator nobody has written to: the board says whose it is.
    func testAnUnlistedCoordinatorHasItsProjectsAgent() throws {
        let model = AppModel(persisting: false)
        model.handle(try BridgeFrames.ready(agents: [BridgeFrames.agent("agy"), BridgeFrames.agent("claude"), BridgeFrames.agent("codex")]))
        model.handle(try BridgeFrames.push("projects", TestFixtures.protocolSample(ProjectsPush.self)))
        XCTAssertTrue(model.sessions.isEmpty)
        XCTAssertEqual(model.store(for: "s-claude-4").agent, "claude", "the coordinator")
        XCTAssertEqual(model.store(for: "s-claude-3").agent, "claude", "its earlier conversation")
        XCTAssertEqual(model.store(for: "s-claude-5").agent, "claude", "a task")
        XCTAssertEqual(model.store(for: "s-codex-3").agent, "codex", "the agent that had the task before")
    }

    func testAStoreMadeBeforeTheBoardTakesItsAgentAndKeepsTheRest() throws {
        let model = AppModel(persisting: false)
        let store = model.store(for: "s-claude-4")
        store.ingest(seq: 1, update: ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Hello"]])
        store.attached = true
        model.setDraft("not sent yet", for: "s-claude-4")
        model.handle(try BridgeFrames.push("projects", TestFixtures.protocolSample(ProjectsPush.self)))
        XCTAssertEqual(store.agent, "claude")
        XCTAssertTrue(model.store(for: "s-claude-4") === store)
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertTrue(store.attached)
        XCTAssertEqual(model.drafts["s-claude-4"], "not sent yet")
    }

    func testTheListAndTheTeamBoardSettleAStoreToo() throws {
        let model = AppModel(persisting: false)
        let (listed, thread, retired) = (model.store(for: "listed"), model.store(for: "s-codex-2"), model.store(for: "s-codex-1"))
        listed.attached = true
        model.applySessions([SessionSummary(id: "listed", agent: "claude", cwd: "/w", title: nil, updatedAt: nil, running: false, pendingCount: 0)], failed: [])
        XCTAssertEqual(listed.agent, "claude")
        model.applyTeamBoard(try JSON(encoding: TestFixtures.protocolSample(BoardSnapshot.self)))
        XCTAssertEqual(thread.agent, "codex")
        XCTAssertEqual(retired.agent, "codex")
    }

    func testApplySessionsFillsMissingStoreTitleWithoutOverwritingExisting() throws {
        let model = AppModel(persisting: false)
        let store = model.store(for: "s-agy-1")
        XCTAssertNil(store.title)
        XCTAssertNil(store.cwd)

        // Blank title in the list does not populate store.title.
        model.applySessions([SessionSummary(id: "s-agy-1", agent: "agy", cwd: "", title: "", updatedAt: nil, running: false, pendingCount: 0)], failed: [])
        XCTAssertNil(store.title)
        XCTAssertNil(store.cwd)

        // First non-empty list title and cwd fill the cached store.
        model.applySessions([SessionSummary(id: "s-agy-1", agent: "agy", cwd: "/w", title: "List title...", updatedAt: nil, running: false, pendingCount: 0)], failed: [])
        XCTAssertEqual(store.title, "List title...")
        XCTAssertEqual(store.cwd, "/w")

        // A session_info push upgrades the store title, and a subsequent list row must not overwrite it.
        model.handle(try BridgeFrames.push("session_info", SessionInfoPush(agentId: "agy", sessionId: "s-agy-1", title: "Better title", updatedAt: nil)))
        XCTAssertEqual(store.title, "Better title")
        model.applySessions([SessionSummary(id: "s-agy-1", agent: "agy", cwd: "/w", title: "Stale list title...", updatedAt: nil, running: false, pendingCount: 0)], failed: [])
        XCTAssertEqual(store.title, "Better title")
    }

    func testNotificationLink() {
        XCTAssertEqual(ProjectAlerts.link(project: "p1", task: "t2"), "leash://project?id=p1&task=t2")
        XCTAssertEqual(ProjectAlerts.link(project: "p1", task: nil), "leash://project?id=p1")
    }

    func testTaskWorktreePathDetection() {
        XCTAssertTrue(SessionSummary.isTaskWorktreePath("/Users/me/.leash/worktrees/0c5c68b6/f7a947"))
        XCTAssertTrue(SessionSummary.isTaskWorktreePath("/Users/me/.leash/worktrees/0c5c68b6/f7a947/ios"))
        XCTAssertTrue(SessionSummary.isTaskWorktreePath("/Users/me/.leash/worktrees"))
        XCTAssertTrue(SessionSummary.isTaskWorktreePath("~/.leash/worktrees/0c5c68b6/2e04e2"))
        XCTAssertTrue(SessionSummary.isTaskWorktreePath("C:\\Users\\me\\.leash\\worktrees\\0c5c68b6\\f7a947"))
        XCTAssertFalse(SessionSummary.isTaskWorktreePath("/Users/me/workspace/Leash"))
        XCTAssertFalse(SessionSummary.isTaskWorktreePath("/Users/me/worktrees/feature"))
        XCTAssertFalse(SessionSummary.isTaskWorktreePath("/Users/me/.leash/projects"))
        XCTAssertFalse(SessionSummary.isTaskWorktreePath("/Users/me/.leash/worktrees-backup/a"))
        XCTAssertFalse(SessionSummary.isTaskWorktreePath("/Users/me/my.leash/worktrees/a"))
        XCTAssertFalse(SessionSummary.isTaskWorktreePath(""))
    }

    func testRecentFoldersExcludeWorktreesAndFillLimitWithRealFolders() {
        let model = AppModel(persisting: false)
        let activeRef = SessionProjectRef(id: "p1", name: "Leash", taskId: "t1", earlier: false, archived: false)
        let archivedRef = SessionProjectRef(id: "p1", name: "Leash", taskId: "t2", earlier: false, archived: true)
        let coordRef = SessionProjectRef(id: "p1", name: "Leash", taskId: nil, earlier: false, archived: false)

        var list: [SessionSummary] = [
            SessionSummary(id: "wt-active", agent: "agy", cwd: "/Users/me/.leash/worktrees/0c5c68b6/t1", title: nil, updatedAt: nil, running: false, pendingCount: 0, project: activeRef),
            SessionSummary(id: "wt-archived", agent: "agy", cwd: "/Users/me/.leash/worktrees/0c5c68b6/t2", title: nil, updatedAt: nil, running: false, pendingCount: 0, project: archivedRef),
            SessionSummary(id: "wt-orphan", agent: "agy", cwd: "/Users/me/.leash/worktrees/0c5c68b6/orphan", title: nil, updatedAt: nil, running: false, pendingCount: 0, project: nil),
        ]
        // Precede real folders with more than 12 distinct worktrees so pre-filtering truncation would starve real folders.
        for i in 1...14 {
            list.append(SessionSummary(id: "wt-\(i)", agent: "agy", cwd: "/Users/me/.leash/worktrees/p\(i)/t\(i)", title: nil, updatedAt: nil, running: false, pendingCount: 0))
        }
        // Project's own main folder (coordinator) + normal real folders (13 total -> limit is 12).
        list.append(SessionSummary(id: "coord", agent: "agy", cwd: "/Users/me/workspace/Leash", title: nil, updatedAt: nil, running: false, pendingCount: 0, project: coordRef))
        for i in 1...12 {
            list.append(SessionSummary(id: "real-\(i)", agent: "agy", cwd: "/Users/me/workspace/repo-\(i)", title: nil, updatedAt: nil, running: false, pendingCount: 0))
        }
        model.applySessions(list, failed: [])

        let recents = model.recentFolders(agent: "agy")
        XCTAssertEqual(recents.count, 12)
        XCTAssertEqual(recents.first, "/Users/me/workspace/Leash")
        XCTAssertEqual(recents.last, "/Users/me/workspace/repo-11")
        XCTAssertTrue(recents.allSatisfy { !SessionSummary.isTaskWorktreePath($0) })

        let unified = MacWorkspaceMapper.unifiedRecentWorkspaces(in: model)
        XCTAssertEqual(unified.count, 13)
        XCTAssertTrue(unified.allSatisfy { !SessionSummary.isTaskWorktreePath($0.canonicalPath) })
    }

    func testConversationListHidesTaskWorktreesWithExceptions() {
        let archivedRef = SessionProjectRef(id: "p1", name: "Leash", taskId: "t1", earlier: false, archived: true)
        let activeCoord = SessionSummary(id: "coord", agent: "agy", cwd: "/Users/me/workspace/Leash", title: nil, updatedAt: nil, running: false, pendingCount: 0,
                                         project: SessionProjectRef(id: "p1", name: "Leash", taskId: nil, earlier: false, archived: false))
        let archivedWt = SessionSummary(id: "wt-arch", agent: "agy", cwd: "/Users/me/.leash/worktrees/p1/t1", title: nil, updatedAt: nil, running: true, pendingCount: 0, project: archivedRef)
        let orphanWt = SessionSummary(id: "wt-orph", agent: "agy", cwd: "/Users/me/.leash/worktrees/p1/t2", title: nil, updatedAt: nil, running: false, pendingCount: 0)
        let waitingWt = SessionSummary(id: "wt-wait", agent: "agy", cwd: "/Users/me/.leash/worktrees/p1/t3", title: nil, updatedAt: nil, running: true, pendingCount: 1)
        let real = SessionSummary(id: "real", agent: "agy", cwd: "/Users/me/workspace/Leash", title: nil, updatedAt: nil, running: false, pendingCount: 0)

        XCTAssertTrue(activeCoord.hiddenInConversationList(hiddenThreadSids: [], searching: false, showThreadSessions: false))
        XCTAssertTrue(archivedWt.hiddenInConversationList(hiddenThreadSids: [], searching: false, showThreadSessions: false))
        XCTAssertTrue(orphanWt.hiddenInConversationList(hiddenThreadSids: [], searching: false, showThreadSessions: false))
        XCTAssertFalse(real.hiddenInConversationList(hiddenThreadSids: [], searching: false, showThreadSessions: false))

        // Exceptions: waiting on user, searching, showThreadSessions, and selected row on Mac.
        XCTAssertFalse(waitingWt.hiddenInConversationList(hiddenThreadSids: [], searching: false, showThreadSessions: false))
        XCTAssertFalse(orphanWt.hiddenInConversationList(hiddenThreadSids: [], searching: true, showThreadSessions: false))
        XCTAssertFalse(orphanWt.hiddenInConversationList(hiddenThreadSids: [], searching: false, showThreadSessions: true))
        XCTAssertFalse(orphanWt.hiddenInConversationList(hiddenThreadSids: [], searching: false, showThreadSessions: false, selection: "wt-orph"))
    }

    func testApproveAllMessageAppendsCoordinatorNoteOnlyForProjectCoordinator() throws {
        let model = AppModel(persisting: false)
        model.handle(try BridgeFrames.push("projects", TestFixtures.protocolSample(ProjectsPush.self)))

        let note = String(localized: "The project’s tasks follow, including those already running, except where you set a task’s mode yourself.")
        let bypassBase = String(localized: "Claude Code will run every command and edit in this conversation without asking you first.")
        let turboBase = String(localized: "Every command and edit the agent asks for in this conversation will be approved automatically on the computer running the bridge.")

        // Current project coordinator gets the extra sentence for both Bypass and Turbo.
        for (mode, base) in [("bypassPermissions", bypassBase), ("turbo", turboBase)] {
            let coordMsg = ModeNames.approveAllMessage(mode: mode, sessionId: "s-claude-4", in: model)
            XCTAssertTrue(coordMsg.hasPrefix(base))
            XCTAssertTrue(coordMsg.hasSuffix(note))
            XCTAssertNotEqual(coordMsg, base)

            // Task, earlier coordinator, and plain conversations keep today's text unchanged.
            XCTAssertEqual(ModeNames.approveAllMessage(mode: mode, sessionId: "s-claude-5", in: model), base, "task")
            XCTAssertEqual(ModeNames.approveAllMessage(mode: mode, sessionId: "s-claude-3", in: model), base, "earlier coordinator")
            XCTAssertEqual(ModeNames.approveAllMessage(mode: mode, sessionId: "plain-session", in: model), base, "plain conversation")
        }

        // Fallback via SessionProjectRef when projectsBoard is not loaded yet.
        let listOnly = AppModel(persisting: false)
        listOnly.applySessions([
            SessionSummary(id: "coord", agent: "claude", cwd: "/w", title: nil, updatedAt: nil, running: false, pendingCount: 0,
                           project: SessionProjectRef(id: "p1", name: "Leash", taskId: nil, earlier: false, archived: false)),
            SessionSummary(id: "task", agent: "claude", cwd: "/w", title: nil, updatedAt: nil, running: false, pendingCount: 0,
                           project: SessionProjectRef(id: "p1", name: "Leash", taskId: "t1", earlier: false, archived: false)),
            SessionSummary(id: "archived", agent: "claude", cwd: "/w", title: nil, updatedAt: nil, running: false, pendingCount: 0,
                           project: SessionProjectRef(id: "p2", name: "Old", taskId: nil, earlier: false, archived: true)),
            SessionSummary(id: "plain", agent: "claude", cwd: "/w", title: nil, updatedAt: nil, running: false, pendingCount: 0),
        ], failed: [])
        XCTAssertTrue(ModeNames.approveAllMessage(mode: "turbo", sessionId: "coord", in: listOnly).hasSuffix(note))
        XCTAssertEqual(ModeNames.approveAllMessage(mode: "turbo", sessionId: "task", in: listOnly), turboBase)
        XCTAssertEqual(ModeNames.approveAllMessage(mode: "turbo", sessionId: "archived", in: listOnly), turboBase)
        XCTAssertEqual(ModeNames.approveAllMessage(mode: "turbo", sessionId: "plain", in: listOnly), turboBase)
    }
}
