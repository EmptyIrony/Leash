package dev.leash.personal.ui.team

import android.text.format.DateUtils
import dev.leash.personal.core.Clock
import dev.leash.personal.core.team.TeamPresence
import dev.leash.personal.core.team.TeamRepeat
import dev.leash.personal.core.team.TeamSchedule
import dev.leash.personal.core.team.formatShortTime
import java.text.DateFormatSymbols
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Bilingual EN / zh-CN copy and formatters for the Team feature (keeps zero merge conflicts with strings.xml). */
internal object TeamStrings {
    val isZh: Boolean get() = Locale.getDefault().language == "zh"
    fun t(en: String, zh: String): String = if (isZh) zh else en

    // Top-level & segments
    val chats get() = t("Chats", "对话")
    val team get() = t("Team", "团队")
    val board get() = t("Board", "看板")
    val schedules get() = t("Schedules", "定时任务")
    val done get() = t("Done", "已完成")
    val sample get() = t("Sample", "示例")
    val more get() = t("More", "更多")
    val back get() = t("Back", "返回")
    val cancel get() = t("Cancel", "取消")
    val save get() = t("Save", "保存")
    val clear get() = t("Clear", "清除")
    val dismiss get() = t("Dismiss", "关闭")
    val searchThreads get() = t("Search threads", "搜索线程")
    val search get() = t("Search", "搜索")
    val closeSearch get() = t("Close search", "关闭搜索")
    val showAll get() = t("Show All", "显示全部")
    val undo get() = t("Undo", "撤销")
    val optional get() = t("Optional", "可选")

    // Summaries & connecting
    fun runningCount(n: Int) = t("$n running", "$n 个运行中")
    fun threadsCount(n: Int) = t("$n threads", "$n 个线程")
    fun scheduledCount(n: Int) = t("$n scheduled", "$n 个定时任务")
    fun doneToday(n: Int) = t("Done today: $n", "今日完成：$n")
    val connecting get() = t("Connecting…", "正在连接…")
    val connectingDesc get() = t("The Team board appears once the bridge is connected.", "桥接连接后将显示团队看板。")

    // Presence
    val working get() = t("Working", "工作中")
    val idle get() = t("Idle", "空闲")
    val waiting get() = t("Waiting", "等待中")
    val offline get() = t("Offline", "离线")
    val paused get() = t("Paused", "已暂停")
    fun nextAt(atMs: Long) = t("Next ${formatShortTime(atMs)}", "下次 ${formatShortTime(atMs)}")

    fun presenceWord(p: TeamPresence): String = when (p) {
        TeamPresence.Working -> working
        TeamPresence.Idle, is TeamPresence.NextRun -> idle
        TeamPresence.WaitingForYou -> waiting
        TeamPresence.Offline -> offline
    }

    // Menu & settings
    val autoHandOvers get() = t("Automatic Hand-Overs", "自动交接上限")
    val askEveryTime get() = t("Ask Every Time", "每次询问")
    fun upToInARow(n: Int) = t("Up to $n in a Row", "连续最多 $n 次")
    val standingInstructions get() = t("Standing Instructions", "常驻指令")
    val standingInstructionsEllipsis get() = t("Standing Instructions…", "常驻指令…")
    val newSchedule get() = t("New Schedule", "新建定时任务")
    val newScheduleEllipsis get() = t("New Schedule…", "新建定时任务…")
    val newThread get() = t("New Thread", "新建线程")
    val replaySample get() = t("Replay Sample", "重播示例")
    fun newThreadWith(name: String) = t("New Thread with $name…", "用 $name 新建线程…")
    fun newScheduleFor(name: String) = t("New Schedule for $name…", "为 $name 新建定时任务…")
    val editRoleEllipsis get() = t("Edit Role…", "编辑职责…")
    val editRole get() = t("Edit Role", "编辑职责")

    // Headers & empty states
    val needsYou get() = t("Needs You", "需要你处理")
    val activeThreads get() = t("Active Threads", "进行中的线程")
    fun threadsWith(name: String) = t("Threads with $name", "与 $name 相关的线程")
    val noActiveThreads get() = t("No Active Threads", "暂无进行中的线程")
    fun holdsNoOpenThread(name: String) = t("$name holds no open thread.", "$name 当前没有进行中的线程。")
    val startThreadHint get() = t("Start a thread to pass work between your agents.", "创建一个线程，在多个智能体之间协作交接。")
    val nothingDoneYet get() = t("Nothing Done Yet Today", "今日尚无完成项")
    val doneEmptyDesc get() = t("Threads marked done today show here, so one marked by mistake can be reopened.", "今日标记完成的线程会显示在这里，误标时可以重新打开。")
    fun noSearchResults(q: String) = t("No results for “$q”", "未找到与“$q”相关的结果")

