import Foundation
import XCTest
@testable import Leash

@MainActor
final class MacSplitInspectorTests: XCTestCase {
    private func makeModelWithTwoSessions() -> (model: AppModel, primary: ChatStore, split: ChatStore) {
        let model = AppModel(persisting: false)
        model.connection = .connected
        model.agents = [
            AgentInfo(id: "claude", label: "Claude Code", state: "ready", error: nil, home: "/Users/tester", name: nil, imageInput: true),
            AgentInfo(id: "codex", label: "Codex", state: "ready", error: nil, home: "/Users/remote", name: nil, imageInput: false),
        ]
        model.sessions = [
            SessionSummary(id: "s-primary", agent: "claude", cwd: "/Users/tester/repo-a", title: "Primary", updatedAt: Date(), running: false, pendingCount: 0),
            SessionSummary(id: "s-split", agent: "codex", cwd: "/Users/remote/repo-b", title: "Split", updatedAt: Date(), running: false, pendingCount: 0),
        ]
        let primary = model.store(for: "s-primary")
        let split = model.store(for: "s-split")
        return (model, primary, split)
    }

    private func makeChanges(path: String, old: String = "a\n", new: String = "b\n") -> TurnChanges {
        let tool = ToolItem(toolCallId: "tc-\(UUID().uuidString)")
        tool.kind = "edit"
        tool.status = "completed"
        tool.editedPath = path
        tool.locations = [path]
        tool.content = [.diff(path: path, old: old, new: new)]
        var group = ActivityGroup(id: UUID())
        group.steps = [.tool(tool)]
        var changes = TurnChanges(group)!
        changes.canCommit = true
        return changes
    }

    func testFileOpenedFromSecondConversationResolvesToItsAgentFolderAndSession() {
        let (model, primary, split) = makeModelWithTwoSessions()
        let nav = MacNavigation()
        nav.select("s-primary")
        nav.openSplitView(sessionId: "s-split")

        nav.inspectFile("README.md", sessionId: "s-split")

        XCTAssertTrue(nav.showInspector)
        XCTAssertEqual(nav.inspectorTab, .files)
        guard let target = nav.inspectorTarget else {
            return XCTFail("Expected inspectorTarget to be set")
        }
        guard case .file(let path, let sid) = target else {
            return XCTFail("Expected .file target")
        }
        XCTAssertEqual(path, "README.md")
        XCTAssertEqual(sid, "s-split")

        let resolved = target.resolveStore(primary: primary, in: model)
        XCTAssertTrue(resolved === split)
        XCTAssertEqual(resolved.agent, "codex")
        XCTAssertEqual(resolved.cwd, "/Users/remote/repo-b")
        XCTAssertEqual(resolved.sessionId, "s-split")

        // Same relative path in the primary conversation has a distinct preview identity.
        let primaryTarget = MacInspectorTarget.file("README.md", sessionId: "s-primary")
        XCTAssertNotEqual(target.id, primaryTarget.id)

        // Back clears the target and stays on the Files tab, matching existing behaviour.
        nav.clearInspectorTarget()
        XCTAssertNil(nav.inspectorTarget)
        XCTAssertEqual(nav.inspectorTab, .files)
    }

