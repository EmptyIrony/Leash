package dev.leash.personal.ui.markdown

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withAnnotation
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.ui.design.components.ChipRow
import dev.leash.personal.ui.design.components.CodeBlock
import dev.leash.personal.ui.design.LeashDesignTheme
import dev.leash.personal.ui.design.LocalReduceMotion
import org.jetbrains.skia.Bitmap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Verifies [MarkdownView] and [applySoftEdge] with a real Compose frame clock on JVM:
 * a live message that pauses settles to full opacity and normal colour, stops ticking frames,
 * and resumes cleanly when more text arrives.
 */
@OptIn(ExperimentalComposeUiApi::class)
class MarkdownSoftEdgeRenderTest {
    private val sampleSentence = "我先看这台电脑上已经有什么，再对照 Windows 端的构建脚本和 CI 看缺什么。"
    private val resumedSuffix = "\n\n接下来检查构建脚本和 [CI](https://example.com) 配置。"

    @Test
    fun applySoftEdgeLeavesZeroReducedAlphaOncePausedLivePacerSettlesAndPreservesLinksAndCode() {
        val baseColor = Color(0xFF1A1A1A)
        val accent = Color(0xFF6B5CE7)
        val codeInk = Color(0xFF8B3D20)
        val linkStyle = TextLinkStyles(SpanStyle(color = accent))
        val annotated = buildAnnotatedString {
            append("Check ")
            withAnnotation(CODE_TAG, "") {
                withStyle(SpanStyle(color = codeInk)) { append("gradlew") }
            }
            append(" and ")
            withLink(LinkAnnotation.Url("https://example.com", linkStyle)) {
                append("docs")
            }
            append(".")
        }

        val pacer = StreamPacer(coastCharsPerSec = 100.0, edgeWidth = 10.0)
        pacer.updateTarget(annotated.length, live = true, reducedMotion = false)

        var t = 0.0
        val dt = 1.0 / 60.0
        pacer.tick(t, reducedMotion = false)
        // Advance until all chars are shown, while trailing soft edge is still active.
        while (pacer.shownCount < annotated.length) {
            t += dt
            pacer.tick(t, reducedMotion = false)
        }
        assertTrue("expected active soft edge right after last char appears", pacer.activeEdgeCount > 0)

        val midStream = applySoftEdge(annotated, baseColor, accent, codeInk, pacer, pacer.shownCount)
        assertTrue("expected at least one reduced-alpha span while edge is active", midStream.spanStyles.any { it.item.color.alpha < 0.99f })
        assertEquals(1, midStream.getLinkAnnotations(0, midStream.length).size)
        assertEquals(1, midStream.getStringAnnotations(CODE_TAG, 0, midStream.length).size)

        // Pause while live stays true: soft edge must finish and leave zero reduced-alpha spans.
        var keepGoing = true
        var steps = 0
        while (keepGoing && steps < 60) {
            t += dt
            keepGoing = pacer.tick(t, reducedMotion = false)
            steps++
        }
        assertFalse(keepGoing)
        assertTrue(pacer.isSettled)

        val settled = applySoftEdge(annotated, baseColor, accent, codeInk, pacer, pacer.shownCount)
        assertSame("settled soft edge must return original AnnotatedString untouched", annotated, settled)
        assertTrue("no reduced-alpha span may remain once settled", settled.spanStyles.none { it.item.color.alpha < 0.999f })
    }

