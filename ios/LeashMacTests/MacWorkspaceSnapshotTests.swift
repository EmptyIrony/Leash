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
        let before = (projects.forcesSample, projects.sample, projects.lastProjectId, team.forcesSample, team.sample, prefs.placement, prefs.dragged, prefs.paneWidth)
        restore = [{
            (projects.forcesSample, projects.sample, projects.lastProjectId) = (before.0, before.1, before.2)
            (team.forcesSample, team.sample) = (before.3, before.4)
            (prefs.placement, prefs.dragged, prefs.paneWidth) = (before.5, before.6, before.7)
        }]
        projects.sample = SampleProjects()
        // the first project's coordinator has a conversation, so that its composer is in the pictures
        projects.sample.board = try board(projects.sample.board, coordinator: "coord")
        projects.forcesSample = true
        team.forcesSample = true
        team.sample.threads = []
        (prefs.placement, prefs.dragged, prefs.paneWidth) = (.auto, [:], nil)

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

    /// The sample with a conversation for the first project's coordinator, and only the tasks that `keep` says.
    private func board(_ b: ProjectsBoard, coordinator sid: String, keep: (ProjectTask) -> Bool = { _ in true }) throws -> ProjectsBoard {
        var projects = b.projects
        let p = try XCTUnwrap(projects.first), c = p.coordinator
        let talking = ProjectCoordinator(sessionId: sid, since: c.since, running: c.running, pending: c.pending, step: c.step, contextUsed: c.contextUsed,
                                         contextSize: c.contextSize, crowded: c.crowded, earlier: c.earlier, error: c.error)
        let tasks = p.tasks.filter(keep)
        let count = { (s: ProjectTaskStatus) in tasks.filter { $0.status == s }.count }
        let counts = ProjectCounts(working: count(.working), waiting: count(.waitingOnYou), review: count(.readyForReview), done: count(.done))
        projects[0] = Project(id: p.id, name: p.name, tint: p.tint, agent: p.agent, cwd: p.cwd, workspace: p.workspace, coordinator: talking, tasks: tasks, counts: counts,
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

    /// The tasks at a glance over the conversation; the pane as tall as they are.
    func testPortraitOverview() throws {
        XCTAssertEqual(try workspace("44_window_portrait_dark", 1172, 2056), .stacked)
        XCTAssertEqual(try workspace("45_window_portrait_light", 1200, 1700, dark: false), .stacked)
        XCTAssertEqual(try workspace("46_window_portrait_collapsed_dark", 1200, 1700) { $0.paneMode = .collapsed }, .stacked)
        XCTAssertEqual(try workspace("47_window_portrait_expanded_dark", 1200, 1700) { $0.paneMode = .maximized }, .stacked)
        // the row under the arrow keys looks like the one under the pointer: Merge beside its state
        XCTAssertEqual(try workspace("48_window_portrait_merge_dark", 1172, 2056) { $0.cursorTaskId = "t4" }, .stacked)
        XCTAssertEqual(try workspace("49_window_portrait_narrow_dark", 800, 1300), .stacked)
    }

    func testPortraitTaskOpen() throws {
        XCTAssertEqual(try workspace("50_window_portrait_task_dark", 1172, 2056, task: "t4"), .stacked)
        XCTAssertEqual(try workspace("53_window_portrait_task_narrow_light", 800, 1300, dark: false, task: "t3"), .stacked)
    }

    func testReplyFieldOpen() throws {
        restore.append { MacProjectReplies.shared.leave("t4") }
        MacProjectReplies.shared["t4"].isOpen = true
        XCTAssertEqual(try workspace("54_window_portrait_reply_dark", 1172, 2056, task: "t4"), .stacked)
        MacProjectReplies.shared["t4"].isOpen = true
        XCTAssertEqual(try workspace("55_window_beside_reply_light", 1440, 900, dark: false, task: "t4"), .side)
    }

    /// Little to show takes little room.
    func testPortraitWithFewTasks() throws {
        let sample = ProjectsModel.shared.sample.board
        let cases: [(String, (ProjectTask) -> Bool)] = [
            ("56_window_portrait_empty_dark", { _ in false }),
            ("57_window_portrait_one_task_dark", { $0.id == "t1" }),
            ("58_window_portrait_all_done_dark", { $0.status == .done }),
        ]
        for (name, keep) in cases {
            ProjectsModel.shared.sample.board = try board(sample, coordinator: "coord", keep: keep)
            XCTAssertEqual(try workspace(name, 1200, 1700), .stacked)
        }
    }

    // MARK: what the overview and the reply keep

    func testTheOverviewListsWhatWaitsFirstAndFoldsTheFinished() throws {
        let p = try XCTUnwrap(ProjectsModel.shared.projects.first)
        let folded = MacProjectOverview.rows(of: p, doneOpen: false)
        XCTAssertEqual(folded.compactMap(\.taskId), ["t3", "t2", "t5", "t1", "t4"], "needs you, working, to review")
        XCTAssertEqual(folded.last?.id, "done")
        XCTAssertEqual(MacProjectOverview.rows(of: p, doneOpen: true).compactMap(\.taskId).suffix(2), ["t6", "t7"])
    }

    func testNoTaskIsOpenedByItself() {
        let state = MacProjectsState(isMain: true)
        state.show("p1")
        if let p = ProjectsModel.shared.projects.first { state.settle(in: p) }
        XCTAssertNil(state.taskId)
        XCTAssertEqual(state.paneContent, .overview)
        state.openTask("t4")
        XCTAssertEqual(state.paneContent, .page)
        state.closeTask()
        XCTAssertEqual(state.paneContent, .overview)
    }

    func testAnAttachmentKeepsTheReplyThroughALookAtAnotherTask() {
        let replies = MacProjectReplies.shared
        let reply = replies["x1"]
        reply.isOpen = true
        reply.images = [ProjectReplyImage(jpeg: Data([1]))]
        replies.leave("x1")
        XCTAssertTrue(replies["x1"] === reply)
        reply.images = []
        reply.isOpen = true
        replies.leave("x1")
        XCTAssertFalse(replies["x1"].isOpen, "an empty field closes with its page")
        replies.leave("x1")
    }

    /// One page at a time, and the composer with the least room it gets.
    func testVeryNarrowWindow() throws {
        XCTAssertEqual(try workspace("51_window_paging_chat_dark", 640, 900), .paging)
        XCTAssertEqual(try workspace("52_window_paging_tasks_light", 640, 900, dark: false, tasksPage: true), .paging)
    }

    /// Landscape pane widths (default 360, min 300, max 560, opened task at 360) and composer bar (10% and 100%)
    /// in Chinese light mode with one running task (long duration + big diff) and several finished tasks.
    func testLandscapePaneWidthsAndComposerBar() throws {
        let now = Date()
        let at = { (minutes: Double) in (now.timeIntervalSince1970 - minutes * 60) * 1000 }
        let span = { (from: Double, to: Double?) in ProjectSpan(start: at(from), end: to.map(at)) }
        let p0 = try XCTUnwrap(ProjectsModel.shared.sample.board.projects.first)
        let running = ProjectTask(
            id: "r-run", title: "重构桌面端项目面板并支持拖拽调整宽度", agent: "claude", sessionId: "ses-run", earlier: [],
            status: .working, statusAt: at(12), wait: nil, running: true,
            step: "正在验证 MacProjectSplit 与 NSTableView 拖拽时不重算行高",
            summary: nil, isolation: .worktree,
            worktree: ProjectWorktree(path: "/Users/me/Projects/.leash-worktrees/pane-width", branch: "leash/pane-width", base: "main", state: .active, ahead: 4, dirty: true),
            handoff: nil,
            outputs: [ProjectOutput(id: "o1", kind: .file, label: "MacProjectLayout.swift", target: "ios/LeashMac/Projects/MacProjectLayout.swift", at: at(6), adds: 120, dels: 32, passed: nil)],
            spans: [span(96, 58), span(48, nil)],
            stats: ProjectStats(turns: 14, tools: 186, activeMs: 78 * 60_000, files: 48, adds: 5454, dels: 1011, commits: 4, checksPassed: 3, checksFailed: 0),
            createdAt: at(98), updatedAt: at(1)
        )
        let doneTasks: [ProjectTask] = [
            ProjectTask(
                id: "r-d1", title: "补齐协议层多端 round-trip 测试", agent: "codex", sessionId: "ses-d1", earlier: [],
                status: .done, statusAt: at(35), wait: nil, running: false, step: "合并完成",
                summary: "补了 14 个 fixture，三端都能 round-trip。", isolation: .worktree,
                worktree: ProjectWorktree(path: "/Users/me/Projects/.leash-worktrees/fixtures", branch: "leash/fixtures", base: "main", state: .merged, ahead: 0, dirty: false),
                handoff: nil, outputs: [], spans: [span(140, 110), span(95, 35)],
                stats: ProjectStats(turns: 4, tools: 57, activeMs: 56 * 60_000, files: 16, adds: 522, dels: 9, commits: 3, checksPassed: 4, checksFailed: 0),
                createdAt: at(142), updatedAt: at(35)
            ),
            ProjectTask(
                id: "r-d2", title: "Bark 重复推送去重", agent: "claude", sessionId: "ses-d2", earlier: [],
                status: .done, statusAt: at(72), wait: nil, running: false, step: "合并完成",
                summary: "同一个请求在 iPhone 和 Mac 上只提醒一次。", isolation: .worktree,
                worktree: ProjectWorktree(path: "/Users/me/Projects/.leash-worktrees/bark", branch: "leash/bark", base: "main", state: .merged, ahead: 0, dirty: false),
                handoff: nil, outputs: [], spans: [span(160, 130), span(115, 72)],
                stats: ProjectStats(turns: 2, tools: 33, activeMs: 53 * 60_000, files: 3, adds: 77, dels: 40, commits: 1, checksPassed: 2, checksFailed: 0),
                createdAt: at(162), updatedAt: at(72)
            ),
            ProjectTask(
                id: "r-d3", title: "修复 Mac 聊天滚动跳动与行高缓存", agent: "agy", sessionId: "ses-d3", earlier: [],
                status: .done, statusAt: at(118), wait: nil, running: false, step: "已完成",
                summary: "行高改为按阅读列宽缓存，拖拽分屏不再触发全量重测。", isolation: .shared, worktree: nil,
                handoff: nil, outputs: [], spans: [span(190, 118)],
                stats: ProjectStats(turns: 3, tools: 44, activeMs: 49 * 60_000, files: 5, adds: 203, dels: 38, commits: 2, checksPassed: 1, checksFailed: 0),
                createdAt: at(192), updatedAt: at(118)
            ),
            ProjectTask(
                id: "r-d4", title: "依赖升级与构建体积排查", agent: "claude", sessionId: "ses-d4", earlier: [],
                status: .done, statusAt: at(155), wait: nil, running: false, step: "已完成",
                summary: "8 个依赖全部通过验证，无破坏性变化。", isolation: .shared, worktree: nil,
                handoff: nil, outputs: [], spans: [span(185, 155)],
                stats: ProjectStats(turns: 1, tools: 19, activeMs: 18 * 60_000, files: 1, adds: 8, dels: 8, commits: 1, checksPassed: 1, checksFailed: 0),
                createdAt: at(186), updatedAt: at(155)
            ),
        ]
        let tasks = [running] + doneTasks
        let counts = ProjectCounts(working: 1, waiting: 0, review: 0, done: doneTasks.count)
        let project = Project(
            id: p0.id, name: p0.name, tint: p0.tint, agent: p0.agent, cwd: p0.cwd, workspace: p0.workspace, coordinator: p0.coordinator,
            tasks: tasks, counts: counts, stats: p0.stats, context: p0.context, reports: p0.reports,
            wakes: p0.wakes, createdAt: p0.createdAt, updatedAt: p0.updatedAt
        )
        var projects = ProjectsModel.shared.sample.board.projects
        projects[0] = project
        ProjectsModel.shared.sample.board = ProjectsBoard(projects: projects, archived: ProjectsModel.shared.sample.board.archived, waiting: 0, updatedAt: at(0))

        func richModel(contextUsed: Int, contextSize: Int) throws -> AppModel {
            let model = try makeModel()
            model.quotas["claude"] = QuotaInfo(
                planTier: "Max",
                pools: [QuotaPool(id: "claude", label: "Claude", model: nil, buckets: [
                    QuotaBucket(id: "weekly_all", window: "weekly", remainingFraction: 0.97, resetMs: at(-3000), baselineCapUsd: 300),
                ], countsInSummary: true)],
                fetchedAt: at(0)
            )
            let chat = model.store(for: "coord")
            chat.usage = (contextUsed, contextSize)
            chat.configOptions = [
                ConfigOption(id: "model", name: "Model", category: "model", type: "select", current: .string("claude-opus-4-6"), choices: [
                    ConfigChoice(value: "claude-opus-4-6", name: "Opus 4.6", description: nil, group: nil),
                ]),
                ConfigOption(id: "thought_level", name: "Effort", category: "thought_level", type: "select", current: .string("high"), choices: [
                    ConfigChoice(value: "high", name: "High", description: nil, group: nil),
                ]),
                ConfigOption(id: "mode", name: "Mode", category: "mode", type: "select", current: .string("bypassPermissions"), choices: [
                    ConfigChoice(value: "bypassPermissions", name: "Bypass permissions", description: nil, group: nil),
                ]),
            ]
            return model
        }

        func capture(_ name: String, width: CGFloat, height: CGFloat, paneWidth: CGFloat?, task: String? = nil, contextUsed: Int = 20_000, contextSize: Int = 200_000) throws {
            MacProjectPanePrefs.shared.paneWidth = paneWidth
            let navigation = MacNavigation()
            navigation.windowSize = CGSize(width: width, height: height)
            navigation.openProject("p1", task: task)
            try renderWindow(
                name, size: CGSize(width: width, height: height), dark: false,
                view: MacRootView()
                    .environment(try richModel(contextUsed: contextUsed, contextSize: contextSize))
                    .environment(navigation)
                    .environment(\.locale, Locale(identifier: "zh-Hans"))
                    .defaultAppStorage(defaults)
            )
            XCTAssertEqual(navigation.projects.layoutKind, .side, name)
        }

        try capture("landscape_1920x970_default_360", width: 1920, height: 970, paneWidth: nil)
        try capture("landscape_1920x970_min_300", width: 1920, height: 970, paneWidth: 300)
        try capture("landscape_1920x970_max_560", width: 1920, height: 970, paneWidth: 560)
        try capture("landscape_1920x970_task_360", width: 1920, height: 970, paneWidth: nil, task: "r-run")
        try capture("landscape_1280x800_default_360", width: 1280, height: 800, paneWidth: nil)
        try capture("landscape_1280x800_min_300", width: 1280, height: 800, paneWidth: 300)
        try capture("landscape_1280x800_max_560", width: 1280, height: 800, paneWidth: 560)
        try capture("landscape_1280x800_task_360", width: 1280, height: 800, paneWidth: nil, task: "r-run")
    }

    /// Verifies live value growth (9% -> 10% and 99% -> 100%) and mode changes inside the real `MacComposerBarLayout`
    /// and `MacContextIndicator` without recreating the view hierarchy, asserting the label grows instead of wrapping.
    func testComposerBarLiveValueTransitions() throws {
        let state = LiveBarProbeState()
        let size = CGSize(width: 700, height: 220)
        let appearance = NSAppearance(named: .aqua)!
        let dir = snapshotDir

        appearance.performAsCurrentDrawingAppearance {
            MainActor.assumeIsolated {
                let hosting = NSHostingView(
                    rootView: LiveBarProbeView(state: state)
                        .environment(\.colorScheme, .light)
                        .environment(\.locale, Locale(identifier: "zh-Hans"))
                )
                hosting.appearance = appearance
                hosting.frame = CGRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = appearance
                window.backgroundColor = .windowBackgroundColor
                window.contentView = hosting

                func settleAndSnap(_ name: String?) {
                    hosting.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.12))
                    hosting.layoutSubtreeIfNeeded()
                    guard let name, let dir else { return }
                    let bitmap = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                    )!
                    bitmap.size = size
                    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                    if let png = bitmap.representation(using: .png, properties: [:]) {
                        try? png.write(to: dir.appendingPathComponent("\(name).png"))
                    }
                }

                // 1. Start at 9% beside "5h 97%" and "周 97%"
                settleAndSnap(nil)
                let w9 = state.contextSize.width
                XCTAssertGreaterThan(w9, 40, "9% label must not be squeezed to icon width")
                XCTAssertEqual(state.contextSize.height, 28, accuracy: 0.5)

                // 2. Live grow 9% -> 10% in the same view
                state.used = 20_000
                settleAndSnap("composer_bar_live_9_to_10pct")
                let w10 = state.contextSize.width
                XCTAssertGreaterThan(w10, w9, "10% must grow wider than 9% in a live view")
                XCTAssertEqual(state.contextSize.height, 28, accuracy: 0.5)
                settleAndSnap("composer_bar_10pct")

                // 3. Live grow mode and jump to 99%
                state.mode = "Bypass permissions"
                state.used = 198_000
                settleAndSnap(nil)
                let w99 = state.contextSize.width
                XCTAssertEqual(w99, w10, accuracy: 1.0, "99% stays two-digit width beside long mode label")
                XCTAssertGreaterThan(state.modeMenuSize.width, 130, "mode label gets its full width before Spacer")

                // 4. Live grow 99% -> 100% in the same view
                state.used = 200_000
                settleAndSnap("composer_bar_live_99_to_100pct")
                let w100 = state.contextSize.width
                XCTAssertGreaterThan(w100, w99, "100% must grow wider than 99% in a live view")
                XCTAssertEqual(state.contextSize.height, 28, accuracy: 0.5)
                settleAndSnap("composer_bar_100pct")

                window.orderOut(nil)
            }
        }
    }
}

