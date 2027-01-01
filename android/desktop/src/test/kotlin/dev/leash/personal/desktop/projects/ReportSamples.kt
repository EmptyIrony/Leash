package dev.leash.personal.desktop.projects

import dev.leash.personal.core.protocol.ProjectCounts
import dev.leash.personal.core.protocol.ProjectLane
import dev.leash.personal.core.protocol.ProjectMetric
import dev.leash.personal.core.protocol.ProjectOutput
import dev.leash.personal.core.protocol.ProjectOutputKind
import dev.leash.personal.core.protocol.ProjectReport
import dev.leash.personal.core.protocol.ProjectReportHead
import dev.leash.personal.core.protocol.ProjectSpan
import dev.leash.personal.core.protocol.ProjectStats
import dev.leash.personal.core.protocol.ProjectTaskStatus
import dev.leash.personal.core.protocol.ProjectTone

/** Invented reports: a full one like those a coordinator writes, and the sparse and the crowded ends. */
internal object ReportSamples {
    private const val MINUTE = 60_000L

    /** Written at this time, on a quarter of an hour. */
    val at: Long = System.currentTimeMillis().let { it - it % (15 * MINUTE) } - 15 * MINUTE

    private fun lane(id: String, title: String, agent: String, vararg minutes: Pair<Double, Double?>, status: ProjectTaskStatus = ProjectTaskStatus.Done) =
        ProjectLane(id, title, agent, status, minutes.map { (from, to) -> ProjectSpan(at - 42 * MINUTE + (from * MINUTE).toLong(), to?.let { at - 42 * MINUTE + (it * MINUTE).toLong() }) })

    private val lanes = listOf(
        lane("a1", "把解析器改成流式读取", "claude", 0.0 to 6.5, 8.0 to 11.2),
        lane("a2", "表格与公式的排版", "codex", 0.5 to 9.0),
        lane("a3", "导出 PDF 时字体缺失", "agy", 1.0 to 3.4, 12.0 to 14.1),
        lane("a4", "大文件打开慢的原因", "claude", 7.0 to 13.0),
        lane("a5", "Search index that survives a restart", "codex", 9.5 to 15.0),
        lane("a6", "目录同步与滚动位置", "agy", 14.5 to 17.0),
        lane("a7", "快捷键设置页", "claude", 15.5 to 19.8),
        lane("a8", "图片缓存改用磁盘", "codex", 16.0 to 21.0),
        lane("a9", "深色主题的对比度", "agy", 20.0 to 22.5),
        lane("a10", "自动保存与冲突提示", "claude", 22.0 to 27.5),
        lane("a11", "把旧设置迁移到新格式，并在第一次启动时说明改了什么", "codex", 24.0 to 29.0),
        lane("a12", "安装包签名", "agy", 30.0 to 31.5),
        lane("a13", "整体验收与发布说明", "claude", 31.0 to 41.0),
    )

    private fun output(id: String, kind: ProjectOutputKind, label: String, target: String = label, adds: Long? = null, dels: Long? = null, passed: Boolean? = null) =
        ProjectOutput(id, kind, label, target, at - 3 * MINUTE, adds, dels, passed)

    private val outputs = listOf(
        output("o2", ProjectOutputKind.File, "Parser.kt", "src/parser/Parser.kt", 214, 96),
        output("o3", ProjectOutputKind.File, "SearchIndex.kt", "src/search/SearchIndex.kt", 180, 12),
        output("o4", ProjectOutputKind.File, "Settings.kt", "src/settings/Settings.kt", 64, 31),
        output("o5", ProjectOutputKind.Commit, "Read the file as a stream", "4f1c2ab90d1e"),
        output("o6", ProjectOutputKind.Commit, "Keep the search index on disk", "b72e01c44a90"),
        output("o7", ProjectOutputKind.Branch, "release/2.4"),
        output("o8", ProjectOutputKind.Check, "单元测试", "./gradlew test", passed = true),
        output("o9", ProjectOutputKind.Check, "界面截图对比", "./gradlew screens", passed = false),
        output("o10", ProjectOutputKind.Doc, "发布说明", "docs/release-2.4.md"),
        output("o11", ProjectOutputKind.Link, "Release 2.4", "https://example.com/releases/2.4"),
    )

    private fun stats(lanes: List<ProjectLane>) = ProjectStats(
        turns = 37, tools = 412, activeMs = lanes.sumOf { l -> l.spans.sumOf { (it.end ?: at) - it.start } }, files = 46, adds = 2184, dels = 793, commits = 12, checksPassed = 18, checksFailed = 1,
    )

