package dev.leash.personal.desktop.chat

import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.MessageItem
import dev.leash.personal.core.Settings
import dev.leash.personal.desktop.desktopModel
import dev.leash.personal.desktop.ui.DesktopTheme
import dev.leash.personal.ui.components.LocalAppModel
import dev.leash.personal.ui.components.LocalChatVersion
import dev.leash.personal.ui.components.LocalTranscript
import dev.leash.personal.ui.components.Transcript
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LocalLeashType
import dev.leash.personal.ui.design.LocalReduceMotion
import java.io.File
import kotlin.math.abs
import kotlin.random.Random
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.swing.Swing
import kotlinx.coroutines.yield
import org.jetbrains.skia.Bitmap
import org.jetbrains.skia.EncodedImageFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * An answer with a table streams into the transcript frame by frame. What a person sees has to stay calm: the message only
 * grows, rows are added at the bottom, columns and rows already shown stay where they are. Everything is read off the
 * rendered picture, so the pacer, the parser, the table and the list are all part of it. The numbers of every frame and
 * pictures of some moments go to build/table-stream.
 */
@OptIn(ExperimentalComposeUiApi::class)
class DesktopTableStreamTest {

    /** The table as drawn in one frame; y is measured from the message's top. */
    private class Drawn(val top: Int, val headerInk: List<IntRange>, val rowTops: List<Int>)

    /** [turned]: how often the list had been scrolled by hand. */
    private class Frame(val shown: Int, val height: Int, val offset: Int, val table: Drawn?, val atEnd: Boolean, val turned: Int = 0)

    private class Report(val name: String, val frames: List<Frame>) {
        val shrinks = frames.zipWithNext().filter { (a, b) -> b.height < a.height }.map { (a, b) -> a.height - b.height }
        /** pinned to the end, a growing message only ever moves up */
        val drops = frames.zipWithNext().filter { (a, b) -> b.offset > a.offset && a.turned == b.turned }.map { (a, b) -> b.offset - a.offset }
        private val tables = frames.filter { it.table != null }.zipWithNext()
        val headerMoves = tables.count { (a, b) -> !sameInk(a.table!!.headerInk, b.table!!.headerInk) }
        /** frames in which a row already shown (not the last one, which has no lower edge yet) is somewhere else in the message */
        val rowMoves = tables.count { (a, b) -> a.table!!.rowTops.zip(b.table!!.rowTops).any { (x, y) -> x != y } }
        val rowsLost = tables.count { (a, b) -> b.table!!.rowTops.size < a.table!!.rowTops.size }
        val tableGone = frames.zipWithNext().count { (a, b) -> a.table != null && b.table == null }
        val notAtEnd = frames.zipWithNext().zipWithNext().count { (x, y) -> !x.first.atEnd && !x.second.atEnd && !y.second.atEnd }

        fun summary() = "$name: frames=${frames.size} finalHeight=${frames.last().height} shrinks=${shrinks.size} (sum ${shrinks.sum()} px, max ${shrinks.maxOrNull() ?: 0}) " +
            "messageDrops=${drops.size} (sum ${drops.sum()} px) columnMoves=$headerMoves rowMoves=$rowMoves rowsLost=$rowsLost tableGone=$tableGone behindEnd=$notAtEnd"

        private fun sameInk(a: List<IntRange>, b: List<IntRange>) =
            a.size == b.size && a.zip(b).all { (x, y) -> abs(x.first - y.first) <= 1 && abs(x.last - y.last) <= 1 }
    }

    /** Reads the table off the picture: the tinted header band, the hairlines below it and the header words' places. */
    private fun readTable(bmp: Bitmap, itemTop: Int): Drawn? {
        val x = LEFT + 6
        val page = bmp.getColor(8, bmp.height / 2)
        var y = 0
        var band: IntRange? = null
        // the first run of one colour (not the page's) at least a header high, with a different colour under it
        while (y < bmp.height && band == null) {
            val col = bmp.getColor(x, y)
            var e = y
            while (e + 1 < bmp.height && bmp.getColor(x, e + 1) == col) e++
            if (col != page && e - y >= 30 && bmp.getColor(LEFT + WIDTH_IN - 8, y + 2) == col && y > 0) band = y..e
            y = e + 1
        }
        val head = band ?: return null
        val tint = bmp.getColor(x, head.first)
        val ink = mutableListOf<IntRange>()
        var start = -1
        var last = -100
        for (px in LEFT + 4 until LEFT + WIDTH_IN - 4) {
            val hit = (head.first + 3 until head.last - 2).any { bmp.getColor(px, it) != tint }
            if (!hit) continue
            if (px - last > 14) { if (start >= 0) ink += start..last; start = px }
            last = px
        }
        if (start >= 0) ink += start..last
        // rows: hairlines are one pixel of another colour across the card
        val rows = mutableListOf<Int>()
        var r = head.last + 1
        val body = bmp.getColor(x, (head.last + 3).coerceAtMost(bmp.height - 1))
        while (r < bmp.height) {
            val c = bmp.getColor(x, r)
            if (c == page) break
            if (c != body && r + 1 < bmp.height && bmp.getColor(x, r + 1) == body) rows += r + 1 - itemTop
            r++
        }
        return Drawn(head.first - itemTop, ink, rows)
    }