    // Thread cards & actions
    val looping get() = t("Looping", "往返较多")
    val stalled get() = t("Stalled", "已停滞")
    val stop get() = t("Stop", "停止")
    val handOver get() = t("Hand Over", "交接")
    val handOverEllipsis get() = t("Hand Over…", "交接…")
    val stopHandOver get() = t("Stop Hand-Over", "停止交接")
    fun handBackTo(name: String) = t("Hand Back to $name", "交还给 $name")
    fun returnTo(name: String) = t("Return to $name", "退回给 $name")
    val continueInNewConv get() = t("Continue in New Conversation", "在新对话中继续")
    val openThread get() = t("Open Thread", "打开线程")
    fun openLiveChat(name: String) = t("Open $name’s Live Chat", "打开 $name 的实时对话")
    val openStandaloneChat get() = t("Open Standalone Chat", "打开独立对话")
    val viewLiveHere get() = t("View Live Session Here", "在此查看实时会话")
    val earlierConversations get() = t("Earlier Conversations", "早期对话")
    fun earlierConvItem(name: String, num: Int) = t("$name · Earlier Conversation $num", "$name · 早期对话 $num")
    fun openEarlierConv(num: Int) = t("Open Earlier Conversation $num", "打开早期对话 $num")
    val markAsDone get() = t("Mark as Done", "标记为完成")
    val markAsDoneAnyway get() = t("Mark as Done Anyway", "仍然标记为完成")
    val reopen get() = t("Reopen", "重新打开")
    fun stillWorkingTitle(name: String) = t("$name is still working on it", "$name 仍在处理中")
    val stillWorkingMessage get() = t("Its conversation keeps going; the thread only leaves the board. You can reopen it from Done.", "它的对话会继续运行，线程仅移出看板，你随时可以从「已完成」中重新打开。")
    fun markedDoneToast(title: String) = t("Marked “$title” as done", "已将“$title”标记为完成")
    fun writingNoteCard(name: String) = t("Writing handoff note ($name)…", "正在撰写交接说明（$name）…")
    fun writingNoteLine(name: String) = t("$name is writing the handoff note…", "$name 正在撰写交接说明…")
    val writingNoteChip get() = t("Writing note…", "撰写中…")
    fun awaitsApproval(name: String) = t("Hand-over to $name awaits approval", "交接给 $name 等待你批准")
    fun handsWhenTurnEnds(name: String) = t("Hands to $name when this turn ends", "本轮结束后将自动交给 $name")
    val finishesWhenTurnEnds get() = t("Finishes when this turn ends", "本轮结束后将自动完成")
    val waitingForYou get() = t("Waiting for you", "等待你的回复")
    val workingEllipsis get() = t("Working…", "工作中…")
    fun held(text: String) = t("held $text", "已持有 $text")
    fun waitingFor(text: String) = t("Waiting $text", "已等待 $text")

    // Attention cards
    val allow get() = t("Allow", "允许")
    val deny get() = t("Deny", "拒绝")
    val open get() = t("Open", "打开")
    val keep get() = t("Keep", "保留")
    val approve get() = t("Approve", "批准")
    val inspect get() = t("Inspect", "查看")
    val assign get() = t("Assign", "分配")
    fun giveTo(name: String) = t("Give to $name", "交给 $name")
    val handoffNote get() = t("Handoff Note", "交接说明")
    val handoffNoteBadge get() = t("Handoff note", "交接说明")
    fun handToInstead(name: String) = t("Hand to $name Instead", "改交给 $name")
    fun reasonLimit(limit: Int) = if (limit == 0) t("You approve every automatic hand-over", "你设置了每次自动交接均需批准")
        else t("$limit automatic hand-overs in a row", "已连续自动交接 $limit 次")
    fun reasonOffline(name: String) = t("$name is not running", "$name 当前未运行")
    fun reasonFolder(name: String) = t("First hand-over to $name’s computer: Approve asks for the folder there once", "首次交接到 $name 所在电脑：批准时会询问一次项目目录")
    fun stoppedAndWaits(name: String) = t("$name stopped and waits for you", "$name 已停下并等待你处理")
    val unassigned get() = t("Unassigned", "未分配")
    fun unassignedSuggested(name: String) = t("Unassigned · suggested $name", "未分配 · 建议 $name")

    // Chat integration & settings
    val openInTeam get() = t("Open in Team", "在团队中打开")
    val handOverToTeam get() = t("Hand Over to Team…", "交接到团队…")
    val showActiveThreadChats get() = t("Show Active Thread Chats", "在对话列表中显示进行中的线程")
    val sampleTeamBoard get() = t("Sample Team Board", "示例团队看板")
    val teamSettingsFooter get() = t(
        "Active Team thread conversations live in the Team tab. Turn this on to also list them in Chats. The sample board tries the Team tab with scripted agents, without running real tasks.",
        "进行中的团队线程对话位于「团队」标签页。开启此项可同时在「对话」中显示它们。示例看板可让你用预设脚本体验团队功能，不会运行真实任务。",
    )

