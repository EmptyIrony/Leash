import Foundation

// The sample board the Team view plays until the bridge sends a real one: three agents on a small game, with the
// owner's usual flows (Claude Code builds UI → Antigravity makes the SFX; Codex reviews → Claude Code fixes → Codex
// reviews again and merges) and a minute of scripted work on top. Its words are data (they would come from the
// extension and the agents), so they are not localized.

extension TeamBoard {
    mutating func edit(_ id: String, _ change: (inout TeamThread) -> Void) {
        guard let i = threads.firstIndex(where: { $0.id == id }) else { return }
        change(&threads[i])
    }

    mutating func log(_ id: String, _ kind: TeamEntry.Kind, at: Date = Date(), key: String? = nil) {
        edit(id) { $0.entries.append(TeamEntry(id: key ?? UUID().uuidString, at: at, kind: kind)) }
    }
}

@MainActor
enum SampleTeam {
    struct Step {
        /// Seconds after the step before.
        let after: Double
        let apply: (inout TeamBoard, Date) -> Void
    }

    /// Agents the sample puts on another computer (Claude Code on a Linux box): handing one a thread it has not
    /// worked on asks for the folder there the first time, as the bridge does.
    static let remote: Set<String> = ["claude"]

    static func board(now: Date) -> TeamBoard {
        let ago = { (minutes: Double) in now.addingTimeInterval(-minutes * 60) }
        var b = TeamBoard()
        b.members = [
            TeamMember(id: "claude", name: "Claude Code", role: "通常做后端", home: "/home/me/game", isRemote: true),
            TeamMember(id: "agy", name: "Antigravity", role: "通常做设计和 SFX", home: "/Users/me/Projects/game"),
            TeamMember(id: "codex", name: "Codex", role: "通常做 review 和合并", home: "/Users/me/Projects/game"),
        ]
        b.states = ["claude": .working, "agy": .working, "codex": .working]
        b.threads = [
            TeamThread(id: "44", ref: "#44", title: "结算接口幂等", holder: "claude", usual: "claude", step: "修 review 意见", round: 3,
                       from: "codex", heldSince: ago(12), participants: ["claude", "codex"], running: true, auto: 2),
            TeamThread(id: "45", ref: "#45", title: "Boss 技能命中事件", holder: "claude", usual: "claude", step: "实现中",
                       heldSince: ago(25), participants: ["claude"], running: true),
            TeamThread(id: "48", ref: "#48", title: "主菜单按钮手感", holder: "claude", usual: "claude", step: "调按钮回弹",
                       heldSince: ago(6), ask: "回弹曲线用哪种，和整体动效一致？", participants: ["claude"]),
            TeamThread(id: "46", ref: "#46", title: "结算界面音效", holder: "agy", usual: "agy", step: "生成 SFX",
                       from: "claude", heldSince: ago(5), participants: ["claude", "agy"], running: true, next: .handOver(to: "codex"), auto: 1),
            TeamThread(id: "39", ref: "#39", title: "Boss 二阶段特效", holder: "agy", usual: "agy", step: "等素材",
                       heldSince: ago(70), participants: ["agy"]),
            TeamThread(id: "43", ref: "#43", title: "存档迁移 PR", holder: "codex", usual: "codex", step: "审核 PR",
                       from: "claude", heldSince: ago(3), participants: ["claude", "codex"], running: true),
            TeamThread(id: "47", title: "每日 review：3 个问题", usual: "claude", step: "Codex 每日 review 发现",
                       heldSince: ago(20), participants: ["codex"]),
        ]
        b.log("44", .agent("claude", text: "结算接口加了服务端校验，PR #44 已开。", work: "工作了 18 分钟 · 改了 4 个文件", note: false), at: ago(50), key: "44a")
        b.log("44", .round(2, "Codex 退回：重复请求会发两次奖励，需要幂等键。"), at: ago(35), key: "44b")
        b.log("44", .agent("claude", text: "加了幂等键，按请求 id 去重。", work: "工作了 9 分钟 · 改了 2 个文件", note: false), at: ago(22), key: "44c")
        b.log("44", .round(3, "Codex 退回：幂等键没覆盖到超时重试的路径。"), at: ago(12), key: "44d")
        b.log("45", .you("实现 Boss 技能命中时的服务端事件 boss_skill_hit"), at: ago(26), key: "45a")
        b.log("45", .agent("claude", text: "事件结构定好了，正在接到战斗结算里。", work: "工作了 20 分钟 · 改了 5 个文件", note: false), at: ago(4), key: "45b")
        b.log("48", .you("把主菜单按钮按下去的反馈做得更有弹性一点"), at: ago(8), key: "48a")
        b.log("48", .agent("claude", text: "按钮的点击区域和按下状态改好了。回弹曲线我拿不准：spring 0.4 还是 0.55 更贴合整体风格，最好由做视觉的来定。",
                           work: "工作了 4 分钟 · 改了 6 个文件", note: false), at: ago(2), key: "48b")
        b.log("46", .agent("claude", text: "结算界面做完了，需要胜利、失败、金币三个音效，时长写在 issue 里。", work: nil, note: false), at: ago(6), key: "46a")
        b.log("46", .event("claude", "按流程交给 Antigravity 配音效"), at: ago(5), key: "46b")
        b.log("46", .agent("agy", text: "胜利音效好了，正在做金币的连击音。", work: "工作了 5 分钟", note: false), at: ago(1), key: "46c")
        b.log("39", .agent("agy", text: "二阶段的粒子贴图还没给，先停在这里。", work: nil, note: false), at: ago(70), key: "39a")
        b.log("43", .event("claude", "开了 PR #43，交给 Codex 审核"), at: ago(3), key: "43a")
        b.log("47", .agent("codex", text: "每日 review：1) 存档写入没加锁；2) 日志里有 token；3) 战斗计时器在后台不暂停。", work: nil, note: false), at: ago(20), key: "47a")
        b.schedules = [
            TeamSchedule(id: "daily-audit", agent: "codex", title: "每日审计", text: "审计昨天的全部提交，把发现的问题开成 issue。", folder: "/Users/me/Projects/game",
                         hour: 8, minute: 30, days: nil, next: TeamSchedule.firstRun(hour: 8, minute: 30, days: nil, after: now), lastRun: ago(60 * 3)),
        ]
        b.doneToday = 2
        b.updatedAt = ago(0.5)
        return b
    }

