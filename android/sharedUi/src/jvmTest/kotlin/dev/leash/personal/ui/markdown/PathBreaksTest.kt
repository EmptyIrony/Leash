package dev.leash.personal.ui.markdown

import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.createFontFamilyResolver
import androidx.compose.ui.text.withAnnotation
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import dev.leash.personal.ui.design.LeashTypography
import kotlin.math.ceil
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Where the lines of a path in inline code end, laid out with the fonts here, in several sizes and kinds: each computer has others. */
class PathBreaksTest {
    private val measurer = TextMeasurer(createFontFamilyResolver(), Density(1f), LayoutDirection.Ltr)

    private fun message(before: String, code: String, after: String): AnnotatedString = buildAnnotatedString {
        append(before)
        withAnnotation(FILE_TAG, code) {
            withLink(LinkAnnotation.Clickable("file") {}) { withAnnotation(CODE_TAG, "") { withStyle(SpanStyle(fontFamily = FontFamily.Monospace, fontSize = 0.92.em)) { append(code) } } }
        }
        append(after)
    }

    private var style = LeashTypography.Default.reading

    private fun inEveryFont(test: () -> Unit) {
        for (family in listOf(FontFamily.Default, FontFamily.Serif, FontFamily.Monospace)) for (size in listOf(12, 14, 16, 19, 23)) {
            style = LeashTypography.Default.reading.copy(fontFamily = family, fontSize = size.sp, lineHeight = (size * 1.5).sp)
            test()
        }
    }

    private fun layout(text: AnnotatedString, width: Int) = measurer.measure(text, style, constraints = Constraints(maxWidth = width))

    /** The lines as they were written. */
    private fun lines(text: AnnotatedString, width: Int): List<String> {
        val drawn = text.withPathBreaks()
        val l = layout(drawn?.text ?: text, width)
        return (0 until l.lineCount).map { i ->
            val from = l.getLineStart(i)
            val to = l.getLineEnd(i)
            if (drawn == null) text.text.substring(from, to) else text.text.substring(drawn.written(from), drawn.written(to))
        }
    }

    private fun width(text: AnnotatedString): Float = layout(text, 100_000).let { it.getLineRight(0) }

    @Test fun aPathEndsItsLinesOnlyBehindASeparator() = inEveryFont {
        for (code in listOf(SHOWN, SHOWN.replace('\\', '/'), """C:\Program Files (x86)\Some-Long Name\发布 说明 2027-01-01.md:12""", """\\file-server\my-share\a-b-c\d-e-f.md""", """android\desktop\src\main\kotlin\dev-leash\PLAN.md""", "https://github.com/some-one/some-repo/blob/main/a-b.md", "/home/some-one/my-project/a-b.md", "../some-one/my-project/a-b.md", ".github/some-one/a-b.yml")) {
            val text = message("The installer: ", code, ", ready.")
            val from = text.text.indexOf(code)
            // what stays together: a name with its separator, the first one with the root, the last one with the comma
            val pieces = text.withPathBreaks()!!.text.text.substringAfter("installer: ").substringBefore(", ").split(Char(0x200B))
            val widest = ceil(maxOf(pieces.maxOf { width(message("", it, "")) }, width(message("", pieces.last(), ",")))).toInt() + 1
            // every width around those at which the words before the path and its first name just fit, or just do not
            for (w in (widest..widest + 120) + (widest..1100 step 20)) {
                val lines = lines(text, w)
                assertEquals(text.text, lines.joinToString(""))
                var at = 0
                for (line in lines.dropLast(1)) {
                    at += line.length
                    // its root and its first folder are on one line, so they count as one name
                    if (at <= from || at >= from + code.length ) continue
                    assertTrue("$w: $lines", text.text[at - 1] in "\\/")
                    assertTrue("$w: $lines", !text.text.substring(from, at).let { it.endsWith(":\\") || it.endsWith(":/") || it == "\\\\" || it == "/" || it == "../" })
                }
            }
        }
    }

    @Test fun thePathOfTheScreenshot() {
        val lines = lines(message("", SHOWN, ""), 800)
        assertEquals(lines.toString(), 2, lines.size)
        assertTrue(lines.toString(), lines[0].startsWith("C:\\Users\\") && lines[0].endsWith("\\") && lines[1].endsWith("Leash-0.0.21.msi"))
    }

    @Test fun aNameLongerThanTheLineStillBreaks() {
        val name = "a-very-long-name-".repeat(8) + ".md"
        val lines = lines(message("", "C:\\docs\\" + name, ""), 300)
        assertTrue(lines.toString(), lines.size > 3)
        assertTrue("its lines are full: $lines", lines.dropLast(1).all { it.length > 25 })
    }

    /** No unseen character has a width, a box of its own font or makes its line higher. */
    @Test fun nothingOfItIsSeen() {
        for (code in listOf(SHOWN, """C:\文档\发布 说明.md""")) {
            val text = message("见 ", code, " 。")
            val (written, drawn) = listOf(text, text.withPathBreaks()!!.text).map { layout(it, 100_000) }
            assertEquals(written.getLineRight(0), drawn.getLineRight(0), 0.6f)
            assertEquals(written.size.height, drawn.size.height)
            assertEquals(written.firstBaseline, drawn.firstBaseline)
        }
    }

