package dev.leash.personal.ui

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.DurationPart
import dev.leash.personal.core.DurationUnit
import dev.leash.personal.core.QuotaFormat
import dev.leash.personal.core.protocol.QuotaBucket
import dev.leash.personal.core.protocol.QuotaPool
import dev.leash.personal.core.team.TeamBoard
import dev.leash.personal.core.team.TeamMember
import dev.leash.personal.core.team.TeamThread
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashDesignTheme
import dev.leash.personal.ui.quota.QuotaPoolCard
import dev.leash.personal.ui.quota.quotaAgoText
import dev.leash.personal.ui.quota.quotaDurationText
import dev.leash.personal.ui.quota.quotaWindowLabel
import dev.leash.personal.ui.res.Res
import dev.leash.personal.ui.res.quota_left
import dev.leash.personal.ui.team.TeamStoppedCard
import dev.leash.personal.ui.team.TeamStrings
import java.util.Locale
import org.jetbrains.compose.resources.stringResource
import org.jetbrains.skia.Bitmap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The quota and Team leaf UI drawn off-screen on the JVM, as the desktop app draws them: a quota pool card and a Team attention
 * card paint with their tints, and their words resolve from strings_quota / strings_team in English and Chinese.
 */
@OptIn(ExperimentalComposeUiApi::class)
class QuotaTeamRenderTest {
    private class Drawn(val words: List<String>, val accent: Color, val quota: Bitmap, val team: Bitmap)

    private val pool = QuotaPool(
        id = "pro",
        label = "Pro",
        buckets = listOf(QuotaBucket(id = "5h", window = "5h", remainingFraction = 0.62)),
        countsInSummary = true,
    )

    private val board = TeamBoard(members = listOf(TeamMember("claude", "Claude")), updatedAtMs = 0)
    private val stopped = TeamThread(id = "t1", ref = "T-1", title = "Fix the build", holder = "claude", heldSinceMs = 0)

    private fun draw(locale: Locale): Drawn {
        val saved = Locale.getDefault()
        Locale.setDefault(locale)
        try {
            var words = emptyList<String>()
            var accent = Color.Unspecified
            val quota = render { QuotaPoolCard(pool) }
            val team = render { TeamStoppedCard(stopped, board, onOpen = {}) }
            val scene = ImageComposeScene(width = 1, height = 1, density = Density(1f)) {
                LeashDesignTheme(dark = false) {
                    accent = Leash.colors.accent
                    words = listOf(
                        quotaWindowLabel("5h"),
                        stringResource(Res.string.quota_left, 62),
                        quotaDurationText(listOf(DurationPart(DurationUnit.Hour, 2), DurationPart(DurationUnit.Minute, 10))),
                        quotaAgoText(QuotaFormat.Ago.Minutes(5)),
                        TeamStrings.stoppedAndWaits("Claude"),
                        TeamStrings.imageCount(1),
                        TeamStrings.imageCount(3),
                        TeamStrings.reasonLimit(0),
                    )
                }
            }
            try {
                scene.render()
                return Drawn(words, accent, quota, team)
            } finally {
                scene.close()
            }
        } finally {
            Locale.setDefault(saved)
        }
    }

    /** [content] alone in the light theme, drawn off-screen. */
    private fun render(content: @Composable () -> Unit): Bitmap {
        val scene = ImageComposeScene(width = WIDTH, height = HEIGHT, density = Density(1f)) {
            LeashDesignTheme(dark = false) {
                Column(Modifier.width(WIDTH.dp)) { content() }
            }
        }
        try {
            return Bitmap.makeFromImage(scene.render())
        } finally {
            scene.close()
        }
    }

    /** True when some pixel of the scene is within a few steps of [color]. */
    private fun Bitmap.paints(color: Color): Boolean {
        val want = color.toArgb()
        for (y in 0 until height) for (x in 0 until width) {
            val c = getColor(x, y)
            if (listOf(16, 8, 0).all { s -> kotlin.math.abs((c shr s and 0xFF) - (want shr s and 0xFF)) <= 12 } && (c ushr 24) > 240) return true
        }
        return false
    }

    @Test fun englishWordsAndTheCardsPaint() {
        val d = draw(Locale.US)
        assertEquals(
            listOf("5-hour", "62% left", "2h 10m", "5 min ago", "Claude stopped and waits for you", "1 image", "3 images", "You approve every automatic hand-over"),
            d.words,
        )
        assertTrue("the quota bar fills with the accent", d.quota.paints(d.accent))
        // the stopped card's holder: Claude's terracotta mark (#D97757)
        assertTrue("the stopped card's Claude mark", d.team.paints(Color(0xFFD97757)))
    }

    @Test fun chineseWords() {
        val d = draw(Locale.SIMPLIFIED_CHINESE)
        assertEquals(
            listOf("5 小时", "剩余 62%", "2小时10分钟", "5 分钟前", "Claude 已停下并等待你处理", "1 张图片", "3 张图片", "你设置了每次自动交接均需批准"),
            d.words,
        )
    }

    private companion object {
        const val WIDTH = 360
        const val HEIGHT = 400
    }
}