    @Test
    fun liveMarkdownViewSettlesDuringPauseStopsFrameLoopAndResumesCleanly() {
        val settledFirst = renderStatic(sampleSentence)
        val settledBoth = renderStatic(sampleSentence + resumedSuffix)

        var text by mutableStateOf(sampleSentence)
        var live by mutableStateOf(true)
        var compositions = 0

        val scene = ImageComposeScene(width = WIDTH, height = HEIGHT, density = Density(1f)) {
            LeashDesignTheme(dark = false) {
                CompositionLocalProvider(LocalMarkdownEmbed provides { _, _ -> }) {
                    compositions++
                    Box(Modifier.fillMaxSize().background(Color.White).padding(16.dp)) {
                        MarkdownView(text, onOpenFile = {}, live = live)
                    }
                }
            }
        }
        try {
            var nanos = 0L
            val stepNs = 16_666_667L

            // Initial composition + LaunchedEffect start.
            scene.render(nanos)
            nanos += stepNs
            scene.render(nanos)
            nanos += stepNs
            scene.render(nanos)
            val midFrame = Bitmap.makeFromImage(scene.render(nanos))
            assertTrue("live message should still be revealing after 3 frames", diffPixels(midFrame, settledFirst) > 0)

            // Drive ~1.2s of frame clock while live stays true (no new text arrives).
            repeat(75) {
                nanos += stepNs
                scene.render(nanos)
            }
            val pausedSettled = Bitmap.makeFromImage(scene.render(nanos))
            assertEquals(
                "paused live MarkdownView must match settled render pixel-for-pixel",
                0,
                diffPixels(pausedSettled, settledFirst),
            )
            assertFalse("frame loop must stop invalidating once settled", scene.hasInvalidations())

            val compsAfterSettle = compositions
            repeat(10) {
                nanos += stepNs
                scene.render(nanos)
            }
            assertEquals("no recompositions should occur while paused and settled", compsAfterSettle, compositions)

            // Append more text to the same still-live message and verify smooth resume + re-settle.
            text = sampleSentence + resumedSuffix
            nanos += stepNs
            scene.render(nanos)
            nanos += stepNs
            scene.render(nanos)
            val resumingFrame = Bitmap.makeFromImage(scene.render(nanos))
            assertTrue("resumed suffix should animate instead of snapping immediately", diffPixels(resumingFrame, settledBoth) > 0)

            repeat(75) {
                nanos += stepNs
                scene.render(nanos)
            }
            val resumedSettled = Bitmap.makeFromImage(scene.render(nanos))
            assertEquals(
                "resumed live MarkdownView must settle to match full static render",
                0,
                diffPixels(resumedSettled, settledBoth),
            )
            assertFalse("frame loop must stop again after resumed text settles", scene.hasInvalidations())
        } finally {
            scene.close()
        }
    }

    @Test
    fun codeBlockAndTableAtEndSettleCleanlyWhileLive() {
        val doc = """
            Checking build config:

            ```kotlin
            val ok = true
            ```

            | Target | Status |
            | --- | --- |
            | shared | ready |
        """.trimIndent()
        val settledRef = renderStatic(doc)

        val scene = ImageComposeScene(width = WIDTH, height = HEIGHT, density = Density(1f)) {
            LeashDesignTheme(dark = false) {
                CompositionLocalProvider(LocalMarkdownEmbed provides { _, _ -> }) {
                    Box(Modifier.fillMaxSize().background(Color.White).padding(16.dp)) {
                        MarkdownView(doc, onOpenFile = {}, live = true)
                    }
                }
            }
        }
        try {
            var nanos = 0L
            val stepNs = 16_666_667L
            repeat(90) {
                scene.render(nanos)
                nanos += stepNs
            }
            val liveSettled = Bitmap.makeFromImage(scene.render(nanos))
            assertEquals(0, diffPixels(liveSettled, settledRef))
            assertFalse(scene.hasInvalidations())
        } finally {
            scene.close()
        }
    }

    /** Before it is measured a scroll state says that it can go on without end. */
    @Test
    fun onlyWhatGoesOnFadesAtItsEdgeAndNotForOneFrameWhatFits() {
        fun frames(content: @Composable () -> Unit): Pair<Bitmap, Bitmap> {
            val scene = ImageComposeScene(width = WIDTH, height = HEIGHT, density = Density(1f)) {
                LeashDesignTheme(dark = false) { Box(Modifier.fillMaxSize().background(Color.White).padding(16.dp)) { content() } }
            }
            try {
                val first = Bitmap.makeFromImage(scene.render(0L))
                scene.render(16_666_667L)
                return first to Bitmap.makeFromImage(scene.render(33_333_334L))
            } finally {
                scene.close()
            }
        }
        // filled to the right edge, where the fade would be
        val chip = @Composable { width: Int -> Box(Modifier.size(width.dp, 32.dp).background(Color.Black)) }
        val blocks = mapOf<String, @Composable (Boolean) -> Unit>(
            "code" to { long -> CodeBlock("M".repeat(if (long) 400 else 72), language = "kotlin") },
            "chips" to { long -> ChipRow { chip(if (long) 2_000 else WIDTH - 2 * 16 - 2 * 12) } },
        )
        for ((name, block) in blocks) {
            val (first, then) = frames { block(false) }
            assertEquals("$name that fit", 0, diffPixels(first, then))
            val (unmeasured, measured) = frames { block(true) }
            assertTrue("$name that go on", diffPixels(unmeasured, measured) > 0)
        }
    }

