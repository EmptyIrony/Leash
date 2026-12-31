import Foundation

/// Projects to look at without agents (Settings and the Mac's View menu turn them on): one in full swing, one quiet, one
/// through. Their words are data, as the coordinator and its tasks would write them, so they are not localized.
struct SampleProjects {
    var board: ProjectsBoard
    /// Task id → the request it waits for.
    var requests: [String: PendingRequest] = [:]
    private var records: [String: [ProjectEntry]] = [:]
    private var reports: [String: ProjectReport] = [:]
    private var made = 0

    static func label(_ agent: String) -> String {
        switch agent {
        case "claude": "Claude Code"
        case "codex": "Codex"
        case "agy": "Antigravity"
        default: agent
        }
    }

    // MARK: asked for one at a time

    func context(_ id: String) -> ProjectContextResult {
        let info = board.projects.first { $0.id == id }?.context
        return ProjectContextResult(markdown: Self.notes, info: info ?? ProjectContextInfo(revision: 1, chars: Self.notes.count, preview: "", updatedAt: nil, by: nil))
    }

    func report(_ id: String) throws -> ProjectReport {
        guard let r = reports[id] else { throw BridgeError(code: -1, message: "no such report") }
        return r
    }

    func detail(_ taskId: String, in id: String) throws -> ProjectTaskDetail {
        guard let t = board.projects.first(where: { $0.id == id })?.tasks.first(where: { $0.id == taskId }) else {
            throw BridgeError(code: -1, message: "no such task")
        }
        return ProjectTaskDetail(task: t, entries: records[taskId] ?? [])
    }

    // MARK: changes

    mutating func create(name: String, agent: String, folder: String?, tint: ProjectTint, goal: String) -> Project {
        made += 1
        let now = Date().timeIntervalSince1970 * 1000
        let p = Self.project("sample-new-\(made)", name, tint, agent: agent, cwd: folder ?? "/Users/me", step: goal, tasks: [], reports: [], created: now, updated: now)
        rebuild(board.projects.isEmpty ? [p] : [p] + board.projects)
        return p
    }

    mutating func archive(_ id: String) {
        guard let p = board.projects.first(where: { $0.id == id }) else { return }
        let gone = ArchivedProject(id: p.id, name: p.name, tint: p.tint, agent: p.agent, tasks: p.tasks.count, archivedAt: Date().timeIntervalSince1970 * 1000)
        archivedProjects[id] = p
        rebuild(board.projects.filter { $0.id != id }, archived: [gone] + board.archived)
    }

    mutating func restore(_ id: String) {
        guard let p = archivedProjects.removeValue(forKey: id) else { return }
        rebuild([p] + board.projects, archived: board.archived.filter { $0.id != id })
    }
    private var archivedProjects: [String: Project] = [:]

    mutating func reply(_ text: String, to taskId: String, in id: String) {
        let now = Date().timeIntervalSince1970 * 1000
        records[taskId, default: []].append(Self.entry(taskId + "-\(now)", now, .you, text: text))
        requests[taskId] = nil
        set(taskId, in: id, status: .working)
    }

    /// The request is answered: its task goes on.
    mutating func answered(_ key: String) {
        guard let taskId = requests.first(where: { $0.value.key == key })?.key,
              let p = board.projects.first(where: { $0.tasks.contains { $0.id == taskId } }) else { return }
        requests[taskId] = nil
        set(taskId, in: p.id, status: .working)
    }

