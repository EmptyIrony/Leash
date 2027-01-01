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

    /// The same cases as aConversationShowsTheFolderOnItsOwnComputer in Kotlin.
    func testAConversationShowsTheFolderOnItsOwnComputer() {
        let model = AppModel(persisting: false)
        model.bridgeHome = "/config"
        model.workspacePeers = [peer("a")]
        func at(_ root: String, on peerId: String = "a") -> SessionSummary {
            session("x", root, workspace: SessionWorkspaceRef(peerId: peerId, peerName: nil, root: root, mcpServers: nil, skills: nil))
        }
        var pc = at(#"C:\Users\me\workspace"#)
        pc.id = "pc"
        model.applySessions([pc, session("cloud", "/config/workspace")], failed: [])
        func open(_ id: String, _ cwd: String?) -> ChatStore {
            let store = ChatStore(sessionId: id)
            (store.agent, store.cwd) = ("claude", cwd)
            return store
        }
        XCTAssertEqual(model.folderShown(open("pc", "/config")), #"~\workspace"#, "whatever folder the agent itself runs in on the bridge's computer")
        XCTAssertEqual(model.folderShown(open("cloud", "/config/workspace")), "~/workspace")
        XCTAssertNil(model.folderShown(open("unknown", nil)))
        XCTAssertEqual(model.folderShown(at("c:/users/ME")), "~")
        XCTAssertEqual(model.folderShown(at(#"C:\Users\me2\x"#)), #"C:\Users\me2\x"#)
        XCTAssertEqual(model.folderShown(at(#"D:\Work"#)), #"D:\Work"#)
        // a computer that is away
        XCTAssertEqual(model.folderShown(at(#"C:\Users\me\workspace"#, on: "away")), #"~\workspace"#)
        XCTAssertEqual(model.folderShown(at("/Users/me/app", on: "away")), "~/app")
        XCTAssertEqual(model.folderShown(at("/config/workspace", on: "away")), "/config/workspace", "the bridge's home is not that computer's")
    }

    func testAHomeFolderEndsWhereItsNameEnds() {
        for home in ["/Users/me", "/Users/me/"] {
            XCTAssertEqual(WorkspacePath.withTilde("/Users/me2/app", home: home), "/Users/me2/app")
            XCTAssertEqual(WorkspacePath.withTilde("/Users/me/app", home: home), "~/app")
            XCTAssertEqual(WorkspacePath.withTilde("/Users/me", home: home), "~")
        }
        XCTAssertEqual(WorkspacePath.withTilde("/Users/ME/app", home: "/Users/me"), "/Users/ME/app")
        XCTAssertEqual(WorkspacePath.withTilde("/Users/me/../you", home: "/Users/me"), "/Users/me/../you")
        XCTAssertEqual(WorkspacePath.withTilde("/Users//me/app", home: "/Users/me"), "/Users//me/app")
        XCTAssertEqual(WorkspacePath.withTilde("c:/users/ME/app", home: #"C:\Users\me"#), "~/app")
        for home in [nil, "", "/"] { XCTAssertEqual(WorkspacePath.withTilde("/app", home: home), "/app") }

        let model = AppModel(persisting: false)
        model.bridgeHome = "/config"
        XCTAssertEqual(model.shortPath("/config2/app"), "/config2/app")
        XCTAssertEqual(model.shortPath("/config/app"), "~/app")
        XCTAssertEqual(model.shortLocalPath("/Users/me2/app", home: "/Users/me"), "/Users/me2/app")
    }

    func testAChangedFileIsNamedFromTheConversationsFolder() {
        func file(_ path: String) -> TurnChanges.File { TurnChanges.File(path: path, tools: []) }
        XCTAssertEqual(file("/p/new.txt").relative(to: "/p"), "new.txt")
        XCTAssertEqual(file("/p/new.txt").relative(to: "/p/"), "new.txt")
        XCTAssertEqual(file("/p/new.txt").relative(to: "/p/n"), "/p/new.txt")
        XCTAssertEqual(file("/p/new.txt").relative(to: nil), "/p/new.txt")
        XCTAssertEqual(file(#"C:\App\src\a b.kt"#).relative(to: #"c:\app"#), #"src\a b.kt"#)
    }

    /// The bridge's list names the folder on the desktop, also for a conversation that is open already.
    func testTheListCorrectsTheFolderOfAnOpenConversation() {
        let model = AppModel(persisting: false)
        let (win, cloud) = (model.store(for: "win"), model.store(for: "cloud"))
        (win.cwd, cloud.cwd) = ("/config", "/config/app")
        model.applySessions([session("win", #"C:\Work\App"#, workspace: folder(#"C:\Work\App"#)), session("cloud", "/config")], failed: [])
        XCTAssertEqual(win.cwd, #"C:\Work\App"#)
        XCTAssertEqual(cloud.cwd, "/config/app")
    }

    /// A desktop's folder that is spelt like the agent's home is not "General".
    func testAFolderOnADesktopIsNotTheAgentsHome() {
        let model = AppModel(persisting: false)
        model.bridgeHome = "/Users/me"
        XCTAssertTrue(model.folderTitle(session("cloud", "/Users/me")).isGeneral)
        let desktop = model.folderTitle(session("mac", "/Users/me", workspace: folder("/Users/me")))
        XCTAssertFalse(desktop.isGeneral)
        XCTAssertEqual(desktop.title, "me")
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

    func testUnifiedRecentWorkspacesSkipsOtherComputersFolders() {
        let model = AppModel(persisting: false)
        model.bridgeHome = "/Users/me"
        let desktopOnly = #"C:\Work\DesktopApp"#
        model.applySessions([
            session("desktop", desktopOnly, workspace: folder(desktopOnly)),
            session("bridge", "/Users/me/workspace/BridgeApp")
        ], failed: [])
        XCTAssertEqual(MacWorkspaceMapper.unifiedRecentWorkspaces(in: model).map(\.canonicalPath), ["~/workspace/BridgeApp"])

        let shared = "/Users/me/workspace/Shared"
        model.applySessions([
            session("desktop-same", shared, workspace: folder(shared)),
            session("bridge-same", shared)
        ], failed: [])
        XCTAssertEqual(MacWorkspaceMapper.unifiedRecentWorkspaces(in: model).map(\.canonicalPath), ["~/workspace/Shared"])
    }

    func testFolderNamesOfBothKindsOfPath() {
        XCTAssertEqual(WorkspacePath.name(#"C:\Work\App\"#), "App")
        XCTAssertEqual(WorkspacePath.name("C:/Work/App"), "App")
        XCTAssertEqual(WorkspacePath.name(#"\\nas\share\code"#), "code")
        XCTAssertEqual(WorkspacePath.name("/Users/me/app/"), "app")
        XCTAssertEqual(WorkspacePath.name(#"/Users/me/a\b"#), #"a\b"#)
        XCTAssertEqual(WorkspacePath.name("/"), "/")
    }

    // MARK: - Mac same-computer bridge location decision

    private func macPeer(_ id: String = "mac-local", online: Bool = true) -> WorkspacePeerSummary {
        WorkspacePeerSummary(peerId: id, name: "Jerry Mac", platform: .macos, home: "/Users/me", roots: ["/Users/me/work"], mcpServers: [], skills: [], online: online)
    }

    private func hostCtx(
        agentId: String = "agy",
        agentHome: String? = "/Users/me",
        bridgePlatform: String? = "darwin",
        bridgeHostname: String? = "dev-mac.local",
        localHostname: String? = "dev-mac"
    ) -> MacAttachmentMapper.HostContext {
        MacAttachmentMapper.HostContext(
            macHome: "/Users/me",
            localHostname: localHostname,
            bridgeHome: "/Users/me",
            bridgeHostname: bridgeHostname,
            bridgePlatform: bridgePlatform,
            agentId: agentId,
            agentHome: agentHome,
            ccMounts: MacAttachmentMapper.HostContext.defaultCCMounts
        )
    }

    func testSameMacNativeAgentHidesLocalPeerAndFallsBackRememberedSelection() {
        let local = macPeer()
        for agentId in ["agy", "codex"] {
            let loc = WorkspacePick.macLocation(
                selectedPeerId: local.peerId,
                peers: [local],
                lastPeer: local,
                localPeerId: local.peerId,
                hostContext: hostCtx(agentId: agentId, bridgePlatform: " Darwin ", bridgeHostname: "DEV-MAC.LOCAL", localHostname: "dev-mac")
            )
            XCTAssertTrue(loc.bridgeIsThisMac)
            XCTAssertFalse(loc.showsPicker)
            XCTAssertTrue(loc.choices.isEmpty)
            XCTAssertNil(loc.effectivePeerId)
            XCTAssertNil(loc.activePeer)
            XCTAssertFalse(loc.pick.isOffline)
            XCTAssertTrue(loc.usesNativeFolderPicker(localPeerId: local.peerId))
        }

        // Even if this Mac's peer went offline while remembered, native agents fall back to nil without an offline warning.
        let offlineLocal = WorkspacePick.macLocation(
            selectedPeerId: local.peerId,
            peers: [],
            lastPeer: local,
            localPeerId: local.peerId,
            hostContext: hostCtx(agentId: "agy")
        )
        XCTAssertTrue(offlineLocal.bridgeIsThisMac)
        XCTAssertNil(offlineLocal.effectivePeerId)
        XCTAssertFalse(offlineLocal.pick.isOffline)
        XCTAssertFalse(offlineLocal.showsPicker)
    }

    func testSameMacNativeAgentWithOtherPeersKeepsRowWithoutLocalPeer() {
        let local = macPeer()
        let win = peer("win-pc")

        // Remembered local peer falls back to nil (bridge = This Computer), while Windows PC stays offered.
        let fallback = WorkspacePick.macLocation(
            selectedPeerId: local.peerId,
            peers: [local, win],
            lastPeer: local,
            localPeerId: local.peerId,
            hostContext: hostCtx(agentId: "agy")
        )
        XCTAssertTrue(fallback.bridgeIsThisMac)
        XCTAssertTrue(fallback.showsPicker)
        XCTAssertEqual(fallback.choices.map(\.peerId), ["win-pc"])
        XCTAssertNil(fallback.effectivePeerId)
        XCTAssertNil(fallback.activePeer)
        XCTAssertTrue(fallback.usesNativeFolderPicker(localPeerId: local.peerId))

        // Selecting the other computer stays selected and does not use this Mac's native folder picker.
        let chosenWin = WorkspacePick.macLocation(
            selectedPeerId: win.peerId,
            peers: [local, win],
            lastPeer: win,
            localPeerId: local.peerId,
            hostContext: hostCtx(agentId: "codex")
        )
        XCTAssertTrue(chosenWin.bridgeIsThisMac)
        XCTAssertEqual(chosenWin.choices.map(\.peerId), ["win-pc"])
        XCTAssertEqual(chosenWin.effectivePeerId, "win-pc")
        XCTAssertEqual(chosenWin.activePeer?.peerId, "win-pc")
        XCTAssertFalse(chosenWin.usesNativeFolderPicker(localPeerId: local.peerId))

        // Selected other computer going offline remains visible as offline, still omitting this Mac's own peer.
        let offlineWin = WorkspacePick.macLocation(
            selectedPeerId: win.peerId,
            peers: [local],
            lastPeer: win,
            localPeerId: local.peerId,
            hostContext: hostCtx(agentId: "agy")
        )
        XCTAssertTrue(offlineWin.bridgeIsThisMac)
        XCTAssertTrue(offlineWin.pick.isOffline)
        XCTAssertEqual(offlineWin.choices.map(\.peerId), ["win-pc"])
    }

    func testContainerizedClaudeKeepsFullChoiceOnSameMac() {
        let local = macPeer()
        let win = peer("win-pc")
        let ccCases: [(String, String?)] = [
            ("claude", "/config"),
            ("claude", "/config/work"),
            ("claude", nil),
        ]
        for (agentId, home) in ccCases {
            let loc = WorkspacePick.macLocation(
                selectedPeerId: local.peerId,
                peers: [local, win],
                lastPeer: local,
                localPeerId: local.peerId,
                hostContext: hostCtx(agentId: agentId, agentHome: home)
            )
            XCTAssertFalse(loc.bridgeIsThisMac)
            XCTAssertTrue(loc.showsPicker)
            XCTAssertEqual(loc.choices.map(\.peerId), [local.peerId, "win-pc"])
            XCTAssertEqual(loc.effectivePeerId, local.peerId)
            XCTAssertEqual(loc.activePeer?.peerId, local.peerId)
            XCTAssertTrue(loc.usesNativeFolderPicker(localPeerId: local.peerId))

            // Cloud selection for containerized Claude browses the container, not macOS's native panel.
            let cloud = WorkspacePick.macLocation(
                selectedPeerId: nil,
                peers: [local],
                lastPeer: nil,
                localPeerId: local.peerId,
                hostContext: hostCtx(agentId: agentId, agentHome: home)
            )
            XCTAssertFalse(cloud.bridgeIsThisMac)
            XCTAssertFalse(cloud.usesNativeFolderPicker(localPeerId: local.peerId))
        }

        // Native (non-containerized) Claude on macOS is treated like any other native agent.
        let nativeClaude = WorkspacePick.macLocation(
            selectedPeerId: local.peerId,
            peers: [local],
            lastPeer: local,
            localPeerId: local.peerId,
            hostContext: hostCtx(agentId: "claude", agentHome: "/Users/me")
        )
        XCTAssertTrue(nativeClaude.bridgeIsThisMac)
        XCTAssertNil(nativeClaude.effectivePeerId)
        XCTAssertFalse(nativeClaude.showsPicker)
    }

    func testOtherHostOtherPlatformAndUnknownHostKeepFullChoice() {
        let local = macPeer()
        let cases: [(String?, String?, String?)] = [
            ("darwin", "other-mac.local", "dev-mac"),   // other Mac
            ("linux", "dev-mac", "dev-mac"),            // other platform
            ("windows", "dev-mac", "dev-mac"),          // other platform
            (nil, "dev-mac", "dev-mac"),                // unknown platform
            ("", "dev-mac", "dev-mac"),                 // empty platform
            ("darwin", nil, "dev-mac"),                 // unknown bridge host
            ("darwin", ".local", "dev-mac"),            // empty after .local normalization
            ("darwin", "dev-mac", nil),                 // unknown local host
            (nil, nil, nil),                            // nothing known
        ]
        for (platform, bridgeHost, localHost) in cases {
            let ctx = hostCtx(agentId: "agy", bridgePlatform: platform, bridgeHostname: bridgeHost, localHostname: localHost)
            let loc = WorkspacePick.macLocation(
                selectedPeerId: local.peerId,
                peers: [local],
                lastPeer: local,
                localPeerId: local.peerId,
                hostContext: ctx
            )
            XCTAssertFalse(loc.bridgeIsThisMac, "Expected false for (\(String(describing: platform)), \(String(describing: bridgeHost)), \(String(describing: localHost)))")
            XCTAssertTrue(loc.showsPicker)
            XCTAssertEqual(loc.choices.map(\.peerId), [local.peerId])
            XCTAssertEqual(loc.effectivePeerId, local.peerId)
        }
        // MacAttachmentMapper.isLocalBridge keeps its permissive unknown-is-local behavior unchanged.
        XCTAssertTrue(MacAttachmentMapper.isLocalBridge(hostCtx(bridgePlatform: nil, bridgeHostname: nil, localHostname: nil)))
    }

    func testSwitchingAgentsPreservesRememberedLocalPeerWithoutStaleChoice() {
        let local = macPeer()
        let rememberedPeerId: String? = local.peerId

        // 1. Start on containerized Claude: local peer is active.
        let onClaude1 = WorkspacePick.macLocation(
            selectedPeerId: rememberedPeerId,
            peers: [local],
            lastPeer: local,
            localPeerId: local.peerId,
            hostContext: hostCtx(agentId: "claude", agentHome: "/config")
        )
        XCTAssertEqual(onClaude1.effectivePeerId, local.peerId)
        XCTAssertEqual(onClaude1.choices.map(\.peerId), [local.peerId])

        // 2. Switch to agy: local peer is hidden and effective selection drops to nil immediately.
        let onAgy = WorkspacePick.macLocation(
            selectedPeerId: rememberedPeerId,
            peers: [local],
            lastPeer: local,
            localPeerId: local.peerId,
            hostContext: hostCtx(agentId: "agy", agentHome: "/Users/me")
        )
        XCTAssertTrue(onAgy.bridgeIsThisMac)
        XCTAssertNil(onAgy.effectivePeerId)
        XCTAssertNil(onAgy.activePeer)
        XCTAssertFalse(onAgy.showsPicker)

        // 3. Switch back to containerized Claude: remembered local peer is still intact.
        let onClaude2 = WorkspacePick.macLocation(
            selectedPeerId: rememberedPeerId,
            peers: [local],
            lastPeer: local,
            localPeerId: local.peerId,
            hostContext: hostCtx(agentId: "claude", agentHome: "/config")
        )
        XCTAssertFalse(onClaude2.bridgeIsThisMac)
        XCTAssertEqual(onClaude2.effectivePeerId, local.peerId)
        XCTAssertEqual(onClaude2.activePeer?.peerId, local.peerId)

        // 4. Switch to Codex: again falls back to nil with no stale local peer.
        let onCodex = WorkspacePick.macLocation(
            selectedPeerId: rememberedPeerId,
            peers: [local],
            lastPeer: local,
            localPeerId: local.peerId,
            hostContext: hostCtx(agentId: "codex", agentHome: "/Users/me")
        )
        XCTAssertTrue(onCodex.bridgeIsThisMac)
        XCTAssertNil(onCodex.effectivePeerId)
        XCTAssertNil(onCodex.activePeer)
        XCTAssertFalse(onCodex.showsPicker)
    }
}
