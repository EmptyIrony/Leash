package dev.leash.personal.ui.markdown

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A table while its answer streams: which rows show (parser, sanitizer) and how wide its columns are ([TableColumnPlan]). */
class StreamedTableTest {
    private val doc = """
        Intro **text** with `code`.

        | Name | What | Count |
        |:-----|------|------:|
        | `a\|b` | **bold** and `x | y` | 1 |
        | 2**3 | [docs](https://example.com/a) | 1,048 |
        | 中文 | half * star | - |

        After the table.
    """.trimIndent()

    private fun live(text: String) = MarkdownParser.parse(MarkdownStreamSanitizer.sanitizeDocument(text), streaming = true)

    @Test fun characterByCharacterATableOnlyGainsRowsAndPipesNeverShow() {
        val cache = StreamingMarkdownCache()
        val final = MarkdownParser.parse(doc).filterIsInstance<Block.Table>().single()
        var rows = 0
        var seen = false
        for (n in 1..doc.length) {
            val blocks = cache.parse(MarkdownStreamSanitizer.sanitizeDocument(doc.substring(0, n)), live = true)
            for (b in blocks) if (b is Block.Paragraph) {
                assertFalse("raw pipes after $n characters: ${b.text}", b.text.contains("|"))
                assertTrue("stray markers after $n characters: ${b.text}", b.text.any { it.isLetter() })
            }
            val table = blocks.filterIsInstance<Block.Table>().singleOrNull()
            if (table == null) { assertFalse("the table disappeared after $n characters", seen); continue }
            seen = true
            assertTrue("a table without rows after $n characters", table.rows.isNotEmpty())
            assertTrue("a row disappeared after $n characters", table.rows.size >= rows)
            assertEquals("rows change after they show ($n characters)", final.rows.take(table.rows.size), table.rows)
            assertEquals(final.align, table.align)
            rows = table.rows.size
        }
        assertEquals(final.rows.size, rows)
        assertEquals(MarkdownParser.parse(doc), cache.parse(doc, live = false))
    }

    @Test fun aRowShowsWithItsLastCellAndExtraTextDoesNotTakeItBack() {
        val head = "| A | B |\n|---|---|\n| 1 | 2 |\n"
        fun rows(tail: String) = (live(head + tail).single() as Block.Table).rows.size
        for (half in listOf("", "|", "| 3", "| 3 |", "| 3 | 4", "| 3 | `4 |", "| 3 | 4 \\|")) assertEquals("'$half'", 1, rows(half))
        for (whole in listOf("| 3 | 4 |", "| 3 | 4 | ", "| 3 | 4 | 5", "| 3 | 4 |\n", "| 3\n")) assertEquals("'$whole'", 2, rows(whole))
    }

    @Test fun theHeaderWaitsForTheFirstRowButNotForever() {
        for (text in listOf("| A | B |", "| A | B |\n", "| A | B |\n|--", "| A | B |\n|---|:", "| A | B |\n|---|---|", "| A | B |\n|---|---|\n", "| A | B |\n|---|---|\n| 1")) {
            assertEquals(text, listOf(Block.Paragraph("Intro")), live("Intro\n\n$text"))
        }
        // no row follows: the table is over, or the answer is
        assertEquals(2, live("| A | B |\n|---|---|\n\nText").size)
        assertTrue(MarkdownParser.parse("| A | B |\n|---|---|").single() is Block.Table)
        // a line that only starts like a table
        assertEquals(listOf(Block.Paragraph("|x| is the absolute value\nof x")), live("|x| is the absolute value\nof x"))
    }

    @Test fun imagesNamedInATableWaitForItsEnd() {
        val table = "| A | File |\n|---|---|\n| 1 | `out/a.png` |\n| 2 | b |"
        assertEquals(1, live(table).size)
        assertEquals(3, live("$table\n\nText").size)
        assertEquals(2, MarkdownParser.parse(table).size)
    }

    @Test fun theSoftEdgeStaysWithTheTextAboveHeldLines() {
        assertEquals(5, MarkdownParser.endBeforeHeldTable("Intro\n\n| A | B"))
        assertEquals(5, MarkdownParser.endBeforeHeldTable("Intro\n\n| A | B |\n|---"))
        assertEquals(0, MarkdownParser.endBeforeHeldTable("| A"))
        for (text in listOf("", "Intro", "Intro\n\n", "| A |\nText")) assertEquals(text.length, MarkdownParser.endBeforeHeldTable(text))
    }

    private fun table(vararg rows: List<String>) = Block.Table(listOf("Name", "Notes", "N"), rows.toList(), listOf(0, 0, 0))

    @Test fun aFinishedTableSharesTheWidthByItsLongestCells() {
        val c = TableColumns.of(table(listOf("ab", "x".repeat(20), "12"), listOf("abc", "x".repeat(100), "1,048")))
        assertEquals(listOf(64, 260, 68), c.widths)
        assertEquals(listOf(false, false, true), c.numeric)
        assertEquals(784f, c.fit(784f).sum(), 0.01f)
        assertEquals("too wide: as asked for", listOf(64f, 260f, 68f), c.fit(300f))
        assertEquals("drawn as a whole", c, TableColumnPlan().columns(table(listOf("ab", "x".repeat(20), "12"), listOf("abc", "x".repeat(100), "1,048")), 784f))
    }

    @Test fun columnsStayWhileRowsFollow() {
        val rows = listOf(
            listOf("shared", "协议与状态 core logic", "661"),
            listOf("sharedUi", "Compose 组件，聊天与 Markdown 渲染", "31"),
            listOf("a longer name", "short", "n/a"),
            listOf("x", "the end, with a somewhat longer remark to wrap", ""),
        )
        val plan = TableColumnPlan()
        val first = plan.columns(table(rows[0]), 750f)
        for (n in 2..rows.size) assertEquals(first, plan.columns(table(*rows.take(n).toTypedArray()), 750f))
        assertEquals("the same rows again", first, plan.columns(table(*rows.toTypedArray()), 750f))
        assertEquals("another table", TableColumns.of(table(rows[1])), plan.columns(table(rows[1]), 750f))
    }

    @Test fun aRowMuchTallerThanNeededSetsTheColumnsOnce() {
        val plan = TableColumnPlan()
        val short = listOf("a", "b", "1")
        val long = listOf("name", "a long explanation ".repeat(14), "2")
        val first = plan.columns(table(short), 600f)
        val second = plan.columns(table(short, long), 600f)
        assertTrue(second.widths[1] > first.widths[1])
        assertEquals("left and right stay", first.numeric, second.numeric)
        assertEquals(second, plan.columns(table(short, long, long), 600f))
    }
}
