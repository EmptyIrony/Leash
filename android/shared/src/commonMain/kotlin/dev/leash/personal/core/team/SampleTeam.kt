package dev.leash.personal.core.team

import dev.leash.personal.core.Clock
import dev.leash.personal.core.FileRef
import dev.leash.personal.core.platform.randomUuid

/**
 * The sample board the Team view plays until the bridge sends a real one: three agents on a small game,
 * with scripted flows, timed playback steps, and pure sample mutations.
 * Mirrors `ios/Leash/Core/Team/SampleTeam.swift`.
 */
object SampleTeam {
    data class Step(
        val afterSeconds: Double,
        val apply: (TeamBoard, Long) -> TeamBoard,
    )

    /** Sample remote agents: handing one a thread it hasn't worked on asks for its folder once. */
    val remote: Set<String> = setOf("claude")

    fun TeamBoard.editThread(id: String, change: (TeamThread) -> TeamThread): TeamBoard =
        copy(threads = threads.map { if (it.id == id) change(it) else it })

    fun TeamBoard.logEntry(id: String, kind: TeamEntry.Kind, atMs: Long = Clock.now(), key: String? = null): TeamBoard =
        editThread(id) { it.copy(entries = it.entries + TeamEntry(id = key ?: randomUuid().toString(), atMs = atMs, kind = kind)) }

    fun newEntry(kind: TeamEntry.Kind, atMs: Long = Clock.now()) =
        TeamEntry(id = randomUuid().toString(), atMs = atMs, kind = kind)

