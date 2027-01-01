package dev.leash.personal.ui.markdown

import kotlin.math.ceil

/** A table's columns: the width in dp each one asks for ([fit] stretches them to the room there is), and whether it holds numbers. */
data class TableColumns(val widths: List<Int>, val numeric: List<Boolean>) {
    /** The widths as drawn in [room] dp: stretched to fill it when they fit, as asked for (scrolling sideways) when not. */
    fun fit(room: Float): List<Float> {
        val total = widths.sum().toFloat()
        val scale = if (total > 0f && total < room) room / total else 1f
        return widths.map { it * scale }
    }

    companion object {
        /** The columns of a table that is there as a whole: by the longest cell, numbers to the right. */
        fun of(t: Block.Table): TableColumns = TableColumns(
            widths = t.header.indices.map { col ->
                val longest = maxOf(t.header[col].length, t.rows.maxOfOrNull { it.cell(col).length } ?: 0)
                (longest * 8 + 28).coerceIn(64, 260)
            },
            numeric = t.header.indices.map { col ->
                t.align.getOrElse(col) { 0 } == 0 && t.rows.isNotEmpty() && t.rows.all { r ->
                    r.cell(col).trim().let { it.isNotEmpty() && it.all { ch -> ch.isDigit() || ch in ".,%+-−kMB " } }
                }
            },
        )
    }
}

/**
 * Keeps a table's columns still while its rows stream in. The columns are set when the table first shows (a streamed one shows
 * with its first row, a finished one with all of them) and rows that follow use them as they are: sharing the width anew for
 * every longer cell moved all columns and wrapped the rows above again. The exception is a row that would become
 * [STEP_LINES] lines taller than necessary, because the first row said too little about its column: the columns are then set
 * once more by all rows so far. A column never changes between left and right.
 *
 * The end of the stream changes nothing, so the table does not move there; drawn anew later it gets the columns of a
 * finished table. One plan belongs to one table on screen.
 */
class TableColumnPlan {
    private var table: Block.Table? = null
    private var columns: TableColumns? = null

    /** The columns for [t] in a table [room] dp wide. */
    fun columns(t: Block.Table, room: Float): TableColumns {
        val before = table
        val current = columns
        val next = if (before != null && current != null && t.continues(before)) following(current, before, t, room) else TableColumns.of(t)
        table = t
        columns = next
        return next
    }

    private fun Block.Table.continues(before: Block.Table) =
        header == before.header && align == before.align && rows.size >= before.rows.size

    private fun following(current: TableColumns, before: Block.Table, t: Block.Table, room: Float): TableColumns {
        val added = t.rows.drop(before.rows.size)
        if (added.isEmpty()) return current
        val wanted = TableColumns.of(t)
        if (wanted.widths == current.widths) return current
        val now = current.fit(room)
        val then = wanted.fit(room)
        if (added.none { lines(it, now) - lines(it, then) >= STEP_LINES }) return current
        // rows above may get shorter: only together with a row that is taller than what they lose, or the message would shrink
        val shown = listOf(t.header) + before.rows
        val shownLines = shown.sumOf { lines(it, now) }
        val nextLines = (shown + added).sumOf { lines(it, then) }
        return if (nextLines > shownLines + 1) current.copy(widths = wanted.widths) else current
    }

    /** About how many lines a row takes at these widths. */
    private fun lines(row: List<String>, widths: List<Float>): Int = widths.withIndex().maxOfOrNull { (col, width) ->
        val text = MarkdownInline.parse(row.cell(col)).sumOf { span -> span.text.sumOf { if (isWide(it.code)) WIDE_DP else NARROW_DP } }
        ceil(text / (width - CELL_PADDING_DP).coerceAtLeast(WIDE_DP.toFloat())).toInt().coerceAtLeast(1)
    } ?: 1

    /** Chinese, Japanese and Korean characters and their punctuation take a full square. */
    private fun isWide(code: Int) = code in 0x1100..0x115F || code in 0x2E80..0xD7A3 || code in 0xF900..0xFAFF || code in 0xFF00..0xFF60

    private companion object {
        const val STEP_LINES = 3
        const val CELL_PADDING_DP = 24f
        const val WIDE_DP = 14
        const val NARROW_DP = 7
    }
}

private fun List<String>.cell(col: Int): String = getOrNull(col) ?: ""
