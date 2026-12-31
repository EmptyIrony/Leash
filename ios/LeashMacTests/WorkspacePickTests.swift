import XCTest
@testable import Leash

/// Folders on a desktop as a place to work: what a form does when that desktop goes away, and which computer the
/// conversations and files that follow from one belong to.
@MainActor
final class WorkspacePickTests: XCTestCase {
    private func peer(_ id: String, online: Bool = true, roots: [String] = []) -> WorkspacePeerSummary {
        WorkspacePeerSummary(peerId: id, name: "PC \(id)", platform: .windows, home: #"C:\Users\me"#, roots: roots, mcpServers: [], skills: [], online: online)
    }

    private func session(_ id: String, _ cwd: String, workspace: SessionWorkspaceRef? = nil) -> SessionSummary {
        SessionSummary(id: id, agent: "claude", cwd: cwd, title: nil, updatedAt: nil, running: false, pendingCount: 0, workspace: workspace)
    }

    private func folder(_ root: String) -> SessionWorkspaceRef {
        SessionWorkspaceRef(peerId: "a", peerName: "PC a", root: root, mcpServers: ["pg"], skills: nil)
    }

    func testAComputerThatGoesOfflineStaysTheChoice() {
        let here = WorkspacePick(id: "a", peers: [peer("a"), peer("b")], last: nil)
        XCTAssertFalse(here.isOffline)
        // Listed as offline, or gone from the list: it must not turn into the bridge's computer.
        for peers in [[peer("a", online: false), peer("b")], [peer("b")], []] {
            let away = WorkspacePick(id: "a", peers: peers, last: here.peer)
            XCTAssertTrue(away.isOffline)
            XCTAssertEqual(away.peer?.name, "PC a")
            XCTAssertTrue(away.choices(from: peers).contains { $0.peerId == "a" && !$0.online })
        }
        XCTAssertFalse(WorkspacePick(id: "a", peers: [peer("a")], last: here.peer).isOffline)
        XCTAssertFalse(WorkspacePick(id: nil, peers: [], last: here.peer).isOffline)
        XCTAssertNil(WorkspacePick(id: nil, peers: [peer("a")], last: here.peer).peer)
    }

    func testOnlyOnlineComputersAreOfferedOtherwise() {
        let peers = [peer("a"), peer("b", online: false)]
        XCTAssertEqual(WorkspacePick(id: "a", peers: peers, last: nil).choices(from: peers).map(\.peerId), ["a"])
        XCTAssertEqual(WorkspacePick(id: nil, peers: peers, last: peer("b")).choices(from: peers).map(\.peerId), ["a"])
    }

    func testAFolderOutsideTheAnnouncedOnesIsNotPermitted() {
        let nothing = peer("a")
        XCTAssertFalse(nothing.permits(#"C:\Work\App"#))
        XCTAssertFalse(nothing.permits("~"))
        XCTAssertTrue(nothing.permits(" "), "nothing entered yet")
        let some = peer("a", roots: [#"C:\Work\App"#, #"C:\Users\me\code"#])
        XCTAssertTrue(some.permits("c:/work/app"))
        XCTAssertTrue(some.permits(#"C:\Work\App\src"#))
        XCTAssertTrue(some.permits(#"~\code\x"#))
        XCTAssertTrue(some.permits("~/code"))
        XCTAssertFalse(some.permits(#"C:\Work"#))
        XCTAssertFalse(some.permits(#"C:\Work\App2"#))
        XCTAssertTrue(peer("a", roots: [#"D:\"#]).permits(#"D:\x"#), "a whole drive")
        XCTAssertTrue(nothing.permits(#"C:\Users\me\.leash\worktrees\p\t"#), "that computer knows whose worktree it is")
    }

    func testATasksWorktreeIsNoRecentFolder() {
        let model = AppModel(persisting: false)
        let task = #"C:\Users\me\.leash\worktrees\p\t"#
        model.applySessions([session("task", task, workspace: folder(task)), session("own", #"C:\Work\App"#, workspace: folder(#"C:\Work\App"#))], failed: [])
        XCTAssertEqual(model.recentLocalFolders(peerId: "a"), [#"C:\Work\App"#])
    }

    func testAFileInTheConversationsDesktopFolderIsReadThere() {
        let model = AppModel(persisting: false)
        model.applySessions([session("win", #"C:\Work\App"#, workspace: folder(#"C:\Work\App"#)),
                             session("mac", "/Users/me/app", workspace: folder("/Users/me/app")),
                             session("cloud", "/Users/me")], failed: [])
        XCTAssertEqual(model.fileSession(for: #"C:\Work\App\out\w.html"#, in: "win"), "win")
        XCTAssertEqual(model.fileSession(for: "/c:/work/app/w.html", in: "win"), "win")
        XCTAssertNil(model.fileSession(for: #"C:\Work\App2\w.html"#, in: "win"))
        XCTAssertNil(model.fileSession(for: #"C:\Work\App\..\w.html"#, in: "win"))
        // The agent's own files are on the bridge's computer.
        XCTAssertNil(model.fileSession(for: "/config/.gemini/brain/w.html", in: "win"))
        XCTAssertEqual(model.fileSession(for: "/Users/me/app/w.html", in: "mac"), "mac")
        XCTAssertNil(model.fileSession(for: "/Users/me/App/w.html", in: "mac"))
        XCTAssertNil(model.fileSession(for: "/Users/me/w.html", in: "cloud"))
        XCTAssertNil(model.fileSession(for: "/Users/me/w.html", in: nil))
    }

    func testAConversationInADesktopFolderIsReviewedOnThatDesktop() {
        let model = AppModel(persisting: false)
        let workspace = folder(#"C:\Work\App"#)
        model.applySessions([session("win", workspace.root, workspace: workspace), session("cloud", "/tmp/app")], failed: [])
        let store = model.store(for: "win")
        store.cwd = workspace.root
        let place = MacSecondOpinion.resolveWorkspace(from: store, for: "codex", in: model)
        XCTAssertEqual(place.cwd, workspace.root)
        XCTAssertEqual(place.workspace, workspace)
        XCTAssertNil(place.unmountedNote)
        let cloud = model.store(for: "cloud")
        cloud.cwd = "/tmp/app"
        XCTAssertNil(MacSecondOpinion.resolveWorkspace(from: cloud, for: "codex", in: model).workspace)
    }

    func testFolderNamesOfBothKindsOfPath() {
        XCTAssertEqual(WorkspacePath.name(#"C:\Work\App\"#), "App")
        XCTAssertEqual(WorkspacePath.name("C:/Work/App"), "App")
        XCTAssertEqual(WorkspacePath.name(#"\\nas\share\code"#), "code")
        XCTAssertEqual(WorkspacePath.name("/Users/me/app/"), "app")
        XCTAssertEqual(WorkspacePath.name(#"/Users/me/a\b"#), #"a\b"#)
        XCTAssertEqual(WorkspacePath.name("/"), "/")
    }
}