    mutating func set(_ taskId: String, in id: String, status: ProjectTaskStatus, reason: ProjectWaitReason? = nil) {
        let now = Date().timeIntervalSince1970 * 1000
        rebuild(board.projects.map { p in
            guard p.id == id else { return p }
            let tasks = p.tasks.map { t -> ProjectTask in
                guard t.id == taskId else { return t }
                let running = status == .working
                let spans = running ? t.spans + [ProjectSpan(start: now, end: nil)] : t.spans.map { ProjectSpan(start: $0.start, end: $0.end ?? now) }
                return Self.task(t.id, t.title, agent: t.agent, status, at: now, wait: reason.map { ProjectTaskWait(reason: $0, at: now, requestKey: nil, detail: nil) },
                                 step: t.step, summary: t.summary, worktree: t.worktree, outputs: t.outputs, spans: spans, stats: t.stats, created: t.createdAt)
            }
            return Self.project(p.id, p.name, p.tint, agent: p.agent, cwd: p.cwd, step: p.coordinator.step, tasks: tasks, reports: p.reports,
                                context: p.context, created: p.createdAt, updated: now)
        }, archived: board.archived)
        if status != .working || reason != nil {
            records[taskId, default: []].append(Self.entry(taskId + "-s\(now)", now, .status, status: status, reason: reason))
        }
    }

    private mutating func rebuild(_ projects: [Project], archived: [ArchivedProject]? = nil) {
        board = ProjectsBoard(projects: projects, archived: archived ?? board.archived, waiting: projects.reduce(0) { $0 + $1.counts.waiting },
                              updatedAt: Date().timeIntervalSince1970 * 1000)
    }
}

// MARK: - what is in it