    @Test
    fun reducedMotionEntranceReattachAndShrinkingTextBehaveAsExpected() {
        val longText = sampleSentence + " 再补充一段超过四十八个字符的说明文字，用于验证重连到进行中回合时不会重新播放整段动画。"
        assertTrue(longText.length > 48)
        val settledLong = renderStatic(longText)
        val settledShort = renderStatic(sampleSentence)

        // 1. Reduced motion: immediately settled with no frame invalidations.
        run {
            val scene = ImageComposeScene(width = WIDTH, height = HEIGHT, density = Density(1f)) {
                LeashDesignTheme(dark = false) {
                    CompositionLocalProvider(
                        LocalMarkdownEmbed provides { _, _ -> },
                        LocalReduceMotion provides true,
                    ) {
                        Box(Modifier.fillMaxSize().background(Color.White).padding(16.dp)) {
                            MarkdownView(sampleSentence, onOpenFile = {}, live = true)
                        }
                    }
                }
            }
            try {
                scene.render(0L)
                val frame = Bitmap.makeFromImage(scene.render(16_666_667L))
                assertEquals(0, diffPixels(frame, settledShort))
                assertFalse(scene.hasInvalidations())
            } finally {
                scene.close()
            }
        }

        // 2. Entrance animation (live = false, animateEntrance = true): animates then settles.
        run {
            val scene = ImageComposeScene(width = WIDTH, height = HEIGHT, density = Density(1f)) {
                LeashDesignTheme(dark = false) {
                    CompositionLocalProvider(LocalMarkdownEmbed provides { _, _ -> }) {
                        Box(Modifier.fillMaxSize().background(Color.White).padding(16.dp)) {
                            MarkdownView(sampleSentence, onOpenFile = {}, live = false, animateEntrance = true)
                        }
                    }
                }
            }
            try {
                var nanos = 0L
                val stepNs = 16_666_667L
                scene.render(nanos)
                nanos += stepNs
                scene.render(nanos)
                nanos += stepNs
                val early = Bitmap.makeFromImage(scene.render(nanos))
                assertTrue("entrance should animate rather than appear settled immediately", diffPixels(early, settledShort) > 0)
                repeat(75) {
                    nanos += stepNs
                    scene.render(nanos)
                }
                val done = Bitmap.makeFromImage(scene.render(nanos))
                assertEquals(0, diffPixels(done, settledShort))
                assertFalse(scene.hasInvalidations())
            } finally {
                scene.close()
            }
        }

        // 3. Reattach to long live text (> 48 chars): starts settled without animating; shrinking stays settled.
        run {
            var text by mutableStateOf(longText)
            val scene = ImageComposeScene(width = WIDTH, height = HEIGHT, density = Density(1f)) {
                LeashDesignTheme(dark = false) {
                    CompositionLocalProvider(LocalMarkdownEmbed provides { _, _ -> }) {
                        Box(Modifier.fillMaxSize().background(Color.White).padding(16.dp)) {
                            MarkdownView(text, onOpenFile = {}, live = true)
                        }
                    }
                }
            }
            try {
                var nanos = 0L
                val stepNs = 16_666_667L
                scene.render(nanos)
                nanos += stepNs
                val reattached = Bitmap.makeFromImage(scene.render(nanos))
                assertEquals("reattached long text must start settled", 0, diffPixels(reattached, settledLong))
                assertFalse("reattached long text must not spin frame loop", scene.hasInvalidations())

                text = sampleSentence
                nanos += stepNs
                scene.render(nanos)
                nanos += stepNs
                val shrunk = Bitmap.makeFromImage(scene.render(nanos))
                assertEquals("shrunk text must render cleanly", 0, diffPixels(shrunk, settledShort))
                assertFalse(scene.hasInvalidations())
            } finally {
                scene.close()
            }
        }
    }

    private fun renderStatic(text: String): Bitmap {
        val scene = ImageComposeScene(width = WIDTH, height = HEIGHT, density = Density(1f)) {
            LeashDesignTheme(dark = false) {
                CompositionLocalProvider(LocalMarkdownEmbed provides { _, _ -> }) {
                    Box(Modifier.fillMaxSize().background(Color.White).padding(16.dp)) {
                        MarkdownView(text, onOpenFile = {}, live = false)
                    }
                }
            }
        }
        return try {
            scene.render(0L)
            Bitmap.makeFromImage(scene.render(16_666_667L))
        } finally {
            scene.close()
        }
    }

    private fun diffPixels(a: Bitmap, b: Bitmap): Int {
        assertEquals(a.width, b.width)
        assertEquals(a.height, b.height)
        var diffs = 0
        for (y in 0 until a.height) {
            for (x in 0 until a.width) {
                if (a.getColor(x, y) != b.getColor(x, y)) diffs++
            }
        }
        return diffs
    }

    private companion object {
        const val WIDTH = 640
        const val HEIGHT = 260
    }
}