@Observable
private final class LiveBarProbeState {
    var used = 18_000
    let size = 200_000
    var mode = "自动"
    var contextSize: CGSize = .zero
    var modeMenuSize: CGSize = .zero
}

private struct LiveBarProbeView: View {
    let state: LiveBarProbeState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row(title: "宽窗口 652 pt（5h 97%）", barWidth: 652, quota: "5h 97%", compact: false, tight: false, measure: true)
            row(title: "1280 窄面板 670 pt（周 97%）", barWidth: 622, quota: "周 97%", compact: false, tight: false, measure: false)
            row(title: "紧凑模式 <620 pt（1280 默认 610 pt）", barWidth: 562, quota: "周 97%", compact: true, tight: false, measure: false)
        }
        .padding(16)
        .frame(width: 700, height: 220, alignment: .topLeading)
        .background(Theme.macCanvas)
    }

    private func row(title: String, barWidth: CGFloat, quota: String, compact: Bool, tight: Bool, measure: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.caption).foregroundStyle(Theme.textSecondary)
            MacComposerBarLayout {
                icon("plus")
                icon("terminal")
                icon("command")
            } model: {
                HStack(spacing: 5) {
                    ProviderIcon(provider: .anthropic, size: 14)
                    Text(verbatim: "Opus 4.6").foregroundStyle(Theme.textPrimary)
                    Text(verbatim: "·").foregroundStyle(Theme.textTertiary).fixedSize()
                    Text(verbatim: "高").foregroundStyle(Theme.textSecondary).fixedSize()
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.textTertiary)
                }
                .font(Theme.MacFont.composerControl)
                .lineLimit(1)
                .padding(.horizontal, 8).frame(height: 28)
            } mode: {
                Menu { Text(verbatim: state.mode) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.fill").font(.system(size: 12, weight: .semibold))
                        if !tight { Text(verbatim: state.mode).lineLimit(1) }
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
                    }
                    .lineLimit(1)
                    .font(Theme.MacFont.composerControl)
                    .foregroundStyle(Theme.turbo)
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(Theme.turbo.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.turbo.opacity(0.35), lineWidth: 0.75) }
                }
                .customLabelMenu()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { if measure { state.modeMenuSize = $0 } }
            } trailing: {
                Button {} label: {
                    HStack(spacing: 5) {
                        RingGauge(fraction: 0.97, size: 12, lineWidth: 1.8, tint: Theme.accent)
                        if !compact { Text(verbatim: quota).foregroundStyle(Theme.textSecondary) }
                    }
                    .font(.system(size: 11.5).monospacedDigit())
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 7).frame(height: 28)
                }
                .buttonStyle(.plain)
                .fixedSize()
                MacContextIndicator(used: state.used, size: state.size, compact: compact)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { if measure { state.contextSize = $0 } }
                icon("arrow.trianglehead.2.counterclockwise")
                icon("mic")
                Circle().fill(Theme.accent).frame(width: 28, height: 28)
                    .overlay { Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) }
            }
            .frame(width: barWidth)
            .background(Theme.bgRaised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.macHairline, lineWidth: 1) }
        }
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
            .frame(width: 28, height: 28)
    }
}
