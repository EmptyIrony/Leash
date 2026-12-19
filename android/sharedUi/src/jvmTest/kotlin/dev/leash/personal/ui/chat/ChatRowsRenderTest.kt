package dev.leash.personal.ui.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.ActivitySummary
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.LiveAction
import dev.leash.personal.core.StepRowModel
import dev.leash.personal.core.SummaryClause
import dev.leash.personal.core.SummaryKind
import dev.leash.personal.core.array
import dev.leash.personal.core.bool
import dev.leash.personal.core.get
import dev.leash.personal.core.int
import dev.leash.personal.core.parseJson
import dev.leash.personal.core.string
import dev.leash.personal.ui.components.LocalErrorText
import dev.leash.personal.ui.design.LeashDesignTheme
import dev.leash.personal.ui.markdown.LocalMarkdownEmbed
import java.io.File
import java.util.Locale
import kotlinx.serialization.json.JsonNull
import org.jetbrains.skia.Bitmap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The chat rows as the desktop draws them: the activity wording resolves from the shared strings (English and Chinese), and a
 * recorded turn from the repo-root fixtures/chat (the stream FixtureParityTest holds both ChatStores to) is fed through
 * ChatStore and drawn row by row with [DisplayRow], tool steps and diffs opened.
 */
@OptIn(ExperimentalComposeUiApi::class)
class ChatRowsRenderTest {
    private class Words(val duration: String, val summary: String, val live: String, val stop: String)

    private fun <T> inLocale(locale: Locale, block: () -> T): T {
        val saved = Locale.getDefault()
        Locale.setDefault(locale)
        try { return block() } finally { Locale.setDefault(saved) }
    }

    private fun words(locale: Locale): Words = inLocale(locale) {
        var w: Words? = null
        val scene = ImageComposeScene(width = 10, height = 10, density = Density(1f)) {
            LeashDesignTheme(dark = false) {
                w = Words(
                    duration = durationText(63.0),
                    summary = summaryText(ActivitySummary(listOf(SummaryClause(SummaryKind.Explored, 12), SummaryClause(SummaryKind.Ran, 1)), more = 2)),
                    live = liveText(LiveAction.Subagent("Explore", LiveAction.Running("ls"))),
                    stop = stopText("max_tokens"),
                )
            }
        }
        try { scene.render() } finally { scene.close() }
        w!!
    }

    @Test fun englishActivityWords() {
        val w = words(Locale.US)
        assertEquals("1m 3s", w.duration)
        assertEquals("Explored 12 files, ran 1 command +2 more", w.summary)
        assertEquals("Explore: Running ls…", w.live)
        assertTrue(w.stop, w.stop.isNotBlank() && w.stop != "max_tokens")
    }

    @Test fun chineseActivityWords() {
        val w = words(Locale.SIMPLIFIED_CHINESE)
        assertEquals("1分钟3秒", w.duration)
        assertEquals("查看了 12 个文件，运行了 1 条命令 等 2 项", w.summary)
        assertEquals("Explore：正在运行 ls…", w.live)
    }

    /** full-turn-tools-diff's "finished" case: the attach, then the whole prompt stream live. */
    private fun finishedTurn(): ChatStore {
        val fixture = parseJson(File(fixturesDir(), "full-turn-tools-diff.json").readText())
        val st = ChatStore(fixture["session"]["sessionId"].string ?: "fixture")
        fixture["session"]["_leash"]["agent"].string?.let { st.agent = it }
        st.cwd = fixture["session"]["cwd"].string
        val attach = fixture["attach"]
        st.reset(attach["events"].array.orEmpty())
        attach["lastSeq"].int?.let { st.lastSeq = it }
        st.running = attach["running"].bool ?: false
        for (f in fixture["promptStream"].array.orEmpty()) {
            when (f["op"].string) {
                "turn" -> st.running = f["running"].bool == true
                "update" -> st.ingest(f["seq"].int ?: 0, f["update"] ?: JsonNull, live = true)
            }
        }
        return st
    }

    @Test fun recordedTurnDrawsEveryRow() {
        val store = finishedTurn()
        val items = store.displayItems()
        assertEquals(
            listOf("User", "Activity", "Answer", "Activity", "Answer", "Changes", "Stats"),
            items.map { it::class.simpleName },
        )
        // open every activity group and every step in it, so the step rows, tool details and diffs draw too
        val groups = items.filterIsInstance<DisplayItem.Activity>().map { it.group }
        store.expandedGroups = groups.map { it.id }.toSet()
        store.expandedSteps = groups.flatMap { g -> StepRowModel.build(g.steps).map { it.id } }.toSet()

        val bitmap = inLocale(Locale.US) {
            val scene = ImageComposeScene(width = WIDTH, height = HEIGHT, density = Density(1f)) {
                LeashDesignTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalErrorText provides { e -> e.message ?: "error" },
                        LocalMarkdownEmbed provides { _, _ -> },
                    ) {
                        Column(Modifier.fillMaxSize().background(Color.White).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            items.forEachIndexed { i, item -> DisplayRow(item, isFirst = i == 0, store = store, blocked = false, onOpenSubagent = {}) }
                        }
                    }
                }
            }
            try { Bitmap.makeFromImage(scene.render()) } finally { scene.close() }
        }
        var ink = 0
        var green = 0
        var red = 0
        for (y in 0 until HEIGHT) for (x in 0 until WIDTH) {
            val c = bitmap.getColor(x, y)
            val r = c shr 16 and 0xFF
            val g = c shr 8 and 0xFF
            val b = c and 0xFF
            if (r < 0x60 && g < 0x60 && b < 0x60) ink++
            if (g > r + 40 && g > b + 20) green++
            if (r > g + 60 && r > b + 60) red++
        }
        assertTrue("text drawn ($ink dark pixels)", ink > 2_000)
        // the edit's diff: added lines in green, removed ones in red
        assertTrue("added lines drawn ($green green pixels)", green > 50)
        assertTrue("removed lines drawn ($red red pixels)", red > 50)
    }

    private fun fixturesDir(): File {
        var d: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (d != null) {
            val f = File(d, "fixtures/chat")
            if (f.isDirectory) return f
            d = d.parentFile
        }
        error("fixtures/chat not found above " + System.getProperty("user.dir"))
    }

    private companion object {
        const val WIDTH = 420
        const val HEIGHT = 2400
    }
}
