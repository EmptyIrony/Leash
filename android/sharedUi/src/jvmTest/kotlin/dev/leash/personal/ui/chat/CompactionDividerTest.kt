package dev.leash.personal.ui.chat

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.leash.personal.core.NoticeItem
import dev.leash.personal.core.platform.PlatformCalendar
import dev.leash.personal.core.protocol.CompactionCause
import dev.leash.personal.core.protocol.ContextCompaction
import dev.leash.personal.core.protocol.NoticeKind
import dev.leash.personal.ui.design.Leash
import dev.leash.personal.ui.design.LeashDesignTheme
import java.time.Instant
import java.util.Locale
import org.jetbrains.compose.resources.stringResource
import org.jetbrains.skia.Bitmap
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(ExperimentalComposeUiApi::class)
class CompactionDividerTest {
    private data class ResolvedCopy(
        val idleTitle: String,
        val idleDetail: String?,
        val automaticTitle: String,
        val automaticDetail: String?,
        val manualTitle: String,
        val manualDetail: String?,
        val nullCauseTitle: String,
        val nullCauseDetail: String?,
    )

    private fun <T> inLocale(locale: Locale, block: () -> T): T {
        val saved = Locale.getDefault()
        Locale.setDefault(locale)
        try { return block() } finally { Locale.setDefault(saved) }
    }

    private fun resolveCopy(locale: Locale): ResolvedCopy = inLocale(locale) {
        var resolved: ResolvedCopy? = null
        val scene = ImageComposeScene(width = 10, height = 10, density = Density(1f)) {
            LeashDesignTheme(dark = false) {
                resolved = ResolvedCopy(
                    idleTitle = stringResource(compactionTitleResource(CompactionCause.Idle)),
                    idleDetail = compactionDetailResource(CompactionCause.Idle)?.let { stringResource(it) },
                    automaticTitle = stringResource(compactionTitleResource(CompactionCause.Automatic)),
                    automaticDetail = compactionDetailResource(CompactionCause.Automatic)?.let { stringResource(it) },
                    manualTitle = stringResource(compactionTitleResource(CompactionCause.Manual)),
                    manualDetail = compactionDetailResource(CompactionCause.Manual)?.let { stringResource(it) },
                    nullCauseTitle = stringResource(compactionTitleResource(null)),
                    nullCauseDetail = compactionDetailResource(null)?.let { stringResource(it) },
                )
            }
        }
        try { scene.render() } finally { scene.close() }
        resolved!!
    }

    @Test fun titleAndDetailPerCauseInEnglish() {
        val en = resolveCopy(Locale.US)
        assertEquals("Context compacted before its cache expired", en.idleTitle)
        assertEquals(
            "The conversation sat idle, so what came before is now a summary and your next message costs less. Details may be missing.",
            en.idleDetail,
        )
        assertEquals("Context was full and has been compacted", en.automaticTitle)
        assertNull(en.automaticDetail)
        assertEquals("Context compacted", en.manualTitle)
        assertNull(en.manualDetail)
        assertEquals("Context compacted", en.nullCauseTitle)
        assertNull(en.nullCauseDetail)
    }

    @Test fun titleAndDetailPerCauseInChinese() {
        val zh = resolveCopy(Locale.SIMPLIFIED_CHINESE)
        assertEquals("缓存快过期，已自动压缩上下文", zh.idleTitle)
        assertEquals(
            "这个对话闲置了一段时间，前面的内容已压成摘要，下一条消息会更便宜，但细节可能有遗漏。",
            zh.idleDetail,
        )
        assertEquals("上下文已满，已自动压缩", zh.automaticTitle)
        assertNull(zh.automaticDetail)
        assertEquals("上下文已压缩", zh.manualTitle)
        assertNull(zh.manualDetail)
        assertEquals("上下文已压缩", zh.nullCauseTitle)
        assertNull(zh.nullCauseDetail)
    }

