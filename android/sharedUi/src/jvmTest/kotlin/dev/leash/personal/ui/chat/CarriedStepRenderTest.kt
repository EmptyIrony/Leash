package dev.leash.personal.ui.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.ChatEntry
import dev.leash.personal.core.ChatStore
import dev.leash.personal.core.Clock
import dev.leash.personal.core.DisplayItem
import dev.leash.personal.core.jsonObj
import dev.leash.personal.ui.components.LocalErrorText
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashDesignTheme
import dev.leash.personal.ui.markdown.LocalMarkdownEmbed
import java.io.File
import java.util.Locale
import kotlinx.serialization.json.JsonElement
import org.jetbrains.skia.EncodedImageFormat
import org.jetbrains.skia.Image
import org.jetbrains.skia.Surface
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** A message sent into a turn while a command runs (core ChatStoreCarried.kt), drawn at phone width to build/steer-status. */
@OptIn(ExperimentalComposeUiApi::class)
class CarriedStepRenderTest {
    private fun chunk(kind: String, t: String, meta: JsonElement? = null) =
        jsonObj("sessionUpdate" to kind, "content" to jsonObj("type" to "text", "text" to t), "_meta" to meta)
    private fun user(t: String) = chunk("user_message_chunk", t, jsonObj("leash" to jsonObj("synthetic" to true)))

    private fun steered(ended: Boolean = false): ChatStore {
        val s = ChatStore("s1").also { it.agent = "claude"; it.running = true }
        val command = "git clone --depth 1 --branch 5.8 https://example.com/engine/engine.git"
        val updates = listOf(
            user("把引擎源码拉下来，然后编译"),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "r", "title" to "Read BUILD.md", "kind" to "read", "status" to "completed"),
            jsonObj("sessionUpdate" to "tool_call", "toolCallId" to "c", "title" to command, "kind" to "execute", "status" to "in_progress", "rawInput" to jsonObj("command" to command)),
            user("顺便把 samples 去掉"),
        )
        updates.forEachIndexed { i, u -> s.ingest(i + 1, u, live = true) }
        s.entries.firstNotNullOf { e -> (e as? ChatEntry.Tool)?.item?.takeIf { it.toolCallId == "c" } }.startedAtMs = Clock.now() - 134_000
        s.turnStartedAtMs = Clock.now() - 171_000
        if (ended) s.ingest(9, jsonObj("sessionUpdate" to "tool_call_update", "toolCallId" to "c", "status" to "completed"), live = true)
        return s
    }

    private fun draw(
        name: String, store: ChatStore, pillStore: ChatStore = store, blocked: Boolean = false, dark: Boolean = true,
        width: Int = 390, height: Int = 330, fontScale: Float = 1f, locale: Locale = Locale.SIMPLIFIED_CHINESE, items: List<DisplayItem> = store.displayItems(),
    ): Image {
        val saved = Locale.getDefault()
        Locale.setDefault(locale)
        val density = 2.5f
        val scene = ImageComposeScene((width * density).toInt(), (height * density).toInt(), Density(density, fontScale)) {
            LeashDesignTheme(dark = dark) {
                CompositionLocalProvider(LocalErrorText provides { e -> e.message ?: "error" }, LocalMarkdownEmbed provides { _, _ -> }) {
                    Column(Modifier.fillMaxSize().background(Leash.colors.bgBase).padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        items.forEachIndexed { i, item -> DisplayRow(item, isFirst = i == 0, store = store, blocked = blocked, onOpenSubagent = {}) }
                        Spacer(Modifier.weight(1f))
                        LiveTelemetryPill(pillStore, composerFocused = false, trayVisible = blocked, settleTick = 0, onTap = {})
                    }
                }
            }
        }
        val image = try {
            scene.render(0)
            for (ms in 100L..2_600L step 100L) scene.render(ms * 1_000_000)
            scene.render(2_700_000_000)
        } finally {
            scene.close()
            Locale.setDefault(saved)
        }
        save(name, image)
        return image
    }

    private fun beside(name: String, left: Image, right: Image) {
        val gap = 40
        val surface = Surface.makeRasterN32Premul(left.width + gap + right.width, left.height)
        surface.canvas.clear(0xFF808080.toInt())
        surface.canvas.drawImage(left, 0f, 0f)
        surface.canvas.drawImage(right, (left.width + gap).toFloat(), 0f)
        save(name, surface.makeImageSnapshot())
    }

    private fun save(name: String, image: Image) =
        File("build/steer-status").apply { mkdirs() }.resolve("$name.png").writeBytes(image.encodeToData(EncodedImageFormat.PNG)!!.bytes)

    private fun List<DisplayItem>.live() = filterIsInstance<DisplayItem.Activity>().last { it.group.live }.group

    @Test fun theWaitShowsTheStepUntilItEnds() {
        val running = steered()
        assertNotNull(running.displayItems().live().carried)
        val a = draw("a-step-running", running)
        val done = steered(ended = true)
        assertNull(done.displayItems().live().carried)
        val b = draw("b-step-ended-thinking", done)
        assertFalse(a.encodeToData()!!.bytes.contentEquals(b.encodeToData()!!.bytes))

        // what the same moment showed before: the group above done, the row and the capsule thinking
        val old = steered()
        val items = old.displayItems()
        items.filterIsInstance<DisplayItem.Activity>().forEach { it.group.working = false; it.group.carried = null }
        beside("c-before-and-after", draw("c-before", old, pillStore = done, items = items), a)
    }

    @Test fun theOtherLooks() {
        draw("d-needs-approval", steered(), blocked = true)
        draw("e-light-english", steered(), dark = false, locale = Locale.US)
        draw("f-narrow-large-type", steered(), width = 320, height = 460, fontScale = 1.6f, locale = Locale.US)
    }
}
