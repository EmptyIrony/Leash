import AppKit
import QuartzCore
import SwiftUI
@testable import Leash

/// Shared story environment matching `.claude/worktrees/_thread-motion/mock/scene.js` (A.mp4) for real-window
/// GPU tests, 60 fps films, and performance benchmarks.
@MainActor
enum MacProjectThreadStory {
    @MainActor
    struct Env {
        let model: AppModel
        let nav: MacNavigation
        let state: MacProjectsState
        let coordStore: ChatStore
        let nowMs: Double
        let e1: ProjectTask
        let e2: ProjectTask
        let doneTasks: [ProjectTask]
        var baseTasks: [ProjectTask] { [e2, e1] + doneTasks }
        /// The tester's own preferences, for `cleanup`.
        let theirs: (placement: MacProjectPanePlacement, paneWidth: CGFloat?)
        private let seqBox = SeqBox()

        final class SeqBox { var seq = 100 }

        func pushBoard(tasks: [ProjectTask], coordinatorRunning: Bool = true) {
            let proj = MacProjectThreadStory.makeProject(tasks: tasks, nowMs: nowMs, running: coordinatorRunning)
            let board = ProjectsBoard(projects: [proj], archived: [], waiting: 0, updatedAt: nowMs + Double(seqBox.seq) * 1000)
            seqBox.seq += 1
            if let encoded = try? JSON(encoding: board) {
                model.handle(.object(["op": .string("projects"), "board": encoded]))
            }
        }

        func finishCoordinatorAnswer() {
            seqBox.seq += 1
            let content: JSON = ["type": "text", "text": "四个任务都派出去了。做完我先检查一遍，再告诉你结果。"]
            let upd: JSON = ["sessionUpdate": "agent_message_chunk", "messageId": "fin-answer", "content": content]
            coordStore.ingest(seq: seqBox.seq, update: upd, live: true)
            seqBox.seq += 1
            let stats: JSON = [
                "sessionUpdate": "leash_turn_stats",
                "durationMs": 41200,
                "outputTokens": 3000,
                "inputTokens": 8,
                "cachedReadTokens": 19000,
                "costUsd": 0.22,
                "tokensPerSecond": 73.0,
            ]
            coordStore.ingest(seq: seqBox.seq, update: stats, live: true)
            coordStore.running = false
            coordStore.lastStopReason = "end_turn"
        }

        func streamAnswerChunk(_ text: String) {
            seqBox.seq += 1
            let content: JSON = ["type": "text", "text": JSON.string(text)]
            let upd: JSON = ["sessionUpdate": "agent_message_chunk", "messageId": "stream-bench", "content": content]
            coordStore.ingest(seq: seqBox.seq, update: upd, live: true)
        }

        func emitLiveReturnEvent(taskId: String, title: String) {
            seqBox.seq += 1
            let eventItem: JSON = ["taskId": JSON.string(taskId), "title": JSON.string(title), "status": "readyForReview"]
            let projectNote: JSON = ["kind": "events", "events": JSON.array([eventItem])]
            let leashMeta: JSON = ["synthetic": true, "project": projectNote]
            let content: JSON = ["type": "text", "text": "任务已完成，待验收。"]
            let update: JSON = [
                "sessionUpdate": "user_message_chunk",
                "messageId": JSON.string("ret-\(seqBox.seq)"),
                "content": content,
                "_meta": ["leash": leashMeta],
            ]
            coordStore.ingest(seq: seqBox.seq, update: update, live: true)
        }

        func cleanup() {
            model.connection = .idle
            ProjectsModel.shared.forcesSample = false
            MacProjectPanePrefs.shared.placement = theirs.placement
            MacProjectPanePrefs.shared.paneWidth = theirs.paneWidth
        }
    }

    struct WorkspaceHost: View {
        let projectId: String
        let state: MacProjectsState

        var body: some View {
            if let p = ProjectsModel.shared.project(projectId) {
                MacProjectWorkspace(project: p, state: state)
            }
        }
    }