    // Thread view & timeline
    val markedAsDone get() = t("Marked as done", "已标记为完成")
    fun isWorking(name: String) = t("$name is working…", "$name 正在工作…")
    fun heldBy(name: String) = t("Held by $name", "当前由 $name 负责")
    val live get() = t("Live", "实时")
    val timeline get() = t("Timeline", "时间线")
    val threadNotFound get() = t("Thread Not Found", "未找到该线程")
    val threadNotFoundDesc get() = t("It may have been marked done on another device.", "该线程可能已在其他设备上标记为完成。")
    val nothingHereYet get() = t("Nothing Here Yet", "暂无记录")
    val nothingHereDesc get() = t("Messages, hand-overs and the agents’ answers show here.", "消息、交接记录和智能体的回复会显示在这里。")
    fun imageCount(n: Int) = if (n == 1) t("1 image", "1 张图片") else t("$n images", "$n 张图片")
    val assigned get() = t("Assigned", "已分配")
    val handedOver get() = t("Handed Over", "已交接")
    val freshContext get() = t("Fresh Context", "全新上下文")
    val autoRelay get() = t("Auto Relay", "自动接力")
    val newConversation get() = t("New Conversation", "新对话")
    fun roundBadge(n: Int) = t("↻ Round $n", "↻ 第 $n 轮")

    // Dock & composer
    val add get() = t("Add", "添加")
    val photoLibrary get() = t("Photo Library", "照片图库")
    val chooseFiles get() = t("Choose Files", "选择文件")
    val handOverTo get() = t("Hand Over To", "交接给")
    val cancelHandOver get() = t("Cancel the hand-over", "取消交接")
    fun messagePlaceholder(name: String) = t("Message $name", "给 $name 发消息")
    fun instructionPlaceholder(name: String) = t("Instruction for $name (optional)", "给 $name 的指令（可选）")
    fun handOverExplain(holder: String, target: String) = t(
        "$holder writes a handoff note first, pauses its conversation, and passes the baton to $target.",
        "$holder 会先写交接说明并暂停其对话，再把接力棒交给 $target。",
    )
    fun assignExplain(target: String) = t("Assigns this thread directly to $target.", "直接将此线程分配给 $target。")
    fun folderOnComputer(name: String) = t("Folder on $name’s computer", "$name 电脑上的目录")
    fun remoteFolderHint(name: String) = t(
        "$name works on another computer. Name the project folder there once; Leash remembers it.",
        "$name 运行在另一台电脑上。只需填写一次对方电脑上的项目目录，Leash 会记住它。",
    )
    val browse get() = t("Browse…", "浏览…")
    val useThisFolder get() = t("Use This Folder", "使用此目录")
    val recentFolders get() = t("Recent Folders", "最近使用的目录")
    val folder get() = t("Folder", "目录")
    val usual get() = t("usual", "常用")
    val send get() = t("Send", "发送")

    // Sheets
    val startFromNew get() = t("New", "新建")
    fun startFromExisting(n: Int) = t("Existing ($n)", "已有对话 ($n)")
    val agent get() = t("Agent", "智能体")
    fun agentOffline(name: String) = t("$name is offline", "$name 当前离线")
    val message get() = t("Message", "消息")
    val whatShouldItWorkOn get() = t("What should it work on?", "需要它做什么？")
    val conversation get() = t("Conversation", "对话")
    val noStandaloneConvs get() = t("No Standalone Conversations", "暂无独立对话")
    fun noStandaloneConvsDesc(name: String) = t("$name has no conversation outside a thread.", "$name 没有未加入线程的对话。")
    val title get() = t("Title", "标题")
    val start get() = t("Start", "开始")
    val addAction get() = t("Add", "添加")
    val continueAction get() = t("Continue", "继续")
    val giveToHeader get() = t("Give To", "分配给")
    val handToHeader get() = t("Hand To", "交接给")
    val instruction get() = t("Instruction", "指令")
    fun whatShouldWorkOn(name: String) = t("What should $name work on?", "$name 需要做什么？")
    val assignThread get() = t("Assign Thread", "分配线程")
    fun handTitleOver(title: String) = t("Hand “$title” Over", "交接“$title”")
    fun restartExplain(to: String) = t(
        "$to writes a handoff note first, then a new conversation of it carries on from the note. The old conversation stays as it is.",
        "$to 会先写交接说明，随后在全新的对话中接着做，旧对话会原样保留。",
    )
    fun escalateExplain(from: String, to: String) = t(
        "Creates a Team thread from this conversation. $from writes a handoff note first, then $to picks up from it.",
        "将此对话转为团队线程。$from 先写交接说明，再由 $to 接手。",
    )
    fun handOverShortExplain(from: String) = t(
        "$from writes a handoff note first. Its conversation pauses; nothing is lost.",
        "$from 会先写交接说明并暂停对话，不会丢失任何上下文。",
    )
    val standingPlaceholder get() = t("None", "无")
    fun keepUnderLimit(n: Int) = t("Keep it under $n characters.", "请控制在 $n 个字符以内。")
    val standingFooter get() = t(
        "Sent as your words when a thread starts with an agent and with every hand-over to it. Use it for what you allow once and for all, such as “You may merge pull requests you approved.”",
        "每次与该智能体开始线程或交接给它时，都会以你的口吻附上。适合填写全局授权，例如「你可以直接合并自己审核通过的 PR」。",
    )
    val rolePlaceholder get() = t("e.g. Backend, Review, UI & SFX", "例如：后端、代码审核、UI 与音效")
    val roleFooter get() = t("A suggestion shown under its name, never a rule.", "仅作为显示在名字下方的提示，并非强制规则。")