    fun board(nowMs: Long = Clock.now()): TeamBoard {
        fun ago(minutes: Double): Long = nowMs - (minutes * 60_000.0).toLong()

        var b = TeamBoard(
            members = listOf(
                TeamMember(id = "claude", name = "Claude Code", role = "通常做后端", home = "/home/me/game", isRemote = true),
                TeamMember(id = "agy", name = "Antigravity", role = "通常做设计和 SFX", home = "/Users/me/Projects/game"),
                TeamMember(id = "codex", name = "Codex", role = "通常做 review 和合并", home = "/Users/me/Projects/game"),
            ),
            states = mapOf(
                "claude" to TeamPresence.Working,
                "agy" to TeamPresence.Working,
                "codex" to TeamPresence.Working,
            ),
            threads = listOf(
                TeamThread(
                    id = "44", ref = "#44", title = "结算接口幂等", holder = "claude", usual = "claude",
                    step = "修 review 意见", round = 3, from = "codex", heldSinceMs = ago(12.0),
                    participants = listOf("claude", "codex"), running = true, auto = 2,
                ),
                TeamThread(
                    id = "45", ref = "#45", title = "Boss 技能命中事件", holder = "claude", usual = "claude",
                    step = "实现中", heldSinceMs = ago(25.0), participants = listOf("claude"), running = true,
                ),
                TeamThread(
                    id = "48", ref = "#48", title = "主菜单按钮手感", holder = "claude", usual = "claude",
                    step = "调按钮回弹", heldSinceMs = ago(6.0), ask = "回弹曲线用哪种，和整体动效一致？",
                    participants = listOf("claude"),
                ),
                TeamThread(
                    id = "46", ref = "#46", title = "结算界面音效", holder = "agy", usual = "agy",
                    step = "生成 SFX", from = "claude", heldSinceMs = ago(5.0),
                    participants = listOf("claude", "agy"), running = true, next = TeamNext.HandOver("codex"), auto = 1,
                ),
                TeamThread(
                    id = "39", ref = "#39", title = "Boss 二阶段特效", holder = "agy", usual = "agy",
                    step = "等素材", heldSinceMs = ago(70.0), participants = listOf("agy"),
                ),
                TeamThread(
                    id = "43", ref = "#43", title = "存档迁移 PR", holder = "codex", usual = "codex",
                    step = "审核 PR", from = "claude", heldSinceMs = ago(3.0),
                    participants = listOf("claude", "codex"), running = true,
                ),
                TeamThread(
                    id = "47", title = "每日 review：3 个问题", holder = null, usual = "claude",
                    step = "Codex 每日 review 发现", heldSinceMs = ago(20.0), participants = listOf("codex"),
                ),
            ),
            schedules = listOf(
                TeamSchedule(
                    id = "daily-audit",
                    agent = "codex",
                    title = "每日审计",
                    text = "审计昨天的全部提交，把发现的问题开成 issue。",
                    folder = "/Users/me/Projects/game",
                    hour = 8,
                    minute = 30,
                    days = null,
                    nextMs = TeamSchedule.firstRunMs(8, 30, null, afterMs = nowMs),
                    lastRunMs = ago(60.0 * 3.0),
                ),
            ),
            doneToday = 2,
            updatedAtMs = ago(0.5),
        )

        b = b.logEntry("44", TeamEntry.Kind.Agent("claude", "结算接口加了服务端校验，PR #44 已开。", "工作了 18 分钟 · 改了 4 个文件", false), ago(50.0), "44a")
        b = b.logEntry("44", TeamEntry.Kind.Round(2, "Codex 退回：重复请求会发两次奖励，需要幂等键。"), ago(35.0), "44b")
        b = b.logEntry("44", TeamEntry.Kind.Agent("claude", "加了幂等键，按请求 id 去重。", "工作了 9 分钟 · 改了 2 个文件", false), ago(22.0), "44c")
        b = b.logEntry("44", TeamEntry.Kind.Round(3, "Codex 退回：幂等键没覆盖到超时重试的路径。"), ago(12.0), "44d")
        b = b.logEntry("45", TeamEntry.Kind.You("实现 Boss 技能命中时的服务端事件 boss_skill_hit"), ago(26.0), "45a")
        b = b.logEntry("45", TeamEntry.Kind.Agent("claude", "事件结构定好了，正在接到战斗结算里。", "工作了 20 分钟 · 改了 5 个文件", false), ago(4.0), "45b")
        b = b.logEntry("48", TeamEntry.Kind.You("把主菜单按钮按下去的反馈做得更有弹性一点"), ago(8.0), "48a")
        b = b.logEntry("48", TeamEntry.Kind.Agent("claude", "按钮的点击区域和按下状态改好了。回弹曲线我拿不准：spring 0.4 还是 0.55 更贴合整体风格，最好由做视觉的来定。", "工作了 4 分钟 · 改了 6 个文件", false), ago(2.0), "48b")
        b = b.logEntry("46", TeamEntry.Kind.Agent("claude", "结算界面做完了，需要胜利、失败、金币三个音效，时长写在 issue 里。", null, false), ago(6.0), "46a")
        b = b.logEntry("46", TeamEntry.Kind.Event("claude", "按流程交给 Antigravity 配音效"), ago(5.0), "46b")
        b = b.logEntry("46", TeamEntry.Kind.Agent("agy", "胜利音效好了，正在做金币的连击音。", "工作了 5 分钟", false), ago(1.0), "46c")
        b = b.logEntry("39", TeamEntry.Kind.Agent("agy", "二阶段的粒子贴图还没给，先停在这里。", null, false), ago(70.0), "39a")
        b = b.logEntry("43", TeamEntry.Kind.Event("claude", "开了 PR #43，交给 Codex 审核"), ago(3.0), "43a")
        b = b.logEntry("47", TeamEntry.Kind.Agent("codex", "每日 review：1) 存档写入没加锁；2) 日志里有 token；3) 战斗计时器在后台不暂停。", null, false), ago(20.0), "47a")
        return b
    }

    fun handoffNote(t: TeamThread, from: String, question: String, board: TeamBoard): String {
        val to = board.name(t.holder)
        if (t.id == "48" && from == "claude") {
            return "交接给 $to：\n· 已完成：点击区域放大到 44pt，按下状态和禁用状态\n· 没定的：${question.ifEmpty { "回弹曲线" }}\n· 改动：MainMenuView.swift、MenuButtonStyle.swift 等 6 个文件\n· 当前分支：feat/menu-button-feel"
        }
        return "交接给 $to：\n· 进度：${t.step}\n· 要你看的：${question.ifEmpty { "接着做完" }}\n· 改动和分支都在 ${t.ref ?: "这个线程"} 里"
    }