    @Test fun factsLineFormatsAllThreeTokenFormsAndNotTodayDate() {
        val nowMs = Instant.parse("2026-12-31T18:00:00Z").toEpochMilli()
        val todayAt = Instant.parse("2026-12-31T14:32:00Z").toEpochMilli()
        val earlierAt = Instant.parse("2026-12-29T14:32:00Z").toEpochMilli()

        val todayTimeZh = PlatformCalendar.shortTime(todayAt, localeTag = "zh-CN", timeZoneId = "UTC")
        val earlierDateTimeZh = PlatformCalendar.abbreviatedDateTime(earlierAt, localeTag = "zh-CN", timeZoneId = "UTC")
        assertNotEquals(todayTimeZh, earlierDateTimeZh)

        // Form 1: before + after (today)
        val both = ContextCompaction(CompactionCause.Idle, at = todayAt, beforeTokens = 372_000L, afterTokens = 19_000L, toolCallId = "c1")
        assertEquals("$todayTimeZh · 372k → 19k tok", compactionFacts(both, nowMs = nowMs, localeTag = "zh-CN", timeZoneId = "UTC"))

        // Form 1 on an earlier day: includes abbreviated date + time
        val earlier = ContextCompaction(CompactionCause.Automatic, at = earlierAt, beforeTokens = 372_000L, afterTokens = 19_000L, toolCallId = "c2")
        assertEquals("$earlierDateTimeZh · 372k → 19k tok", compactionFacts(earlier, nowMs = nowMs, localeTag = "zh-CN", timeZoneId = "UTC"))

        // Form 2: before only (no after)
        val beforeOnly = ContextCompaction(CompactionCause.Automatic, at = todayAt, beforeTokens = 372_000L, afterTokens = null, toolCallId = "c3")
        val beforeOnlyText = compactionFacts(beforeOnly, nowMs = nowMs, localeTag = "zh-CN", timeZoneId = "UTC")
        assertEquals("$todayTimeZh · 372k tok", beforeOnlyText)
        assertFalse(beforeOnlyText.contains("→"))

        // Form 3: no before (time only, even if afterTokens is absent or present)
        val timeOnly = ContextCompaction(CompactionCause.Manual, at = todayAt, beforeTokens = null, afterTokens = null, toolCallId = "c4")
        assertEquals(todayTimeZh, compactionFacts(timeOnly, nowMs = nowMs, localeTag = "zh-CN", timeZoneId = "UTC"))
        val afterWithoutBefore = ContextCompaction(CompactionCause.Manual, at = todayAt, beforeTokens = null, afterTokens = 19_000L, toolCallId = "c5")
        assertEquals(todayTimeZh, compactionFacts(afterWithoutBefore, nowMs = nowMs, localeTag = "zh-CN", timeZoneId = "UTC"))
    }

    @Test fun noticeViewRendersAllCausesAndPlainNoticeAtNarrowWidth() {
        val todayAt = Instant.parse("2026-12-31T14:32:00Z").toEpochMilli()
        val items = listOf(
            NoticeItem("info", NoticeKind.ContextCompacted, null, ContextCompaction(CompactionCause.Idle, todayAt, 372_000L, 19_000L, "c1")),
            NoticeItem("info", NoticeKind.ContextCompacted, null, ContextCompaction(CompactionCause.Automatic, todayAt - 86_400_000L, 198_000L, null, "c2")),
            NoticeItem("info", NoticeKind.ContextCompacted, null, ContextCompaction(CompactionCause.Manual, todayAt, null, null, "c3")),
            NoticeItem("info", NoticeKind.ContextCompacted, null, compaction = null),
            NoticeItem("warning", NoticeKind.HistoryTruncated, null, compaction = null),
        )
        for (locale in listOf(Locale.US, Locale.SIMPLIFIED_CHINESE)) {
            for (dark in listOf(false, true)) {
                val bitmap = inLocale(locale) {
                    val scene = ImageComposeScene(width = 400, height = 520, density = Density(1f)) {
                        LeashDesignTheme(dark = dark) {
                            Column(
                                Modifier.fillMaxSize().background(Leash.colors.bgBase).padding(horizontal = 24.dp, vertical = 16.dp),
                                verticalArrangement = Arrangement.spacedBy(12.dp),
                            ) {
                                items.forEach { NoticeView(it) }
                            }
                        }
                    }
                    try { Bitmap.makeFromImage(scene.render()) } finally { scene.close() }
                }
                val bg = bitmap.getColor(0, 0)
                var drawn = 0
                for (y in 0 until bitmap.height) for (x in 0 until bitmap.width) {
                    if (bitmap.getColor(x, y) != bg) drawn++
                }
                assertTrue("expected non-blank render for $locale dark=$dark (drawn=$drawn)", drawn > 500)
            }
        }
    }
}