    // Schedules
    val noSchedulesYet get() = t("No Schedules Yet", "暂无定时任务")
    val noSchedulesDesc get() = t("A schedule starts a thread with an agent at a time of day, such as a review every morning.", "定时任务会在每天指定时间自动启动智能体线程，例如每天早上的代码审查。")
    val noScheduledRuns get() = t("No scheduled runs", "无定时任务")
    val runNow get() = t("Run Now", "立即运行")
    val openLastThread get() = t("Open Last Thread", "打开上次线程")
    val pause get() = t("Pause", "暂停")
    val resume get() = t("Resume", "恢复")
    val edit get() = t("Edit", "编辑")
    val delete get() = t("Delete", "删除")
    val deleteSchedule get() = t("Delete Schedule", "删除定时任务")
    val deleteScheduleEllipsis get() = t("Delete Schedule…", "删除定时任务…")
    fun deleteConfirmTitle(title: String) = t("Delete “$title”?", "删除“$title”？")
    val deleteConfirmMsg get() = t("Threads it started stay on the board.", "它已创建的线程仍会保留在看板上。")
    val editSchedule get() = t("Edit Schedule", "编辑定时任务")
    val time get() = t("Time", "时间")
    val repeat get() = t("Repeat", "重复")
    val enabled get() = t("Enabled", "已启用")
    val whatEachTime get() = t("What should it do each time?", "每次运行时需要做什么？")
    val nextRun get() = t("Next Run", "下次运行")
    val lastRun get() = t("Last Run", "上次运行")
    val everyDay get() = t("Every day", "每天")
    val weekdays get() = t("Weekdays", "工作日")
    val weekends get() = t("Weekends", "周末")
    fun nextRelative(ms: Long) = t("Next ${relativeTime(ms)}", "下次 ${relativeTime(ms)}")
    fun lastRelative(ms: Long) = t("Last ${relativeTime(ms)}", "上次 ${relativeTime(ms)}")

    fun repeatText(r: TeamRepeat): String = when (r) {
        TeamRepeat.EveryDay -> everyDay
        TeamRepeat.Weekdays -> weekdays
        TeamRepeat.Weekends -> weekends
        is TeamRepeat.Custom -> {
            val names = DateFormatSymbols.getInstance(Locale.getDefault()).shortWeekdays // 1..7 (Sun..Sat)
            r.daysList.mapNotNull { idx -> names.getOrNull(idx + 1)?.takeIf { it.isNotEmpty() } }.joinToString(", ")
        }
    }

    fun whenText(s: TeamSchedule): String = "${repeatText(s.repeatRule)} ${s.timeText()}"

    fun relativeTime(atMs: Long): String =
        DateUtils.getRelativeTimeSpanString(atMs, Clock.now(), DateUtils.MINUTE_IN_MILLIS, DateUtils.FORMAT_ABBREV_RELATIVE).toString()

    fun weekdayTime(atMs: Long): String {
        val dt = Instant.ofEpochMilli(atMs).atZone(ZoneId.systemDefault())
        val fmt = DateTimeFormatter.ofPattern(if (isZh) "EEE HH:mm" else "EEE h:mm a", Locale.getDefault())
        return dt.format(fmt)
    }

    fun elapsedTimer(startedMs: Long, nowMs: Long = Clock.now()): String {
        val secs = ((nowMs - startedMs) / 1000L).coerceAtLeast(0L)
        val h = secs / 3600L
        val m = (secs % 3600L) / 60L
        val s = secs % 60L
        return if (h > 0) String.format(Locale.US, "%d:%02d:%02d", h, m, s)
        else String.format(Locale.US, "%d:%02d", m, s)
    }
}