    /// The note an agent writes when you hand its thread to another (the sample makes one up).
    static func handoffNote(_ t: TeamThread, from: String, question: String, names b: TeamBoard) -> String {
        let to = b.name(t.holder)
        if t.id == "48" && from == "claude" {
            return "交接给 \(to)：\n· 已完成：点击区域放大到 44pt，按下状态和禁用状态\n· 没定的：\(question.isEmpty ? "回弹曲线" : question)\n· 改动：MainMenuView.swift、MenuButtonStyle.swift 等 6 个文件\n· 当前分支：feat/menu-button-feel"
        }
        return "交接给 \(to)：\n· 进度：\(t.step)\n· 要你看的：\(question.isEmpty ? "接着做完" : question)\n· 改动和分支都在 \(t.ref ?? "这个线程") 里"
    }

    static let steps: [Step] = [
        // Codex sends #43 back: round 2, from Codex's lane to Claude Code's
        Step(after: 4) { b, now in
            b.edit("43") { $0.holder = "claude"; $0.from = "codex"; $0.round = 2; $0.step = "修 review 意见"; $0.heldSince = now }
            b.log("43", .round(2, "Codex 退回：迁移脚本没处理旧版本的空存档。"))
            b.states["codex"] = .idle   // until its daily audit (its schedule)
        },
        // Antigravity finishes the SFX and the flow hands #46 to Codex
        Step(after: 6) { b, now in
            b.log("46", .agent("agy", text: "三个音效都好了，PR 已开。", work: "工作了 9 分钟 · 加了 3 个文件", note: false))
            b.log("46", .passed(from: "agy", to: "codex", question: "请审核三个结算音效 PR"))
            b.edit("46") { $0.holder = "codex"; $0.from = "agy"; $0.step = "审核 PR"; $0.heldSince = now; $0.next = nil; $0.auto = 2; $0.participants.append("codex") }
            b.states["codex"] = .working
        },
        // Claude Code stops on a permission prompt
        Step(after: 6) { b, now in
            b.prompts.append(TeamPrompt(id: "p1", agent: "claude", thread: "45", text: "想运行 npm install howler", since: now))
        },
        // Codex is happy with #46 and merges it
        Step(after: 7) { b, now in
            b.log("46", .event("codex", "审核通过并合并了 #46"))
            b.edit("46") { $0.merged = true }
            b.doneToday += 1
            b.states["codex"] = .idle   // until its daily audit (its schedule)
        },
    ]
}