    func testChangesAndCommitFromSecondConversationUseItsStoreFolderAndSession() {
        let (model, primary, split) = makeModelWithTwoSessions()
        let nav = MacNavigation()
        nav.select("s-primary")
        nav.openSplitView(sessionId: "s-split")

        let splitChanges = makeChanges(path: "/Users/remote/repo-b/src/main.swift")
        nav.inspectChanges(splitChanges, sessionId: "s-split")

        XCTAssertTrue(nav.showInspector)
        XCTAssertEqual(nav.inspectorTab, .changes)
        guard let target = nav.inspectorTarget else {
            return XCTFail("Expected inspectorTarget to be set")
        }
        guard case .changes(let changes, let sid) = target else {
            return XCTFail("Expected .changes target")
        }
        XCTAssertEqual(sid, "s-split")
        XCTAssertEqual(changes.files.map(\.path), ["/Users/remote/repo-b/src/main.swift"])

        let resolved = target.resolveStore(primary: primary, in: model)
        XCTAssertTrue(resolved === split)
        XCTAssertEqual(resolved.agent, "codex")
        XCTAssertEqual(resolved.cwd, "/Users/remote/repo-b")
        XCTAssertEqual(resolved.sessionId, "s-split")

        // Relative path formatting uses the second conversation's folder, not the primary's.
        XCTAssertEqual(changes.files[0].relative(to: resolved.cwd), "src/main.swift")
        XCTAssertEqual(MacInspectorPanel.commitPrompt(for: changes, cwd: resolved.cwd),
                       String(localized: "Commit the changes from your last turn: src/main.swift"))

        // Commit writes to the second conversation's outbox with its agent and relative path, never the primary's.
        MacChatHostView.commitChanges(changes, in: resolved, model: model)
        let splitItems = model.outbox.items(in: "s-split")
        XCTAssertEqual(splitItems.count, 1)
        XCTAssertEqual(splitItems[0].sessionId, "s-split")
        XCTAssertEqual(splitItems[0].agent, "codex")
        XCTAssertEqual(splitItems[0].text, String(localized: "Commit the changes from your last turn: src/main.swift"))
        XCTAssertTrue(model.outbox.items(in: "s-primary").isEmpty)

        // Following a file link inside those diffs keeps the second conversation's session ID.
        nav.inspectFile("src/main.swift", sessionId: target.sessionId)
        XCTAssertEqual(nav.inspectorTarget?.sessionId, "s-split")
    }

    func testSwapPreservesInspectorTargetAndItsConversation() {
        let (model, primary, split) = makeModelWithTwoSessions()
        let nav = MacNavigation()
        nav.select("s-primary")
        nav.openSplitView(sessionId: "s-split")

        // Target opened from second conversation survives swap and still resolves to s-split (now primary).
        nav.inspectFile("README.md", sessionId: "s-split")
        nav.swapSplit(with: "s-split") { nav.select($0) }

        XCTAssertEqual(nav.selection, "s-split")
        XCTAssertEqual(nav.splitSessionId, "s-primary")
        XCTAssertEqual(nav.inspectorTarget?.sessionId, "s-split")
        XCTAssertTrue(nav.inspectorTarget?.resolveStore(primary: split, in: model) === split)

        // Target opened from the other conversation also survives swap back (now in the split slot).
        nav.inspectFile("notes.md", sessionId: "s-primary")
        nav.swapSplit()

        XCTAssertEqual(nav.selection, "s-primary")
        XCTAssertEqual(nav.splitSessionId, "s-split")
        XCTAssertEqual(nav.inspectorTarget?.sessionId, "s-primary")
        XCTAssertTrue(nav.inspectorTarget?.resolveStore(primary: primary, in: model) === primary)
    }

