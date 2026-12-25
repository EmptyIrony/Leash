import AppKit
import SwiftUI
import XCTest
@testable import Leash

/// The main window as people have it: the sidebar at its widths, and a project's workspace in a landscape, a portrait
/// and a narrow portrait window. The sample projects stand in for a bridge.
@MainActor
final class MacWorkspaceSnapshotTests: XCTestCase {
    private var restore: [() -> Void] = []
    private var defaults: UserDefaults!

    override func setUp() async throws {
        let (projects, team, prefs) = (ProjectsModel.shared, TeamModel.shared, MacProjectPanePrefs.shared)
        let before = (projects.forcesSample, projects.sample, projects.lastProjectId, team.forcesSample, team.sample, prefs.placement, prefs.ratio)
        restore = [{
            (projects.forcesSample, projects.sample, projects.lastProjectId) = (before.0, before.1, before.2)
            (team.forcesSample, team.sample) = (before.3, before.4)
            (prefs.placement, prefs.ratio) = (before.5, before.6)
        }]
        projects.sample = SampleProjects()
        // the first project's coordinator has a conversation, so that its composer is in the pictures
        projects.sample.board = try board(projects.sample.board, coordinator: "coord")
        projects.forcesSample = true
        team.forcesSample = true
        team.sample.threads = []
        (prefs.placement, prefs.ratio) = (.auto, MacProjectPanePrefs.defaultRatio)

        // the sidebar's own settings (open folders, the filter), so the tester's are neither used nor changed
        let suite = "leash.snapshots"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        restore.append { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }

    override func tearDown() async throws {
        for undo in restore { undo() }
        restore = []
    }

    private func board(_ b: ProjectsBoard, coordinator sid: String) throws -> ProjectsBoard {
        var projects = b.projects
        let p = try XCTUnwrap(projects.first), c = p.coordinator
        let talking = ProjectCoordinator(sessionId: sid, since: c.since, running: c.running, pending: c.pending, step: c.step, contextUsed: c.contextUsed,
                                         contextSize: c.contextSize, crowded: c.crowded, earlier: c.earlier, error: c.error)
        projects[0] = Project(id: p.id, name: p.name, tint: p.tint, agent: p.agent, cwd: p.cwd, coordinator: talking, tasks: p.tasks, counts: p.counts,
                              stats: p.stats, context: p.context, reports: p.reports, wakes: p.wakes, createdAt: p.createdAt, updatedAt: p.updatedAt)
        return ProjectsBoard(projects: projects, archived: b.archived, waiting: b.waiting, updatedAt: b.updatedAt)
    }

    private func makeModel(asking: Bool = false, offline: Bool = false) throws -> AppModel {
        let model = AppModel(persisting: false)
        (model.host, model.token) = ("127.0.0.1", "sample")
        model.connection = .connected
        model.bridgeHome = "/Users/me"
        model.agents = [
            AgentInfo(id: "claude", label: "Claude Code", state: "ready", home: "/Users/me", imageInput: true),
            AgentInfo(id: "codex", label: "Codex", state: offline ? "down" : "ready", home: "/Users/me", imageInput: true),
            AgentInfo(id: "agy", label: "Antigravity", state: "ready", home: "/Users/me", imageInput: true),
        ]
        (model.linkPath, model.linkLatencyMs) = (LinkPathPush(kind: offline ? .relayed : .direct, relay: offline ? "tok" : nil), offline ? 186 : 24)
        model.quotas["claude"] = try TestFixtures.protocolSample(QuotaPush.self).quota

        func session(_ id: String, _ agent: String, _ folder: String, _ title: String, minutes: Double, running: Bool = false, pending: Int = 0) -> SessionSummary {
            SessionSummary(id: id, agent: agent, cwd: folder, title: title, updatedAt: Date().addingTimeInterval(-60 * minutes), running: running, pendingCount: pending)
        }
        let leash = "/Users/me/Projects/Leash", server = "/Users/me/Projects/game-server"
        model.sessions = [
            session("run-1", "claude", leash, "修复 Mac 聊天滚动跳动", minutes: 1, running: true),
            session("run-2", "codex", server, "结算接口幂等", minutes: 4, running: true),
            session("l1", "claude", leash, "Prompt cache 倒计时的文案和位置", minutes: 32),
            session("l2", "agy", leash, "Live Activity 新样式", minutes: 95),
            session("l3", "codex", leash, "Protocol fixtures for every push", minutes: 300),
            session("g1", "codex", server, "慢查询定位", minutes: 240),
            session("h1", "claude", "/Users/me", "帮我把这份会议记录整理成要点", minutes: 60 * 26),
        ] + (1...6).map { session("o\($0)", "claude", leash, "Older conversation \($0)", minutes: 60 * 24 * Double($0 + 1)) }
        if asking { model.sessions.insert(session("ask", "claude", server, "部署前检查迁移脚本", minutes: 2, running: true, pending: 1), at: 0) }
        model.running = ["run-1", "run-2"]
        defaults.set("~/Projects/Leash\n~/Projects/game-server", forKey: "expandedProjectFolders")

        let chat = model.store(for: "coord")
        (chat.agent, chat.title, chat.cwd, chat.attached) = ("claude", "Leash 1.4 发布", leash, true)
        chat.usage = (68_000, 200_000)
        chat.entries = [
            .message(MessageItem(role: .user, text: "今晚能发版吗？还差什么？", messageId: nil)),
            .message(MessageItem(role: .agent, text: "七件事做完两件。能不能今晚发，卡在两个等你拍板的问题上：\n\n1. **商店弹窗**：修复写好了，要你批准跑一次慢网络实测。\n2. **Live Activity**：进度环还是文字，选一版。", messageId: nil)),
            .message(MessageItem(role: .user, text: "先跑实测。", messageId: nil)),
            .message(MessageItem(role: .agent, text: "好，批准那条命令就开跑，跑完我来合并。", messageId: nil)),
        ]
        return model
    }

    // MARK: the sidebar

    private func sidebar(_ name: String, width: CGFloat, height: CGFloat = 860, dark: Bool, model: AppModel, selection: String?) {
        let navigation = MacNavigation()
        navigation.selection = selection
        renderSnapshot(name, size: CGSize(width: width, height: height), dark: dark,
                       view: MacSidebarView(onOpenSwitcher: {})
                           .background(Theme.macCanvas)
                           .environment(model).environment(navigation)
                           .defaultAppStorage(defaults))
    }

    func testSidebarDarkAndLight() throws {
        let model = try makeModel()
        sidebar("30_sidebar_dark", width: 310, dark: true, model: model, selection: MacNavigation.projectTag("p1"))
        sidebar("31_sidebar_light", width: 310, dark: false, model: model, selection: "l2")
    }

    func testSidebarAtItsMinimumWidth() throws {
        let model = try makeModel()
        sidebar("32_sidebar_min_dark", width: 204, dark: true, model: model, selection: "l1")
        sidebar("33_sidebar_min_light", width: 204, dark: false, model: model, selection: nil)
    }

    func testSidebarWithARequestAndAnAgentOffline() throws {
        let model = try makeModel(asking: true, offline: true)
        sidebar("34_sidebar_attention_dark", width: 260, dark: true, model: model, selection: "ask")
        sidebar("35_sidebar_attention_light", width: 260, dark: false, model: model, selection: MacNavigation.projectsTag)
    }

    /// The path to the computer stays when the rest has no room.
    func testFooterKeepsThePathLongest() {
        let links = [(LinkPathPush(kind: .direct, relay: nil), 12), (LinkPathPush(kind: .relayed, relay: "tok"), 186)]
        let gallery = VStack(alignment: .leading, spacing: 12) {
            ForEach([CGFloat(310), 260, 204, 160, 120], id: \.self) { width in
                ForEach(links, id: \.1) { path, ms in
                    MacSidebarFooter(status: "3 agents ready", statusColor: Theme.success, help: "Connected", path: path, latencyMs: ms, onSettings: {})
                        .frame(width: width)
                }
            }
            MacSidebarFooter(status: "Reconnecting…", statusColor: Theme.attention, help: "Reconnecting…", onSettings: {}).frame(width: 204)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.macCanvas)
        renderSnapshot("36_sidebar_footer_dark", size: CGSize(width: 342, height: 620), dark: true, view: gallery)
        renderSnapshot("37_sidebar_footer_light", size: CGSize(width: 342, height: 620), dark: false, view: gallery)
    }

    // MARK: the workspace

    /// The whole main window on the sample's first project; the layout it settled on.
    private func workspace(_ name: String, _ width: CGFloat, _ height: CGFloat, dark: Bool = true, task: String? = nil, tasksPage: Bool = false,
                           prepare: (MacProjectsState) -> Void = { _ in }) throws -> MacProjectLayout.Kind? {
        let navigation = MacNavigation()
        navigation.windowSize = CGSize(width: width, height: height)
        navigation.openProject("p1", task: task)
        if tasksPage { navigation.projects.openTab(.tasks) }
        prepare(navigation.projects)
        try renderWindow(name, size: CGSize(width: width, height: height), dark: dark,
                         view: MacRootView().environment(try makeModel()).environment(navigation).defaultAppStorage(defaults))
        return navigation.projects.layoutKind
    }

    func testLandscapeWindow() throws {
        XCTAssertEqual(try workspace("40_window_beside_dark", 1440, 900), .side)
        XCTAssertEqual(try workspace("41_window_beside_light", 1440, 900, dark: false), .side)
        XCTAssertEqual(try workspace("42_window_beside_task_dark", 1440, 900, task: "t4"), .side)
        XCTAssertEqual(try workspace("43_window_beside_waiting_light", 1140, 1000, dark: false, task: "t2"), .side)
    }

    func testPortraitWindow() throws {
        XCTAssertEqual(try workspace("44_window_portrait_dark", 1200, 1700), .stacked)
        XCTAssertEqual(try workspace("45_window_portrait_light", 1200, 1700, dark: false, task: "t2"), .stacked)
        XCTAssertEqual(try workspace("46_window_portrait_collapsed_dark", 1200, 1700) { $0.paneMode = .collapsed }, .stacked)
        XCTAssertEqual(try workspace("47_window_portrait_expanded_dark", 1200, 1700) { $0.paneMode = .maximized }, .stacked)
    }

    func testNarrowPortraitWindow() throws {
        XCTAssertEqual(try workspace("48_window_narrow_list_dark", 800, 1300), .stacked)
        XCTAssertEqual(try workspace("49_window_narrow_task_dark", 800, 1300, task: "t4"), .stacked)
        XCTAssertEqual(try workspace("50_window_narrow_task_light", 800, 1300, dark: false, task: "t3"), .stacked)
    }

    /// One page at a time, and the composer with the least room it gets.
    func testVeryNarrowWindow() throws {
        XCTAssertEqual(try workspace("51_window_paging_chat_dark", 640, 900), .paging)
        XCTAssertEqual(try workspace("52_window_paging_tasks_light", 640, 900, dark: false, tasksPage: true), .paging)
    }
}