extension SampleProjects {
    init(now: Date = Date()) {
        let at = { (minutes: Double) in (now.timeIntervalSince1970 - minutes * 60) * 1000 }
        let span = { (from: Double, to: Double?) in ProjectSpan(start: at(from), end: to.map(at)) }
        let file = { (id: String, path: String, adds: Int, dels: Int) in
            ProjectOutput(id: id, kind: .file, label: path.split(separator: "/").last.map(String.init) ?? path, target: path, at: at(6), adds: adds, dels: dels, passed: nil)
        }
        let made = { (id: String, kind: ProjectOutputKind, label: String, target: String, passed: Bool?) in
            ProjectOutput(id: id, kind: kind, label: label, target: target, at: at(5), adds: nil, dels: nil, passed: passed)
        }
        let release: [ProjectTask] = [
            Self.task("t1", "修复 Mac 聊天滚动跳动", agent: "claude", .working, at: at(9), step: "在 NSTableView 里量第 312 行的高度", worktree: Self.tree("scroll-jump", ahead: 2, dirty: true),
                      outputs: [file("o1", "ios/LeashMac/Chat/MacTranscriptList.swift", 142, 38), file("o2", "ios/LeashMac/Chat/RowHeights.swift", 61, 0)],
                      spans: [span(96, 71), span(64, 40), span(9, nil)], stats: Self.stats(3, tools: 88, minutes: 49, files: 2, adds: 203, dels: 38, commits: 2, passed: 1), created: at(97)),
            Self.task("t2", "商店弹窗卡死排查", agent: "claude", .waitingOnYou, at: at(4), wait: ProjectTaskWait(reason: .permission, at: at(4), requestKey: "sample-1", detail: nil),
                      step: "找到了：弹窗动画等一个永远不来的回调", outputs: [file("o3", "ios/Leash/Views/Store/StoreSheet.swift", 24, 31)],
                      spans: [span(58, 33), span(21, 4)], stats: Self.stats(2, tools: 41, minutes: 42, files: 1, adds: 24, dels: 31), created: at(59)),
            Self.task("t3", "Live Activity 新样式", agent: "agy", .waitingOnYou, at: at(12),
                      wait: ProjectTaskWait(reason: .decision, at: at(12), requestKey: nil, detail: "锁屏上放进度环还是文字？两版都做好了，截图在 Outputs 里，你挑一个。"),
                      step: "两版都画好了", outputs: [made("o4", .doc, "live-activity-options.md", "docs/live-activity-options.md", nil)],
                      spans: [span(80, 52), span(30, 12)], stats: Self.stats(2, tools: 36, minutes: 46, files: 4, adds: 310, dels: 12, commits: 1), created: at(81)),
            Self.task("t4", "协议 fixture 补齐", agent: "codex", .readyForReview, at: at(18), step: "三端 round-trip 全过",
                      summary: "补了 14 个 fixture，三端都能 round-trip。顺手修了 Kotlin 端漏读的一个可选字段。", worktree: Self.tree("fixtures", ahead: 3, dirty: false),
                      outputs: [made("o5", .check, "cargo test protocol::", "cargo test protocol::", true), made("o6", .commit, "fixtures: cover every push", "8f2c1ab", nil),
                                file("o7", "fixtures/protocol/QueuePush.json", 48, 0)],
                      spans: [span(90, 66), span(50, 18)], stats: Self.stats(2, tools: 57, minutes: 56, files: 16, adds: 522, dels: 9, commits: 3, passed: 4), created: at(91)),
            Self.task("t5", "更新日志和截图", agent: "claude", .working, at: at(3), step: "把 23 个 commit 归成 6 条给用户看的话", spans: [span(3, nil)],
                      stats: Self.stats(1, tools: 7, minutes: 0), created: at(3)),
            Self.task("t6", "Bark 重复推送", agent: "codex", .done, at: at(70), step: "合并完成", summary: "同一个请求在 iPhone 和 Mac 上只提醒一次。",
                      worktree: Self.tree("bark-dedupe", ahead: 0, dirty: false, state: .merged), outputs: [made("o8", .commit, "bridge: one alert per request", "41d09e7", nil)],
                      spans: [span(150, 121), span(112, 88)], stats: Self.stats(2, tools: 33, minutes: 53, files: 3, adds: 77, dels: 40, commits: 1, passed: 2), created: at(151)),
            Self.task("t7", "依赖升级检查", agent: "claude", .done, at: at(130), step: "没有要改的", summary: "8 个依赖都能升，没有破坏性变化；已写进备忘录。",
                      spans: [span(150, 132)], stats: Self.stats(1, tools: 19, minutes: 18, files: 1, adds: 8, dels: 8, commits: 1, passed: 1), created: at(151)),
        ]
        let backend: [ProjectTask] = [
            Self.task("b1", "结算接口幂等", agent: "codex", .working, at: at(14), step: "补超时重试那条路径的测试", spans: [span(44, 20), span(14, nil)],
                      stats: Self.stats(2, tools: 29, minutes: 24, files: 5, adds: 188, dels: 60, commits: 1, passed: 1, failed: 1), created: at(45)),
            Self.task("b2", "慢查询定位", agent: "claude", .readyForReview, at: at(26), step: "加了联合索引", summary: "榜单查询从 840 ms 降到 31 ms，迁移脚本等你过目。",
                      outputs: [made("o9", .doc, "slow-queries.md", "docs/slow-queries.md", nil)], spans: [span(60, 26)],
                      stats: Self.stats(1, tools: 48, minutes: 34, files: 3, adds: 92, dels: 14, commits: 1, passed: 1), created: at(61)),
        ]
        let head = ProjectReportHead(id: "r1", at: at(16), title: "1.4 发布进度", headline: "七件事做完两件，能不能今晚发版卡在两个等你拍板的问题上。")
        let older = ProjectReportHead(id: "r2", at: at(120), title: "开工安排", headline: "拆成七个任务，三个可以立刻并行。")
        let projects = [
            Self.project("p1", "Leash 1.4 发布", .indigo, agent: "claude", cwd: "/Users/me/Projects/Leash", step: "两件事等你：商店弹窗的命令要批准，Live Activity 要挑一版。",
                         tasks: release, reports: [head, older], created: at(152), updated: at(3), running: true),
            Self.project("p2", "结算后端重构", .mint, agent: "codex", cwd: "/home/me/game-server", step: "幂等快好了，慢查询可以看了。", tasks: backend, reports: [],
                         created: at(62), updated: at(14)),
        ]
        board = ProjectsBoard(projects: projects, archived: [ArchivedProject(id: "p0", name: "官网改版", tint: .coral, agent: "claude", tasks: 5, archivedAt: at(60 * 26))],
                              waiting: 2, updatedAt: at(0))
        requests = ["t2": PendingRequest(key: "sample-1", agentId: "claude", method: "session/request_permission", sessionId: nil, params: Self.permission)]
        records = Self.records(at)
        for h in [head, older] {
            reports[h.id] = ProjectReport(head: h, body: Self.reportBody, metrics: [
                ProjectMetric(label: "可以发版", value: "71%", tone: .attention), ProjectMetric(label: "已完成", value: "2 / 7", tone: .good),
                ProjectMetric(label: "等你", value: "2", tone: .attention), ProjectMetric(label: "崩溃率", value: "0.02%", tone: .good),
            ], counts: projects[0].counts, stats: projects[0].stats, lanes: release.map { ProjectLane(taskId: $0.id, title: $0.title, agent: $0.agent, status: $0.status, spans: $0.spans) },
                                          outputs: release.flatMap(\.outputs))
        }
    }