    func testClosingSplitAndLeavingConversationDropGoneTargets() {
        let nav = MacNavigation()
        nav.select("s-primary")
        nav.openSplitView(sessionId: "s-split")

        // Closing the split/inspector panel drops a target belonging to the second conversation.
        nav.inspectFile("README.md", sessionId: "s-split")
        XCTAssertEqual(nav.inspectorTarget?.sessionId, "s-split")
        nav.showInspector = false
        XCTAssertNil(nav.inspectorTarget)

        // Replacing the split conversation with another conversation drops the old split's target.
        nav.openSplitView(sessionId: "s-split")
        nav.inspectFile("README.md", sessionId: "s-split")
        nav.splitSessionId = "s-other"
        XCTAssertNil(nav.inspectorTarget)

        // Clearing splitSessionId drops the split's target.
        nav.openSplitView(sessionId: "s-split")
        nav.inspectFile("README.md", sessionId: "s-split")
        nav.splitSessionId = nil
        XCTAssertNil(nav.inspectorTarget)

        // Leaving conversations altogether (e.g. Projects) drops the target regardless of pane.
        nav.openSplitView(sessionId: "s-split")
        nav.inspectFile("README.md", sessionId: "s-split")
        nav.openProjects()
        XCTAssertNil(nav.inspectorTarget)

        // After swapping so s-primary moves to the split slot, closing the panel drops s-primary's target.
        nav.select("s-primary")
        nav.openSplitView(sessionId: "s-split")
        nav.inspectFile("notes.md", sessionId: "s-primary")
        nav.swapSplit()
        XCTAssertEqual(nav.selection, "s-split")
        XCTAssertEqual(nav.splitSessionId, "s-primary")
        XCTAssertEqual(nav.inspectorTarget?.sessionId, "s-primary")
        nav.showInspector = false
        XCTAssertNil(nav.inspectorTarget)
    }

    func testPrimaryConversationBehaviourUnchanged() {
        let (model, primary, _) = makeModelWithTwoSessions()
        let nav = MacNavigation()
        nav.select("s-primary")

        // File opened from primary resolves to primary's agent, folder, and session.
        nav.inspectFile("App.swift", sessionId: "s-primary")
        XCTAssertTrue(nav.showInspector)
        XCTAssertEqual(nav.inspectorTarget?.sessionId, "s-primary")
        let resolved = nav.inspectorTarget?.resolveStore(primary: primary, in: model)
        XCTAssertTrue(resolved === primary)
        XCTAssertEqual(resolved?.agent, "claude")
        XCTAssertEqual(resolved?.cwd, "/Users/tester/repo-a")

        // Hiding the inspector panel keeps a primary target (primary is still shown in this window).
        nav.showInspector = false
        XCTAssertEqual(nav.inspectorTarget?.sessionId, "s-primary")

        // Switching primary to another conversation drops the primary target.
        nav.select("s-other")
        XCTAssertNil(nav.inspectorTarget)

        // Changes and commit from primary act on primary only.
        nav.select("s-primary")
        let primaryChanges = makeChanges(path: "/Users/tester/repo-a/App.swift")
        nav.inspectChanges(primaryChanges, sessionId: "s-primary")
        guard let target = nav.inspectorTarget else { return XCTFail("Expected primary changes target") }
        let commitStore = target.resolveStore(primary: primary, in: model)
        MacChatHostView.commitChanges(primaryChanges, in: commitStore, model: model)
        let primaryItems = model.outbox.items(in: "s-primary")
        XCTAssertEqual(primaryItems.count, 1)
        XCTAssertEqual(primaryItems[0].agent, "claude")
        XCTAssertEqual(primaryItems[0].text, String(localized: "Commit the changes from your last turn: App.swift"))
        XCTAssertTrue(model.outbox.items(in: "s-split").isEmpty)
    }

    func testClosedSplitTargetDoesNotKeepSecondConversationTranscriptPinned() {
        let (model, _, split) = makeModelWithTwoSessions()
        let nav = MacNavigation()
        nav.select("s-primary")
        nav.openSplitView(sessionId: "s-split")

        let exchange: [JSON] = [
            ["seq": 1, "update": ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "q"]]],
            ["seq": 2, "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "a"]]],
        ]
        model.watch(split)
        split.reset(events: exchange)
        split.epoch = "e-split"
        split.lastSeq = 2
        split.attached = true

        nav.inspectFile("README.md", sessionId: "s-split")
        XCTAssertEqual(nav.inspectorTarget?.sessionId, "s-split")

        // Closing the split drops the target; once unwatched and detached, trimTranscripts can evict its transcript.
        nav.showInspector = false
        XCTAssertNil(nav.inspectorTarget)
        model.unwatch(split)
        model.detach(split)

