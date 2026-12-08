import Foundation

// The sample board the Team view plays until the bridge sends a real one: three agents and you on a small game,
// with a few minutes of work scripted on top. Its words are data (they would come from the extension), so they are
// not localized.

extension TeamBoard {
    mutating func edit(_ id: String, _ change: (inout TeamItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
        items[i].updatedAt = Date()
    }

    mutating func add(_ style: TeamEvent.Style, _ actor: String?, to: String? = nil, item: String?, _ text: String,
                      at: Date = Date(), asksYou: Bool = false, id: String? = nil) {
        events.append(TeamEvent(id: id ?? UUID().uuidString, at: at, style: style, actor: actor, to: to, item: item, text: text, asksYou: asksYou))
    }
}

@MainActor
enum SampleTeam {
    struct Step {
        /// Seconds after the step before.
        let after: Double
        let apply: (inout TeamBoard, Date) -> Void
    }

    static func board(now: Date) -> TeamBoard {
        let ago = { (minutes: Double) in now.addingTimeInterval(-minutes * 60) }
        var b = TeamBoard()
        b.members = [
            TeamMember(id: "claude", name: "Claude Code", role: "后端"),
            TeamMember(id: "agy", name: "Antigravity", role: "设计"),
            TeamMember(id: TeamMember.you, name: String(localized: "You"), role: String(localized: "Lead")),
            TeamMember(id: "codex", name: "Codex", role: "Review"),
        ]
        b.items = [
            TeamItem(id: "44", ref: "#44", kind: .pull, title: "Boss 战结算接口", stage: "Review · 要求修改", owner: "claude",
                     waitingOn: "claude", updatedAt: ago(2)),
            TeamItem(id: "40", ref: "#40", kind: .pull, title: "存档迁移", stage: "Review · 已批准", owner: "claude",
                     waitingOn: TeamMember.you, heldUp: "codex", waitLabel: "批准 merge", waitingSince: ago(4), updatedAt: ago(4)),
            TeamItem(id: "45", ref: "#45", kind: .issue, title: "Boss 技能命中事件", stage: "Issue · 交接中", owner: "claude",
                     waitingOn: "claude", heldUp: "agy", waitLabel: "交接", waitingSince: ago(12), updatedAt: ago(12)),
            TeamItem(id: "41", ref: "#41", kind: .pull, title: "主菜单音效", stage: "PR · 待 review", owner: "agy",
                     waitingOn: "codex", heldUp: "agy", waitLabel: "Review", waitingSince: ago(25), updatedAt: ago(25)),
            TeamItem(id: "38", ref: "#38", kind: .issue, title: "粒子性能优化", stage: "Issue · 待办", owner: "agy",
                     waitingOn: "agy", updatedAt: ago(64)),
            TeamItem(id: "39", ref: "#39", kind: .issue, title: "Boss 二阶段特效", stage: "Issue · 待办", owner: "agy",
                     waitingOn: "agy", updatedAt: ago(80)),
            TeamItem(id: "36", ref: "#36", kind: .pull, title: "登录崩溃", stage: "已合并", state: .merged, owner: "claude",
                     updatedAt: ago(60 * 20)),
        ]
        b.activity = [
            "claude": .working(ref: "#44", subagents: 1),
            "agy": .idle(queued: 2),
            TeamMember.you: .needsYou(count: 1),
            "codex": .waitingForYou(ref: "#40"),
        ]
        b.add(.status, "claude", item: "44", "开了 PR #44", at: ago(48), id: "s1")
        b.add(.message, "codex", to: "claude", item: "44", "结算时没校验 Boss 是否已经死亡，重复请求会发两次奖励。加一个幂等键再提交。", at: ago(30), id: "s2")
        b.add(.status, "agy", item: "41", "开了 PR #41", at: ago(25), id: "s3")
        b.add(.message, "agy", to: "claude", item: "45", "技能特效做完了。技能命中时需要后端发 boss_skill_hit 事件，字段写在 issue 里。", at: ago(12), id: "s4")
        b.add(.status, "codex", item: "40", "批准了", at: ago(6), id: "s5")
        b.add(.message, "codex", to: TeamMember.you, item: "40", "#40 检查都过了，可以 squash merge。", at: ago(4), asksYou: true, id: "s6")
        b.add(.status, "claude", item: "44", "开始改 review 意见", at: ago(2), id: "s7")
        b.updatedAt = ago(1)
        return b
    }

    static let steps: [Step] = [
        Step(after: 5) { b, now in
            b.add(.status, "claude", item: "45", "认领了")
            b.edit("45") { $0.stage = "Issue · 进行中"; $0.heldUp = nil; $0.waitingSince = nil }
        },
        Step(after: 6) { b, now in
            b.add(.status, "claude", item: "44", "推送了修改")
            b.edit("44") { $0.stage = "Review · 待复查"; $0.waitingOn = "codex"; $0.heldUp = "claude"; $0.waitLabel = "复查"; $0.waitingSince = now }
            b.activity["claude"] = .working(ref: "#45", subagents: 0)
        },
        Step(after: 6) { b, now in
            b.add(.message, "codex", to: "agy", item: "41", "音量曲线没问题，但 menu_open.wav 开头有爆音，换个采样率重新导出。")
            b.edit("41") { $0.stage = "Review · 要求修改"; $0.waitingOn = "agy"; $0.heldUp = nil; $0.waitingSince = nil }
            b.activity["agy"] = .working(ref: "#41", subagents: 0)
        },
        Step(after: 7) { b, now in
            b.add(.message, "codex", to: TeamMember.you, item: "44", "#44 幂等键加上了，测试也覆盖到了，可以 merge。", asksYou: true)
            b.edit("44") { $0.stage = "Review · 已批准"; $0.waitingOn = TeamMember.you; $0.heldUp = "codex"; $0.waitLabel = "批准 merge"; $0.waitingSince = now }
            if case .needsYou(let n) = b.activity(of: TeamMember.you) { b.activity[TeamMember.you] = .needsYou(count: n + 1) }
            b.activity["codex"] = .waitingForYou(ref: "#44")
        },
        Step(after: 6) { b, now in
            b.add(.status, "agy", item: "41", "推送了修改")
            b.edit("41") { $0.stage = "Review · 待复查"; $0.waitingOn = "codex"; $0.heldUp = "agy"; $0.waitLabel = "复查"; $0.waitingSince = now }
            b.activity["agy"] = .idle(queued: 2)
        },
        Step(after: 8) { b, now in
            b.add(.message, "claude", to: "agy", item: "45", "boss_skill_hit 已经接上了，客户端直接订阅就行，帮我确认一下特效时机。")
            b.edit("45") { $0.stage = "Issue · 待确认"; $0.waitingOn = "agy"; $0.heldUp = "claude"; $0.waitLabel = "确认"; $0.waitingSince = now }
            b.activity["claude"] = .idle(queued: 0)
            b.activity["agy"] = .idle(queued: 3)
        },
    ]
}