    fun applySaveSchedule(b: TeamBoard, d: TeamSchedule): TeamBoard {
        val title = d.title.ifEmpty { d.text.lineSequence().firstOrNull()?.take(60).orEmpty() }
        val next = if (d.enabled) TeamSchedule.firstRunMs(d.hour, d.minute, d.days) else null
        val exists = b.schedules.any { it.id == d.id && d.id.isNotEmpty() }
        val updated = if (exists) {
            b.schedules.map { s -> if (s.id == d.id) d.copy(title = title, nextMs = next, lastRunMs = s.lastRunMs) else s }
        } else {
            b.schedules + d.copy(id = randomUuid().toString(), title = title, nextMs = next)
        }
        return b.copy(schedules = updated)
    }

    fun applySend(b: TeamBoard, id: String, text: String, files: List<FileRef>, imageCount: Int, now: Long): TeamBoard {
        val holder = b.threads.firstOrNull { it.id == id }?.holder ?: return b
        return b.editThread(id) { th ->
            th.copy(entries = th.entries + newEntry(TeamEntry.Kind.You(text, files, imageCount), now), error = null)
        }.copy(states = b.states + (holder to TeamPresence.Working), updatedAtMs = now)
    }

    fun applyAnswer(b: TeamBoard, promptId: String, allow: Boolean, isZh: Boolean, now: Long): TeamBoard {
        val p = b.prompts.firstOrNull { it.id == promptId } ?: return b
        val msg = if (allow) {
            if (isZh) "你已允许：${p.text}" else "You allowed: ${p.text}"
        } else {
            if (isZh) "你已拒绝：${p.text}" else "You denied: ${p.text}"
        }
        var next = b.copy(prompts = b.prompts.filterNot { it.id == promptId })
        if (p.thread != null) {
            next = next.editThread(p.thread) { it.copy(entries = it.entries + newEntry(TeamEntry.Kind.Event(null, msg), now)) }
        }
        return next.copy(states = next.states + (p.agent to if (allow) TeamPresence.Working else TeamPresence.Idle), updatedAtMs = now)
    }

    val steps: List<Step> = listOf(
        Step(4.0) { b, now ->
            b.editThread("43") {
                it.copy(holder = "claude", from = "codex", round = 2, step = "修 review 意见", heldSinceMs = now)
            }.logEntry("43", TeamEntry.Kind.Round(2, "Codex 退回：迁移脚本没处理旧版本的空存档。"), atMs = now)
                .copy(states = b.states + ("codex" to TeamPresence.Idle))
        },
        Step(6.0) { b, now ->
            b.logEntry("46", TeamEntry.Kind.Agent("agy", "三个音效都好了，PR 已开。", "工作了 9 分钟 · 加了 3 个文件", false), atMs = now)
                .logEntry("46", TeamEntry.Kind.Passed("agy", "codex", "请审核三个结算音效 PR"), atMs = now)
                .editThread("46") {
                    it.copy(
                        holder = "codex", from = "agy", step = "审核 PR", heldSinceMs = now,
                        next = null, auto = 2, participants = if ("codex" in it.participants) it.participants else it.participants + "codex",
                    )
                }
                .copy(states = b.states + ("codex" to TeamPresence.Working))
        },
        Step(6.0) { b, now ->
            b.copy(prompts = b.prompts + TeamPrompt(id = "p1", agent = "claude", thread = "45", text = "想运行 npm install howler", sinceMs = now))
        },
        Step(7.0) { b, now ->
            b.logEntry("46", TeamEntry.Kind.Event("codex", "审核通过并合并了 #46"), atMs = now)
                .editThread("46") { it.copy(merged = true) }
                .copy(doneToday = b.doneToday + 1, states = b.states + ("codex" to TeamPresence.Idle))
        },
    )
}
