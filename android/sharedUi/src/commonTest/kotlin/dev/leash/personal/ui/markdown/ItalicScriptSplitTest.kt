package dev.leash.personal.ui.markdown

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withAnnotation
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ItalicScriptSplitTest {
    private fun labelled(text: String, uprightRanges: List<IntRange> = emptyList()): List<Pair<String, Boolean>> {
        val runs = splitItalicRuns(text, uprightRanges)
        assertValidPartition(text, runs)
        return runs.map { text.substring(it.start, it.end) to it.italic }
    }

    private fun assertValidPartition(text: String, runs: List<ItalicRun>) {
        if (text.isEmpty()) {
            assertTrue(runs.isEmpty())
            return
        }
        assertEquals(0, runs.first().start)
        assertEquals(text.length, runs.last().end)
        val rebuilt = StringBuilder()
        for (i in runs.indices) {
            val r = runs[i]
            assertTrue(r.start < r.end, "empty run $r")
            if (i > 0) {
                assertEquals(runs[i - 1].end, r.start, "gap or overlap between runs")
                assertTrue(runs[i - 1].italic != r.italic, "adjacent runs with same italicness")
            }
            // Must never split a UTF-16 surrogate pair
            if (r.start > 0) {
                assertFalse(
                    text[r.start - 1].isHighSurrogate() && text[r.start].isLowSurrogate(),
                    "split surrogate pair at ${r.start}",
                )
            }
            rebuilt.append(text.substring(r.start, r.end))
        }
        assertEquals(text, rebuilt.toString(), "plain text must be preserved verbatim")
    }

    @Test
    fun emptyAndWhitespace() {
        assertEquals(emptyList(), splitItalicRuns(""))
        assertEquals(listOf("   " to false), labelled("   "))
    }

    @Test
    fun onlyChineseAndOtherCjkScriptsStayUpright() {
        // Han, Hiragana, Katakana, Hangul, Bopomofo, full-width forms, CJK punctuation
        val samples = listOf(
            "纯中文斜体不应当倾斜。",
            "日本語のひらがなとカタカナ、全角（ＡＢＣ）と「括弧」。",
            "한국어 한글 문장입니다.",
            "ㄅㄆㄇㄈ注音符號",
            "【标题】《书名》！：；，？",
        )
        for (s in samples) {
            assertEquals(listOf(s to false), labelled(s), "expected upright for: $s")
        }
    }

    @Test
    fun onlyLatinDigitsAndAsciiPunctuationStayItalic() {
        val samples = listOf(
            "Hello, world!",
            "Version 2.0 (build 123-rc1) — don't stop.",
            "\"quoted\" and 'single' and (parens)",
            "...",
            "()",
        )
        for (s in samples) {
            assertEquals(listOf(s to true), labelled(s), "expected italic for: $s")
        }
    }

    @Test
    fun mixedChineseAndLatinSplitsCleanly() {
        assertEquals(
            listOf("中文 " to false, "English" to true, " 混合 " to false, "123" to true),
            labelled("中文 English 混合 123"),
        )
        assertEquals(
            listOf("Hello" to true, " 世界" to false),
            labelled("Hello 世界"),
        )
    }

    @Test
    fun bracketsAndQuotesFollowTextBesideThem() {
        assertEquals(listOf("(中文)" to false), labelled("(中文)"))
        assertEquals(listOf("(English)" to true), labelled("(English)"))
        assertEquals(listOf("English" to true, " (中文)" to false), labelled("English (中文)"))
        assertEquals(listOf("中文 " to false, "(English)" to true), labelled("中文 (English)"))
        assertEquals(listOf("((中文))" to false), labelled("((中文))"))
        assertEquals(listOf("([中文])" to false), labelled("([中文])"))
        assertEquals(listOf("(中文 " to false, "and English)" to true), labelled("(中文 and English)"))
        assertEquals(listOf("(English" to true, " 和中文)" to false), labelled("(English 和中文)"))

        // ASCII straight quotes & curly quotes
        assertEquals(listOf("\"中文\"" to false), labelled("\"中文\""))
        assertEquals(listOf("'中文'" to false), labelled("'中文'"))
        assertEquals(listOf("“中文”" to false), labelled("“中文”"))
        assertEquals(listOf("English" to true, " \"中文\" " to false, "end" to true), labelled("English \"中文\" end"))
        assertEquals(listOf("中文 " to false, "\"English\"" to true, " 结尾" to false), labelled("中文 \"English\" 结尾"))
        assertEquals(listOf("中文" to false, "\"English\"" to true, "结尾" to false), labelled("中文\"English\"结尾"))
        assertEquals(listOf("it's" to true, " 中文" to false), labelled("it's 中文"))
        assertEquals(listOf("中文 ()" to false), labelled("中文 ()"))
        assertEquals(listOf("() 中文" to false), labelled("() 中文"))
    }

    @Test
    fun borderPunctuationFollowsAdjacentText() {
        assertEquals(listOf("中文, " to false, "English" to true), labelled("中文, English"))
        assertEquals(listOf("English," to true, " 中文" to false), labelled("English, 中文"))
        assertEquals(listOf("中文..." to false), labelled("中文..."))
        assertEquals(listOf("English..." to true), labelled("English..."))
        assertEquals(listOf("English" to true, " (中文)!" to false), labelled("English (中文)!"))
        assertEquals(listOf("中文 " to false, "(English)!" to true), labelled("中文 (English)!"))
        assertEquals(listOf("中文 - " to false, "English" to true), labelled("中文 - English"))
        assertEquals(listOf("- 中文" to false), labelled("- 中文"))
        assertEquals(listOf("- English" to true), labelled("- English"))
    }

    @Test
    fun promptSentenceWithInlineCodeStaysUprightForCjkCodeAndBrackets() {
        val md = "*(顺手提醒两个底座待办：路由器里把 `52:54:00:00:00:01` 静态分配到 `192.168.1.6`, then restart the host。)*"
        val spans = MarkdownInline.parse(md)
        val built = buildAnnotatedString {
            for (s in spans) {
                val style = SpanStyle(
                    fontWeight = if (s.bold) FontWeight.SemiBold else null,
                    fontFamily = if (s.code) FontFamily.Monospace else null,
                )
                if (s.code) withAnnotation(CODE_TAG, "") { withStyle(style) { append(s.text) } }
                else withStyle(style) { append(s.text) }
            }
            addScriptAwareItalics(spans)
        }

        val expectedPlain = "(顺手提醒两个底座待办：路由器里把 52:54:00:00:00:01 静态分配到 192.168.1.6, then restart the host。)"
        assertEquals(expectedPlain, built.text)

        val italicSlices = built.spanStyles
            .filter { it.item.fontStyle == FontStyle.Italic }
            .map { built.text.substring(it.start, it.end) }
        assertEquals(listOf("then restart the host"), italicSlices)

        val codeSlices = built.getStringAnnotations(CODE_TAG, 0, built.length)
            .map { built.text.substring(it.start, it.end) }
        assertEquals(listOf("52:54:00:00:00:01", "192.168.1.6"), codeSlices)
    }

    @Test
    fun inlineCodeInsideItalicsAndAdjacentBracketsStayUpright() {
        val md = "*(见 `192.168.1.6`)* 和 *(`foo`)* 与 *See `bar` now*"
        val spans = MarkdownInline.parse(md)
        val built = buildAnnotatedString {
            for (s in spans) {
                if (s.code) withAnnotation(CODE_TAG, "") { append(s.text) } else append(s.text)
            }
            addScriptAwareItalics(spans)
        }
        assertEquals("(见 192.168.1.6) 和 (foo) 与 See bar now", built.text)
        val italicSlices = built.spanStyles
            .filter { it.item.fontStyle == FontStyle.Italic }
            .map { built.text.substring(it.start, it.end) }
        assertEquals(listOf("See", "now"), italicSlices)
    }

    @Test
    fun surrogatePairsExtensionBAndEmojiNeverSplit() {
        // U+20000 (CJK Unified Ideographs Extension B) = \uD840\uDC00
        val extB = "\uD840\uDC00"
        assertEquals(2, extB.length)
        assertEquals(listOf(extB to false), labelled(extB))
        assertEquals(listOf("($extB)" to false), labelled("($extB)"))
        assertEquals(
            listOf("a" to true, extB to false, "b" to true),
            labelled("a${extB}b"),
        )

        // U+1F600 (😀) = \uD83D\uDE00 and ZWJ family sequence
        val emoji = "\uD83D\uDE00"
        val family = "\uD83D\uDC68\u200D\uD83D\uDC69\u200D\uD83D\uDC67"
        assertEquals(listOf(emoji to false), labelled(emoji))
        assertEquals(
            listOf("hi" to true, " $emoji " to false, "ok" to true),
            labelled("hi $emoji ok"),
        )
        assertEquals(
            listOf("hi" to true, " $family " to false, "ok" to true),
            labelled("hi $family ok"),
        )

        // Decomposed Latin accented letter (e + U+0301) stays together in one italic run
        val decomposed = "cafe\u0301 中文"
        assertEquals(listOf("cafe\u0301" to true, " 中文" to false), labelled(decomposed))
    }

    @Test
    fun boldLinksStrikethroughAndWholeStyleThoughtHelpersPreserveFormatting() {
        val md = "***粗斜体 bold*** *[链接 link](https://example.com)* *~~删除 strike~~*"
        val spans = MarkdownInline.parse(md)
        val linkStyle = TextLinkStyles(SpanStyle(color = Color.Blue))
        val built = buildAnnotatedString {
            for (s in spans) {
                val style = SpanStyle(
                    fontWeight = if (s.bold) FontWeight.SemiBold else null,
                    textDecoration = if (s.strike) TextDecoration.LineThrough else null,
                )
                val href = s.href
                if (href != null) withLink(LinkAnnotation.Url(href, linkStyle)) { withStyle(style) { append(s.text) } }
                else withStyle(style) { append(s.text) }
            }
            addScriptAwareItalics(spans)
        }
        assertEquals("粗斜体 bold 链接 link 删除 strike", built.text)
        assertTrue(built.spanStyles.any { it.item.fontWeight == FontWeight.SemiBold && built.text.substring(it.start, it.end) == "粗斜体 bold" })
        assertTrue(built.spanStyles.any { it.item.textDecoration == TextDecoration.LineThrough && built.text.substring(it.start, it.end) == "删除 strike" })
        assertEquals(1, built.getLinkAnnotations(0, built.length).size)
        val italicSlices = built.spanStyles
            .filter { it.item.fontStyle == FontStyle.Italic }
            .map { built.text.substring(it.start, it.end) }
        assertEquals(listOf("bold", "link", "strike"), italicSlices)

        // Whole-style thought helpers (String & AnnotatedString with CODE_TAG)
        val zhThought = "先检查配置文件，再验证桌面端渲染。"
        val zhStyled = zhThought.withScriptAwareItalics()
        assertEquals(zhThought, zhStyled.text)
        assertTrue(zhStyled.spanStyles.none { it.item.fontStyle == FontStyle.Italic })

        val enThought = "Checking Skia italics (v2)."
        val enStyled = enThought.withScriptAwareItalics()
        assertEquals(enThought, enStyled.text)
        assertEquals(listOf(enThought), enStyled.spanStyles.filter { it.item.fontStyle == FontStyle.Italic }.map { enStyled.text.substring(it.start, it.end) })

        val mixedThought = buildAnnotatedString {
            append("检查 ")
            withAnnotation(CODE_TAG, "") {
                withStyle(SpanStyle(fontFamily = FontFamily.Monospace)) { append("MarkdownView.kt") }
            }
            append(" and verify (中文).")
        }.withScriptAwareItalics()
        assertEquals("检查 MarkdownView.kt and verify (中文).", mixedThought.text)
        val thoughtItalics = mixedThought.spanStyles
            .filter { it.item.fontStyle == FontStyle.Italic }
            .map { mixedThought.text.substring(it.start, it.end) }
        assertEquals(listOf("and verify"), thoughtItalics)
        assertEquals(1, mixedThought.getStringAnnotations(CODE_TAG, 0, mixedThought.length).size)
    }
}