    static func makeEnvironment(portrait: Bool) -> Env {
        let nowMs = Date().timeIntervalSince1970 * 1000
        let model = AppModel.shared
        model.connection = .connected
        ProjectsModel.shared.forcesSample = false
        let theirs = (MacProjectPanePrefs.shared.placement, MacProjectPanePrefs.shared.paneWidth)
        MacProjectPanePrefs.shared.placement = portrait ? .top : .trailing
        MacProjectPanePrefs.shared.paneWidth = portrait ? nil : 360

        let e2 = makeTask(id: "e2", title: "显示 Tailscale 是直连还是中转", agent: "agy", status: .working, step: "grep -n \"visible…geConnectionTest", minutes: 16, files: 22, adds: 1420, dels: 27, nowMs: nowMs, createdOffsetMin: 24)
        let e1 = makeTask(id: "e1", title: "弱网第一步：断线及时发现", agent: "claude", status: .working, step: "cargo test outbox::", minutes: 32, files: 9, adds: 612, dels: 48, nowMs: nowMs, createdOffsetMin: 38)
        let doneTasks: [ProjectTask] = (1...19).map { (i: Int) -> ProjectTask in
            let agent = i % 2 == 0 ? "claude" : "codex"
            let offset = Double(60 + i * 5)
            return makeTask(id: "d\(i)", title: "已完成任务 \(i)", agent: agent, status: .done, step: "", minutes: 12, files: 2, adds: 40, dels: 10, nowMs: nowMs, createdOffsetMin: offset)
        }
        let proj = makeProject(tasks: [e2, e1] + doneTasks, nowMs: nowMs, running: true)
        let board = ProjectsBoard(projects: [proj], archived: [], waiting: 0, updatedAt: nowMs)
        if let json = try? JSON(encoding: board) {
            model.applyProjectsBoard(json)
        }

        let store = model.store(for: "coord-leash")
        store.agent = "claude"
        store.attached = true
        store.loading = false
        store.running = true
        store.turnStartedAt = Date().addingTimeInterval(-41.3)
        let earlierProse = """
        我先梳理了一遍三个端现在的表现，把主要差异列在下面：

        - 线程和连线动效：只在当前打开的项目页面、窗口可见且两端都在视野内时触发，绝不在首次加载、重连、恢复或切换项目时重播。
        - 列表留白与落地：右侧任务列表在细线到达前约 220 ms 平滑腾出空位，细线抵达图标边缘后再用轻弹簧展开图标与文字。
        - 返回路径区分：任务完成后返回大管家时走另一侧曲线和节奏，「任务动态」卡片从细线落点展开。
        - 焦点与可访问性：连线层完全点击穿透，不干扰滚动、选区、快捷键和 VoiceOver；开启减弱动态效果后自动切换为短淡入。
        - 队列与插队状态：插队消息进场后保留上一段仍在执行的工具步骤，新段落保持清晰，不再提前打勾。
        - 协议与双端校验：桥接协议字段由 Rust typeshare 统一生成，Swift 与 Kotlin 端严格校验并共享黄金测试夹具。

        我看了下代码，应该这样：你的消息一插进来，界面就从那里另起一段。还在跑的命令留在了上一段，新的一段是空的，就默认显示「思考中」。上面那段还提前打了勾，也不对。

        插队功能本身不动，只改显示。要不要现在就派？
        """
        let c1: JSON = ["type": "text", "text": JSON.string(earlierProse)]
        let u1: JSON = ["sessionUpdate": "agent_message_chunk", "messageId": "m1", "content": c1]
        let msg1: JSON = ["seq": 1, "update": u1]

        let c2: JSON = ["type": "text", "text": "行，那就先做插队显示。另外手机选文件没反应、协议 fixture、协调者关得太早，这三个也一起派了吧。"]
        let u2: JSON = ["sessionUpdate": "user_message_chunk", "messageId": "m2", "content": c2]
        let msg2: JSON = ["seq": 2, "update": u2]

        let c3: JSON = ["type": "text", "text": "好。插队那个牵涉的状态比较多，我先单独派出去。另外三个互不影响，可以同时做。"]
        let u3: JSON = ["sessionUpdate": "agent_message_chunk", "messageId": "m3", "content": c3]
        let msg3: JSON = ["seq": 3, "update": u3]
        store.reset(events: [msg1, msg2, msg3])
        store.lastSeq = 10
        store.liveTelemetry.turnUsage = LiveTurnUsage(inputTokens: 1000, cachedReadTokens: 19000, outputTokens: 1200)

        if model.agents.isEmpty {
            model.agents = [
                AgentInfo(BridgeFrames.agent("claude", label: "Claude Code")),
                AgentInfo(BridgeFrames.agent("agy", label: "Antigravity")),
                AgentInfo(BridgeFrames.agent("codex", label: "Codex")),
            ]
        }

        let nav = MacNavigation()
        nav.windowSize = portrait ? CGSize(width: 840, height: 1360) : CGSize(width: 1340, height: 960)
        let state = MacProjectsState(isMain: true)
        state.show("proj-leash")
        return Env(model: model, nav: nav, state: state, coordStore: store, nowMs: nowMs, e1: e1, e2: e2, doneTasks: doneTasks, theirs: theirs)
    }