    private static func records(_ at: (Double) -> Double) -> [String: [ProjectEntry]] {
        ["t2": [
            entry("e1", at(59), .brief, text: "用户反馈商店弹窗偶尔卡死，只能杀进程。请复现、定位，并给出最小修复。先别改购买流程。"),
            entry("e2", at(33), .agent, agent: "claude", text: "能稳定复现：网络慢的时候，弹窗的出场动画在等 `onDismiss`，而它只在动画结束后才会触发，互相等住了。", work: BoardWork(ms: 25 * 60_000, tools: 27)),
            entry("e3", at(21), .coordinator, text: "方向对。改成动画不依赖回调，另外补一个网络慢的测试。"),
            entry("e4", at(4), .agent, agent: "claude", text: "改好了。想在模拟器里跑一遍慢网络，需要你批准这条命令。", work: BoardWork(ms: 17 * 60_000, tools: 14)),
            entry("e5", at(4), .status, status: .waitingOnYou, reason: .permission),
        ], "t3": [
            entry("e6", at(81), .brief, text: "给 Live Activity 出两版锁屏样式，iPhone 和 Mac 菜单栏都要看得清。"),
            entry("e7", at(12), .agent, agent: "agy", text: "**A 版**：进度环加剩余时间。**B 版**：一行字说清楚正在做什么。深浅色都试过了。", work: BoardWork(ms: 46 * 60_000, tools: 36)),
            entry("e8", at(12), .status, text: "锁屏上放进度环还是文字？", status: .waitingOnYou, reason: .decision),
        ], "t4": [
            entry("e9", at(91), .brief, text: "把所有推送消息的 fixture 补齐，三端都要 round-trip。"),
            entry("e10", at(18), .agent, agent: "codex", text: "补了 14 个 fixture，全部通过。Kotlin 端漏读了一个可选字段，一并修了。", work: BoardWork(ms: 56 * 60_000, tools: 57)),
            entry("e11", at(18), .status, status: .readyForReview),
        ]]
    }

    private static let permission: JSON = [
        "toolCall": ["toolCallId": "sample-1", "title": "xcrun simctl launch booted dev.leash.app --slow-network", "kind": "execute"],
        "options": [["optionId": "once", "kind": "allow_once", "name": "Allow"], ["optionId": "no", "kind": "reject_once", "name": "Deny"]],
    ]

    private static let notes = """
    # 1.4 发布

    **目标**：这周五前提审，不带已知的卡死问题。

    ## 约定
    - 改动都走 worktree，合并前跑完整测试
    - 文案中英文都要，先写中文
    - 不升级最低系统版本

    ## 已经定了的
    - 滚动列表换成 NSTableView，只在 Mac 上
    - 同一个请求只在一台设备上提醒

    ## 还没定的
    - Live Activity 用进度环还是文字
    """

    private static let reportBody = """
    ## 结论
    今晚**可以发 TestFlight**，正式提审还差两件要你决定的事。

    ## 做完的
    - Bark 重复推送已合并，实测同一个请求只响一次
    - 依赖都升级了，没有破坏性变化

    ## 等你的
    1. **商店弹窗**：修复写好了，差一次慢网络实测
    2. **Live Activity**：进度环还是文字，选一版

    ## 接下来
    滚动跳动预计再有一轮就能收尾，之后我会合并 fixture 分支并重跑全部测试。
    """