    val full = ProjectReport(
        head = ProjectReportHead(
            "r1", at, "2.4 可以发布：打开大文件快了四倍，十三个任务全部完成",
            "解析器改为流式读取，搜索索引写入磁盘，重启后不用重建。导出 PDF 不再丢字体，深色主题的对比度全部达标。" +
                "界面截图对比里还有一张图不一致，原因是新的快捷键页，已经确认是预期的变化。",
        ),
        body = "## 做了什么\n\n- **解析器**改为流式读取，入口在 `src/parser/Parser.kt:42`。\n- 搜索索引现在写入磁盘，重启后直接可用。\n- 旧设置会自动迁移，第一次启动时说明改了什么。\n\n" +
            "## 还要留意\n\n| 项目 | 现状 | 下一步 |\n| --- | --- | --- |\n| 截图对比 | 1 张不一致 | 更新基准图 |\n| 安装包 | 已签名 | 上传 |\n\n" +
            "> 发布说明写好了，等你看过再发。\n",
        metrics = listOf(
            ProjectMetric("打开 500 MB 文件", "1.8 秒", ProjectTone.Good),
            ProjectMetric("单元测试", "1,284 / 1,284", ProjectTone.Good),
            ProjectMetric("内存峰值", "212 MB", ProjectTone.Neutral),
            ProjectMetric("截图对比", "1 张不一致", ProjectTone.Attention),
            ProjectMetric("安装包大小，含全部语言与离线词典，压缩后", "86.4 MB → 91.7 MB（+6.1%）", ProjectTone.Bad),
            ProjectMetric("合并的 branch", "12", ProjectTone.Good),
        ),
        counts = ProjectCounts(working = 0, waiting = 0, review = 0, done = 13), stats = stats(lanes), lanes = lanes, outputs = outputs,
    )

    /** Every status, a turn under way, and a task that never ran. */
    val mixed = full.copy(
        head = full.head.copy(id = "r2", title = "Halfway: seven tasks done, two wait on you", headline = "The index is in. Signing needs your certificate."),
        counts = ProjectCounts(working = 2, waiting = 1, review = 3, done = 7),
        metrics = full.metrics.take(4),
        lanes = lanes.take(6).mapIndexed { i, l ->
            when (i) {
                1 -> l.copy(status = ProjectTaskStatus.ReadyForReview)
                3 -> l.copy(status = ProjectTaskStatus.Working, spans = l.spans + ProjectSpan(at - 9 * MINUTE))
                4 -> l.copy(status = ProjectTaskStatus.WaitingOnYou)
                5 -> l.copy(spans = emptyList())
                else -> l
            }
        },
    )

    /** Only words: no metrics, no lanes, no outputs, nothing counted. */
    val plain = full.copy(
        head = full.head.copy(id = "r3", title = "A note", headline = ""), metrics = emptyList(), lanes = emptyList(), outputs = emptyList(),
        counts = ProjectCounts(0, 0, 0, 0), stats = ProjectStats(0, 0, 0, 0, 0, 0, 0, 0, 0), body = "Nothing ran yet. The plan is in the notes.",
    )

    val one = full.copy(
        head = full.head.copy(id = "r4", title = "One task", headline = "The parser reads as a stream."), lanes = lanes.take(1), metrics = full.metrics.take(1),
        outputs = outputs.take(1), counts = ProjectCounts(0, 0, 0, 1), stats = ProjectStats(1, 9, 9 * MINUTE, 1, 214, 0, 1, 1, 0),
    )

    /** Eighty tasks over four days. */
    val many = full.copy(
        head = full.head.copy(id = "r5", title = "Four days, eighty tasks"),
        counts = ProjectCounts(working = 3, waiting = 1, review = 12, done = 1064),
        lanes = (0 until 80).map { i ->
            val from = at - 4 * 24 * 60 * MINUTE + i * 70 * MINUTE
            ProjectLane("m$i", "Task number ${i + 1} of a long list", listOf("claude", "codex", "agy")[i % 3], if (i % 7 == 6) ProjectTaskStatus.ReadyForReview else ProjectTaskStatus.Done, listOf(ProjectSpan(from, from + (40 + i % 5 * 60) * MINUTE)))
        },
        outputs = (0 until 40).map { i -> output("x$i", reportKinds[i % reportKinds.size], "Output number $i", "path/to/a/place/that/is/rather/deep/output-$i.kt", i * 3L, i.toLong(), i % 4 != 0) },
    )

    private val reportKinds get() = ProjectOutputKind.entries

    val all = listOf(full, mixed, plain, one, many)
}