    @Test fun otherCodeIsDrawnAsItIs() {
        for (code in listOf("npm run build", "parse(text)", """\d+\.\d+""", """\n""", """\frac{a}{b}""", "1/2", "2026/12/31", "a-b-c")) assertNull(code, message("x ", code, "").withPathBreaks())
        assertNull("prose", AnnotatedString("either/or, C:\\a\\b").withPathBreaks())
        // an escape beside a path stays whole
        val drawn = message("", """grep \d+\w src/a-b.kt""", "").withPathBreaks()!!.text.text
        assertTrue(drawn, drawn.startsWith("""grep \d+\w src"""))
    }

    /** While an answer is written, a longer path never ends a line elsewhere than the shorter one did. */
    @Test fun aGrowingPathKeepsItsLines() = inEveryFont {
        for (code in listOf(
            SHOWN, """C:\Program Files\Some Long Name\notes of today.md""", """C:\Program Files\Some Long Name\data.v2 of today.json:12""", "C:/Program Files/Some Long Name/notes of today.md",
            """C:\Program Files\Some Long Name\a-b.exe --some-flag in.txt""", """android\desktop\src\main\kotlin\dev\leash\PLAN.md""", "/home/some-one/my-project/a-b.md", "../some-one/my-project/a-b.md",
        )) {
            // a name that is longer than a line breaks anywhere, so the widths start where every name fits
            val widest = ceil(code.split('\\', '/').maxOf { width(message("", "C:\\$it\\", "")) }).toInt() + 1
            for (w in widest..widest + 420 step 20) {
                var before = emptyList<String>()
                for (n in 1..code.length) {
                    val now = lines(message("Installed: ", code.take(n), ""), w)
                    // the lines above the last one stand; the name being written may still move down to a line of its own
                    for (i in 0 until before.size - 1) assertEquals("$style $w, $n: $before $now", before[i], now.getOrNull(i))
                    before = now
                }
            }
        }
    }

    /** With every letter the whole text comes again, and only code that is new in it is looked at. */
    @Test fun whereAPathEndsIsKeptWhileTheTextIsWritten() {
        var looked = 0
        val ends = PathEnds()
        fun state(vararg codes: String) { codes.forEach { c -> ends.of(c) { looked++; c.length } }; ends.turn() }
        repeat(3) { state("a", "b") }
        assertEquals(2, looked)
        state("a", "b2")
        assertEquals(3, looked)
        state("b")
        assertEquals("what is gone is let go", 4, looked)

        val kept = PathEnds()
        val code = """C:\Program Files\Some Long Name\a.v2 of today.exe --some-flag in.txt"""
        for (n in 1..code.length) for (after in listOf("", " and", " and more")) {
            val text = message("Run ", code.take(n), after)
            assertEquals(text.withPathBreaks()?.text, text.withPathBreaks(kept)?.text)
        }
    }

    @Test fun aPathInACommand() {
        val drawn = message("", "cat /home/some-one/a-b.md", "").withPathBreaks()!!.text.text
        assertTrue(drawn, drawn.startsWith("cat \u200B/"))
        assertTrue("a slash between spaces is no path", message("x ", "a / b/c", "").withPathBreaks()!!.text.text.startsWith("x a / "))
        // the folder's name holds together, what the program is called with breaks as any words
        val call = message("", """C:\My Tools\a.exe --all in.txt""", "").withPathBreaks()!!.text.text.filterNot(::isUnseen)
        assertEquals("C:\\My\u00A0Tools\\a.exe --all in.txt", call)
    }

    @Test fun placesInTheWordsAndInWhatIsDrawnCorrespond() {
        val text = message("a ", SHOWN, " b")
        val drawn = text.withPathBreaks()!!
        val seen = drawn.text.text
        assertEquals(text.text, seen.filter { it.category != CharCategory.FORMAT })
        for (i in text.text.indices) {
            assertEquals(text.text[i], seen[drawn.drawn(i)])
            assertEquals(text.text[i], seen[drawn.drawn(i + 1, end = true) - 1])
            assertEquals(i, drawn.written(drawn.drawn(i)))
            assertEquals(i, drawn.written(drawn.drawn(i, end = true)))
        }
        assertEquals(seen.length, drawn.drawn(Int.MAX_VALUE))
        assertEquals(text.length, drawn.written(seen.length))
        // the code, its link and its path are still one piece, and the path is the written one
        val code = drawn.text.getStringAnnotations(CODE_TAG, 0, seen.length).single()
        assertEquals("C", seen.substring(code.start, code.start + 1))
        assertEquals("i", seen.substring(code.end - 1, code.end))
        assertEquals(SHOWN, drawn.text.getStringAnnotations(FILE_TAG, 0, seen.length).single().item)
        assertEquals(code.start to code.end, drawn.text.getLinkAnnotations(0, seen.length).single().let { it.start to it.end })
    }

    private companion object {
        const val SHOWN = """C:\Users\AlexDoe12\workspace\Leash\android\desktop\build\compose\binaries\main\msi\Leash-0.0.21.msi"""
    }
}