    // MARK: making them

    private static func tree(_ name: String, ahead: Int, dirty: Bool, state: ProjectWorktreeState = .active) -> ProjectWorktree {
        ProjectWorktree(path: "/Users/me/Projects/.leash-worktrees/" + name, branch: "leash/" + name, base: "main", state: state, ahead: ahead, dirty: dirty)
    }

    private static func stats(_ turns: Int, tools: Int, minutes: Double, files: Int = 0, adds: Int = 0, dels: Int = 0, commits: Int = 0, passed: Int = 0, failed: Int = 0) -> ProjectStats {
        ProjectStats(turns: turns, tools: tools, activeMs: minutes * 60_000, files: files, adds: adds, dels: dels, commits: commits, checksPassed: passed, checksFailed: failed)
    }

    private static func entry(_ id: String, _ at: Double, _ kind: ProjectEntryKind, agent: String? = nil, text: String? = nil, work: BoardWork? = nil,
                              status: ProjectTaskStatus? = nil, reason: ProjectWaitReason? = nil) -> ProjectEntry {
        ProjectEntry(id: id, at: at, kind: kind, agent: agent, text: text, work: work, status: status, reason: reason, to: nil)
    }

    private static func task(_ id: String, _ title: String, agent: String, _ status: ProjectTaskStatus, at: Double, wait: ProjectTaskWait? = nil, step: String, summary: String? = nil,
                             worktree: ProjectWorktree? = nil, outputs: [ProjectOutput] = [], spans: [ProjectSpan], stats: ProjectStats, created: Double) -> ProjectTask {
        ProjectTask(id: id, title: title, agent: agent, sessionId: nil, earlier: [], status: status, statusAt: at, wait: status == .waitingOnYou ? wait : nil,
                    running: status == .working, step: step, summary: summary, isolation: worktree == nil ? .shared : .worktree, worktree: worktree, handoff: nil,
                    outputs: outputs, spans: spans, stats: stats, createdAt: created, updatedAt: at)
    }

    private static func project(_ id: String, _ name: String, _ tint: ProjectTint, agent: String, cwd: String, step: String, tasks: [ProjectTask], reports: [ProjectReportHead],
                                context: ProjectContextInfo? = nil, created: Double, updated: Double, running: Bool = false) -> Project {
        let count = { (s: ProjectTaskStatus) in tasks.filter { $0.status == s }.count }
        let sum = { (k: KeyPath<ProjectStats, Int>) in tasks.reduce(0) { $0 + $1.stats[keyPath: k] } }
        let total = ProjectStats(turns: sum(\.turns), tools: sum(\.tools), activeMs: tasks.reduce(0) { $0 + $1.stats.activeMs }, files: sum(\.files), adds: sum(\.adds),
                                 dels: sum(\.dels), commits: sum(\.commits), checksPassed: sum(\.checksPassed), checksFailed: sum(\.checksFailed))
        let notesInfo = context ?? ProjectContextInfo(revision: 4, chars: notes.count, preview: "目标：这周五前提审，不带已知的卡死问题。", updatedAt: updated, by: .coordinator)
        return Project(id: id, name: name, tint: tint, agent: agent, cwd: cwd, workspace: nil,
                       coordinator: ProjectCoordinator(sessionId: nil, since: created, running: running, pending: 0, step: step, contextUsed: 68_000, contextSize: 200_000,
                                                       crowded: false, earlier: [], error: nil),
                       tasks: tasks, counts: ProjectCounts(working: count(.working), waiting: count(.waitingOnYou), review: count(.readyForReview), done: count(.done)),
                       stats: total, context: notesInfo, reports: reports, wakes: ProjectWakes(enabled: true, used: 3, limit: 12, held: false), createdAt: created, updatedAt: updated)
    }
}