    static func mount(env: Env, size: CGSize, dark: Bool) -> (NSWindow, NSHostingView<AnyView>) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: 60, y: 60), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        let root = AnyView(
            WorkspaceHost(projectId: "proj-leash", state: env.state)
                .environment(env.model)
                .environment(env.nav)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.scenePhase, .active)
                .environment(\.isWindowVisible, true)
                .frame(width: size.width, height: size.height)
        )
        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        let hosted = NSHostingView(rootView: root)
        hosted.appearance = appearance
        hosted.frame = NSRect(origin: .zero, size: size)
        container.addSubview(hosted)
        window.contentView = container
        window.orderFront(nil)
        pump(hosted, seconds: 0.45)
        env.coordStore.loadError = nil
        env.coordStore.attached = true
        pump(hosted, seconds: 0.15)
        return (window, hosted)
    }

    static func pump(_ view: NSView, seconds: TimeInterval) {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        view.layoutSubtreeIfNeeded()
    }

    static func retimeNewAnimations(in layer: CALayer, targetBegin: CFTimeInterval) {
        for key in layer.animationKeys() ?? [] where key != "leash.threadFlight" {
            if let anim = layer.animation(forKey: key), (anim.value(forKey: "leashRetimed") as? Bool) != true {
                if let copy = anim.copy() as? CAAnimation {
                    copy.beginTime = targetBegin
                    copy.setValue(true, forKey: "leashRetimed")
                    layer.removeAnimation(forKey: key)
                    layer.add(copy, forKey: key)
                }
            }
        }
        for sub in layer.sublayers ?? [] {
            retimeNewAnimations(in: sub, targetBegin: targetBegin)
        }
    }

    static func writeBGRAAsPNG(_ bgra: [UInt8], width: Int, height: Int, to url: URL) throws {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var i = 0
        while i < bgra.count {
            rgba[i] = bgra[i + 2]
            rgba[i + 1] = bgra[i + 1]
            rgba[i + 2] = bgra[i]
            rgba[i + 3] = bgra[i + 3]
            i += 4
        }
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: width * 4, bitsPerPixel: 32
        )!
        rgba.withUnsafeBytes { src in memcpy(rep.bitmapData!, src.baseAddress!, rgba.count) }
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }

    static func processCPUTimeSeconds() -> Double {
        var ru = rusage()
        getrusage(RUSAGE_SELF, &ru)
        let u = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1_000_000.0
        let s = Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1_000_000.0
        return u + s
    }

    static func makeTask(
        id: String, title: String, agent: String, status: ProjectTaskStatus, step: String,
        summary: String? = nil, minutes: Double, files: Int, adds: Int, dels: Int, ahead: Int = 0,
        nowMs: Double, createdOffsetMin: Double
    ) -> ProjectTask {
        let created = nowMs - createdOffsetMin * 60_000
        let wt: ProjectWorktree? = ahead > 0 ? ProjectWorktree(path: "/tmp/\(id)", branch: "leash/\(id)", base: "main", state: .active, ahead: ahead, dirty: false) : nil
        return ProjectTask(
            id: id, title: title, agent: agent, sessionId: "sess-\(id)", earlier: [],
            status: status, statusAt: created, wait: nil, running: status == .working,
            step: step, summary: summary, isolation: wt == nil ? .shared : .worktree,
            worktree: wt, handoff: nil, outputs: [],
            spans: [ProjectSpan(start: created, end: status == .working ? nil : nowMs)],
            stats: ProjectStats(turns: 2, tools: 12, activeMs: minutes * 60_000, files: files, adds: adds, dels: dels, commits: ahead, checksPassed: 1, checksFailed: 0),
            createdAt: created, updatedAt: nowMs
        )
    }

    static func makeProject(tasks: [ProjectTask], nowMs: Double, running: Bool) -> Project {
        Project(
            id: "proj-leash", name: "Leash", tint: .indigo, agent: "claude", cwd: "/Users/jerryzhou/workspace/Leash", workspace: nil,
            coordinator: ProjectCoordinator(sessionId: "coord-leash", since: nowMs - 3600_000, running: running, pending: 0, step: "思考中", contextUsed: 68_000, contextSize: 200_000, crowded: false, earlier: [], error: nil),
            tasks: tasks,
            counts: ProjectCounts(
                working: tasks.filter { $0.status == .working }.count,
                waiting: tasks.filter { $0.status == .waitingOnYou }.count,
                review: tasks.filter { $0.status == .readyForReview }.count,
                done: tasks.filter { $0.status == .done }.count
            ),
            stats: ProjectStats(turns: 10, tools: 40, activeMs: 3600_000, files: 31, adds: 2032, dels: 75, commits: 2, checksPassed: 4, checksFailed: 0),
            context: ProjectContextInfo(revision: 4, chars: 120, preview: "Leash Mac", updatedAt: nowMs, by: .coordinator),
            reports: [],
            wakes: ProjectWakes(enabled: true, used: 2, limit: 12, held: false),
            createdAt: nowMs - 7200_000, updatedAt: nowMs
        )
    }
}