    private fun history(store: ChatStore, answer: MessageItem): List<DisplayItem> {
        val list = List(6) { i ->
            val role = if (i % 2 == 0) MessageItem.Role.User else MessageItem.Role.Agent
            val item = MessageItem(role, "earlier message #$i\nwith a second line", "h-$i")
            if (role == MessageItem.Role.User) DisplayItem.User(item) else DisplayItem.Answer(item)
        } + DisplayItem.User(MessageItem(MessageItem.Role.User, "对比一下这几个模块", "ask")) + DisplayItem.Answer(answer)
        store.entries.clear()
        for (d in list) when (d) {
            is DisplayItem.User -> store.entries.add(ChatEntry.Message(d.item))
            is DisplayItem.Answer -> store.entries.add(ChatEntry.Message(d.item))
            else -> {}
        }
        return list
    }

    /** Streams [doc] in pieces of [chunk] characters (0: none arrives in that frame), then ends the turn. */
    private fun stream(
        name: String,
        doc: String,
        reduced: Boolean = false,
        scrollUpAt: Int = -1,
        fromStart: Boolean = false,
        pictures: Boolean = false,
        density: Float = 1f,
        family: FontFamily? = null,
        fromFirstFrame: Boolean = false,
        chunk: (frame: Int) -> Int,
    ): Report = runBlocking(Dispatchers.Swing) {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Swing)
        val model = desktopModel(scope, InMemorySettingsStore(Settings()))
        val answer = MessageItem(MessageItem.Role.Agent, if (fromStart) doc else doc.take(1), "m-table")
        val store = ChatStore("s-table").apply { loading = false; attached = true; running = !fromStart }
        val items = history(store, answer)
        val listState = LazyListState(items.lastIndex, Int.MAX_VALUE / 4)
        var pinned by mutableStateOf(true)
        var version by mutableStateOf(1L)
        val scene = ImageComposeScene(
            width = (SCENE_WIDTH * density).toInt(), height = (640 * density).toInt(), density = Density(density), coroutineContext = Dispatchers.Swing,
            content = {
                DesktopTheme(dark = false) {
                    val type = Leash.type
                    CompositionLocalProvider(
                        LocalLeashType provides if (family == null) type else type.copy(reading = type.reading.copy(fontFamily = family), subheadline = type.subheadline.copy(fontFamily = family)),
                        LocalAppModel provides model,
                        LocalChatVersion provides version,
                        LocalTranscript provides Transcript("claude", store.sessionId),
                        LocalReduceMotion provides reduced,
                    ) {
                        DesktopTranscript(
                            model = model, state = AppState(), store = store, items = items, listState = listState,
                            pinned = pinned, onPinnedChange = { pinned = it }, scrollToEndTick = 0, bottomInset = 12.dp,
                            blocked = false, agentReady = true, composerEnabled = true,
                            canUndoBase = false, canForkBase = false, onUndoTarget = {},
                            onForkAnswer = { _, _ -> }, onOpenSubagent = {}, onStarter = {},
                        )
                    }
                }
            },
        )
        val out = File("build/table-stream").apply { mkdirs() }
        val frames = mutableListOf<Frame>()
        var t = 0L
        var turned = 0
        suspend fun frame(shown: Int, record: Boolean = true) {
            scene.render(t).use { image ->
                t += 16_666_667L
                yield()
                if (!record) return
                val row = listState.layoutInfo.visibleItemsInfo.lastOrNull { it.index == items.lastIndex }
                // the picture was drawn before the effects of this frame ran: read the table against what it shows
                val table = if (row != null && density == 1f) Bitmap.makeFromImage(image).use { readTable(it, 0) } else null
                if (row != null) frames += Frame(shown, row.size, row.offset, table, !listState.canScrollForward, turned)
                if (pictures && frames.size % 40 == 0) {
                    File(out, "$name-${frames.size.toString().padStart(4, '0')}.png").writeBytes(image.encodeToData(EncodedImageFormat.PNG)!!.bytes)
                }
            }
        }
        try {
            repeat(12) { frame(1, record = fromFirstFrame) }
            var fed = answer.text.length
            var n = 0
            while (fed < doc.length) {
                val size = chunk(n++)
                if (size > 0) {
                    fed = (fed + size).coerceAtMost(doc.length)
                    answer.text = doc.substring(0, fed)
                    store.touch()
                    version++
                }
                if (fed >= scrollUpAt && scrollUpAt >= 0 && pinned) {
                    pinned = false
                    repeat(2) { frame(fed, record = false) }
                    listState.scrollBy(-60f)
                    turned++
                    repeat(30) { frame(fed, record = false) }
                }
                frame(fed)
            }
            store.running = false
            store.touch()
            version++
            repeat(90) { frame(fed) }
            if (pictures) File(out, "$name-end.png").writeBytes(scene.render(t).encodeToData(EncodedImageFormat.PNG)!!.bytes)
        } finally {
            scene.close()
            scope.cancel()
        }
        // row places relative to the header, so the list's own scrolling does not count
        val relative = frames.map { f ->
            f.table?.let { d -> Frame(f.shown, f.height, f.offset, Drawn(0, d.headerInk, d.rowTops.map { it - d.top }), f.atEnd, f.turned) } ?: f
        }
        val report = Report(name, relative)
        File(out, "$name.txt").writeText(
            report.summary() + "\n" + relative.withIndex().joinToString("\n") { (i, f) ->
                "$i shown=${f.shown} height=${f.height} offset=${f.offset} header=${f.table?.headerInk} rows=${f.table?.rowTops}"
            },
        )
        println(report.summary())
        report
    }

    private fun assertCalm(r: Report) {
        assertEquals("${r.name}: the message shrank", emptyList<Int>(), r.shrinks)
        assertEquals("${r.name}: the message dropped on screen", emptyList<Int>(), r.drops)
        assertEquals("${r.name}: the table disappeared", 0, r.tableGone)
        assertEquals("${r.name}: a row disappeared", 0, r.rowsLost)
        assertEquals("${r.name}: columns moved", 0, r.headerMoves)
        assertEquals("${r.name}: rows moved", 0, r.rowMoves)
        assertEquals("${r.name}: the newest line stayed out of sight", 0, r.notAtEnd)
        assertTrue("${r.name}: no table was drawn", r.frames.any { it.table != null })
    }

    private fun uneven(seed: Int): (Int) -> Int {
        val random = Random(seed)
        return { if (random.nextInt(5) == 0) random.nextInt(1, 48) else 0 }
    }

    @Test fun characterByCharacter() = assertCalm(stream("chars", ANSWER, pictures = true) { if (it % 2 == 0) 1 else 2 })

    @Test fun unevenChunks() = assertCalm(stream("chunks", ANSWER, pictures = true, chunk = uneven(7)))

    /** Lines are of other heights with other fonts and on a scaled display, by a pixel or by whether they have Chinese in them. */
    @Test fun otherFontsAndScaledDisplays() {
        for (density in listOf(1f, 1.25f, 1.5f)) for (family in listOf(null, FontFamily.Serif, FontFamily.Monospace)) {
            val r = stream("$density-${family ?: "default"}", ANSWER, density = density, family = family, chunk = uneven(7))
            assertEquals("${r.name}: the message shrank", emptyList<Int>(), r.shrinks)
            assertEquals("${r.name}: the message dropped on screen", emptyList<Int>(), r.drops)
        }
    }

    /** Many lines arrive at once when the ones before have long been shown: they are written too, and do not flash up first. */
    @Test fun aBurstAfterAPause() {
        val r = stream("burst", "The first words.\n\n" + "A paragraph of several lines. ".repeat(20), fromFirstFrame = true) { if (it % 90 == 0) 200 else 0 }
        assertEquals("the message shrank", emptyList<Int>(), r.shrinks)
        assertEquals("the message dropped on screen", emptyList<Int>(), r.drops)
        val steps = r.frames.zipWithNext { a, b -> b.height - a.height }
        assertTrue("it grows line by line: $steps", steps.max() <= 40)
    }

    /** The first row says little about its columns, a later one is long: they may be set anew, but the message still only grows. */
    @Test fun shortFirstRow() {
        val r = stream("short-first-row", SHORT_FIRST, pictures = true, chunk = uneven(3))
        assertEquals("the message shrank", emptyList<Int>(), r.shrinks)
        assertEquals("the message dropped on screen", emptyList<Int>(), r.drops)
        assertTrue("columns moved ${r.headerMoves} times", r.headerMoves <= 1)
    }

    /** More columns than fit: the table scrolls sideways and is as calm. */
    @Test fun wideTable() {
        val head = (1..8).joinToString(" | ", "| ", " |") { "Column number $it" }
        val rows = (1..6).joinToString("\n") { r -> (1..8).joinToString(" | ", "| ", " |") { c -> "cell $r/$c " + "x".repeat(r * c % 11) } }
        assertCalm(stream("wide", "Wide:\n\n$head\n${"|---".repeat(8)}|\n$rows\n\nDone.", pictures = true, chunk = uneven(5)))
    }

    /** Scrolled up into the message, nothing on screen moves while rows are added below. */
    @Test fun scrolledUp() {
        val r = stream("scrolled-up", ANSWER, scrollUpAt = 420, pictures = true, chunk = uneven(9))
        val after = r.frames.dropWhile { it.shown < 420 }
        assertEquals("the message moved", 1, after.map { it.offset }.distinct().size)
        assertEquals("the message shrank", emptyList<Int>(), r.shrinks)
        assertEquals("the message dropped on screen", emptyList<Int>(), r.drops)
        // the jump-to-latest button floats over the middle of the header here
        val headers = after.map { f -> f.table!!.headerInk.filterNot { it.first in SCENE_WIDTH / 2 - 30..SCENE_WIDTH / 2 + 30 } }
        assertEquals("columns moved", 1, headers.distinct().size)
        assertEquals("rows moved", 0, r.rowMoves)
    }

    /** A table that is there as a whole is laid out by all its rows; what it looked like while streaming plays no part. */
    @Test fun finishedTable() {
        val r = stream("finished", ANSWER, fromStart = true, pictures = true) { 0 }
        assertCalm(r)
        assertEquals("settled from the first frame", 1, r.frames.map { it.height }.distinct().size)
    }

    @Test fun reducedMotion() = assertCalm(stream("reduced", ANSWER, reduced = true, chunk = uneven(11)))

    private companion object {
        const val SCENE_WIDTH = 800
        const val LEFT = 24
        const val WIDTH_IN = SCENE_WIDTH - 2 * LEFT

        val SHORT_FIRST = """
            Fields:

            | Key | A | B | C | Meaning |
            |---|---|---|---|---|
            | id | x | x | x | key |
            | status | x | - | x | ${"One of pending, active or done; 只在任务结束时才会变化. ".repeat(4)} |
            | owner | - | x | x | ${"Who works on it, empty while nobody has taken the task yet. ".repeat(3)} |
            | end | x | x | - | last |

            Done.
        """.trimIndent()

        /** What an agent writes: prose, a table with code, bold, links, both languages and a column of numbers, prose. */
        val ANSWER = """
            下面是这几个模块的对比 (modules at a glance)，数字来自最近一次完整构建。

            | 模块 | 作用 | Tests | 备注 |
            |------|:-----|-------|------|
            | `shared` | 协议与状态 core logic | 661 | **稳定**，两端共用 |
            | `sharedUi` | Compose 组件，聊天与 Markdown 渲染 | 31 | see [docs](https://example.com/docs/shared-ui) |
            | `desktop` | Windows 客户端 | 157 | 25 skipped: they need `sh` or the right to make symlinks |
            | `app` | Android 客户端，包含通知、推送和后台连接保持 | 212 | **not built** on this PC |
            | `bridge-rs` | Rust bridge: sessions, permissions, projects and the hub | 1,048 | `cargo test` |
            | `ios/Leash` | iPhone 与 Mac 共用的核心代码 | - | 由 agy 在 Mac 上构建 |
            | `tools` | 脚本 `a \| b` | 12 | 2**3 与 *星号* |
            | `fixtures` | Golden data shared by all three implementations | 11 | regenerate with `LEASH_REGEN_FIXTURES=1` |

            整体来看，核心逻辑的测试最多，界面层主要靠渲染测试覆盖。Next step: run the full suite again after merging.
        """.trimIndent()
    }
}