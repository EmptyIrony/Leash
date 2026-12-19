package dev.leash.personal.ui

import androidx.compose.foundation.layout.Row
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.AppState
import dev.leash.personal.core.LinkState
import dev.leash.personal.ui.components.AgentIcon
import dev.leash.personal.ui.components.connectionStatus
import dev.leash.personal.ui.design.LeashDesignTheme
import java.util.Locale
import org.jetbrains.skia.Bitmap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Moved composables drawn off-screen on the JVM, as the desktop app draws them: the Res strings resolve (in English and in
 * Chinese) and the provider marks, Android vector XML with gradients, load and paint.
 */
@OptIn(ExperimentalComposeUiApi::class)
class SharedUiRenderTest {
    private class Drawn(val offline: String, val ready: String, val pixels: Bitmap)

    private fun draw(locale: Locale): Drawn {
        val saved = Locale.getDefault()
        Locale.setDefault(locale)
        try {
            var offline = ""
            var ready = ""
            val scene = ImageComposeScene(width = 3 * TILE, height = TILE, density = Density(1f)) {
                LeashDesignTheme(dark = false) {
                    offline = connectionStatus(AppState()).text
                    ready = connectionStatus(AppState(bridgeName = "Mac", connection = LinkState.Connected, agentState = "ready")).text
                    Row {
                        AgentIcon("claude", TILE.dp)
                        AgentIcon("agy", TILE.dp)
                        AgentIcon("codex", TILE.dp)
                    }
                }
            }
            try {
                return Drawn(offline, ready, Bitmap.makeFromImage(scene.render()))
            } finally {
                scene.close()
            }
        } finally {
            Locale.setDefault(saved)
        }
    }

    /** The colours painted in tile [n] (0 Claude, 1 Gemini, 2 OpenAI), as (a, r, g, b). */
    private fun Bitmap.tile(n: Int): List<IntArray> = (0 until TILE).flatMap { y ->
        (0 until TILE).map { x ->
            val c = getColor(n * TILE + x, y)
            intArrayOf(c ushr 24 and 0xFF, c shr 16 and 0xFF, c shr 8 and 0xFF, c and 0xFF)
        }
    }.filter { it[0] > 200 }

    @Test fun englishStringsAndProviderMarksLoad() {
        val d = draw(Locale.US)
        assertEquals("Offline", d.offline)
        assertEquals("Mac · agy ready", d.ready)

        // Claude: its terracotta #D97757
        assertTrue(d.pixels.tile(0).any { (_, r, g, b) -> r in 0xD0..0xE2 && g in 0x6E..0x80 && b in 0x4E..0x60 })
        // Gemini: the blue star with its green, red and yellow gradient corners (aapt:attr gradients)
        val gemini = d.pixels.tile(1)
        assertTrue("blue", gemini.any { (_, r, _, b) -> b > r + 100 })
        assertTrue("green", gemini.any { (_, r, g, b) -> g > r + 60 && g > b + 20 })
        assertTrue("red", gemini.any { (_, r, g, b) -> r > g + 100 && r > b + 100 })
        // OpenAI: monochrome, tinted with the light theme's text colour
        val openai = d.pixels.tile(2)
        assertTrue(openai.isNotEmpty() && openai.all { (_, r, g, b) -> r < 0x40 && g < 0x40 && b < 0x40 })
    }

    @Test fun chineseStringsLoad() {
        val d = draw(Locale.SIMPLIFIED_CHINESE)
        assertEquals("离线", d.offline)
        assertEquals("Mac · agy 就绪", d.ready)
    }

    private companion object {
        const val TILE = 48
    }
}