        for i in 0..<(AppModel.keptTranscripts + 2) {
            let other = model.store(for: "other-\(i)")
            model.watch(other)
            other.reset(events: exchange)
            other.epoch = "e-\(i)"
            other.lastSeq = 2
            other.attached = true
            model.unwatch(other)
            model.detach(other)
        }
        XCTAssertFalse(split.hasTranscript, "Split conversation transcript should be trimmable once closed and past the kept limit")
    }

    func testNonSplitNavigationViaUsageDropsFileAndChangesTarget() {
        let nav = MacNavigation()

        // File: A -> Usage -> B
        nav.select("s-primary")
        nav.inspectFile("App.swift", sessionId: "s-primary")
        XCTAssertEqual(nav.activeInspectorTarget(primary: "s-primary")?.sessionId, "s-primary")
        nav.openUsage()
        XCTAssertNil(nav.inspectorTarget)
        nav.select("s-other")
        XCTAssertNil(nav.inspectorTarget)
        XCTAssertNil(nav.activeInspectorTarget(primary: "s-other"))

        // Changes: A -> Usage -> B
        nav.select("s-primary")
        let changes = makeChanges(path: "/Users/tester/repo-a/App.swift")
        nav.inspectChanges(changes, sessionId: "s-primary")
        XCTAssertEqual(nav.activeInspectorTarget(primary: "s-primary")?.sessionId, "s-primary")
        nav.openUsage()
        XCTAssertNil(nav.inspectorTarget)
        nav.select("s-other")
        XCTAssertNil(nav.inspectorTarget)
        XCTAssertNil(nav.activeInspectorTarget(primary: "s-other"))
    }

    func testNonSplitNavigationViaProjectPageDropsFileAndChangesTarget() {
        let nav = MacNavigation()

        // File: A -> project page -> B
        nav.select("s-primary")
        nav.inspectFile("App.swift", sessionId: "s-primary")
        XCTAssertEqual(nav.activeInspectorTarget(primary: "s-primary")?.sessionId, "s-primary")
        nav.openProject("proj-1")
        XCTAssertNil(nav.inspectorTarget)
        nav.select("s-other")
        XCTAssertNil(nav.inspectorTarget)
        XCTAssertNil(nav.activeInspectorTarget(primary: "s-other"))

        // Changes: A -> project page -> B
        nav.select("s-primary")
        let changes = makeChanges(path: "/Users/tester/repo-a/App.swift")
        nav.inspectChanges(changes, sessionId: "s-primary")
        XCTAssertEqual(nav.activeInspectorTarget(primary: "s-primary")?.sessionId, "s-primary")
        nav.openProject("proj-1")
        XCTAssertNil(nav.inspectorTarget)
        nav.select("s-other")
        XCTAssertNil(nav.inspectorTarget)
        XCTAssertNil(nav.activeInspectorTarget(primary: "s-other"))
    }

    func testActiveInspectorTargetRejectsStaleSessionAtPointOfUse() {
        let nav = MacNavigation()
        nav.select("s-primary")
        nav.inspectFile("App.swift", sessionId: "s-primary")

        // Even if a stale target were somehow still present when rendering another conversation, point-of-use rejects it.
        XCTAssertNil(nav.activeInspectorTarget(primary: "s-other"))
        XCTAssertEqual(nav.activeInspectorTarget(primary: "s-primary")?.sessionId, "s-primary")

        // When split is open with s-split, a target for s-split is accepted at point of use; a third session is rejected.
        nav.openSplitView(sessionId: "s-split")
        nav.inspectChanges(makeChanges(path: "/Users/remote/repo-b/src/main.swift"), sessionId: "s-split")
        XCTAssertEqual(nav.activeInspectorTarget(primary: "s-primary")?.sessionId, "s-split")
        nav.inspectorTarget = .file("stale.swift", sessionId: "s-stale")
        XCTAssertNil(nav.activeInspectorTarget(primary: "s-primary"))
    }
}
