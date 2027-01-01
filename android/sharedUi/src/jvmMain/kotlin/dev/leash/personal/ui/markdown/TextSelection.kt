package dev.leash.personal.ui.markdown

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.text.TextRange

/** The rows of a list of messages, top to bottom. [blocks] of a row are only asked for when they are copied. */
class TranscriptRows(
    val count: Int,
    private val key: (index: Int) -> Any,
    val blocks: (index: Int, unfolded: Boolean) -> List<MessageBlocks>,
) {
    private val places by lazy(LazyThreadSafetyMode.NONE) {
        HashMap<Any, Int>(count * 2).also { for (i in 0 until count) it[key(i)] = i }
    }

    fun key(index: Int): Any = key.invoke(index)
    fun indexOf(key: Any): Int? = places[key]
}

/** A text in the conversation: a row of the list, a message in it and a block of that message. */
internal data class TextPlace(val row: Any, val message: Int, val block: Long)

internal data class TextPoint(val place: TextPlace, val offset: Int)

/** From [start] to [end], in reading order; nothing is selected where both are the same. */
internal data class TextPart(val start: TextPoint, val end: TextPoint)

/** What is selected in a list of messages, also in rows that are not on screen. */
internal class TextSelection(rows: TranscriptRows) {
    /** The newest rows. A selection that starts or ends in a row that is gone (a turn's messages folded into one row) ends. */
    var rows: TranscriptRows = rows
        set(value) {
            if (field === value) return
            field = value
            val p = part ?: return
            if (value.indexOf(p.start.place.row) == null || value.indexOf(p.end.place.row) == null) forget()
        }

    var part: TextPart? by mutableStateOf(null)
        private set

    /** What the press took (nothing, a word, a paragraph); a drag and a Shift+click go from there. */
    private var anchor: TextPart? = null

    /** The texts on screen, each told when the selection changes. */
    val drawn = LinkedHashSet<DrawnText>()

    /** Rows that show what they usually fold away. */
    val unfolded = HashSet<Any>()

    val any: Boolean get() = part?.let { it.start != it.end } == true
    val anchored: Boolean get() = anchor?.let { rows.indexOf(it.start.place.row) != null } == true

    fun start(unit: TextPart) {
        anchor = unit
        show(unit)
    }

    /** From what the press took to [unit], whichever comes first. */
    fun extend(unit: TextPart) {
        val from = anchor?.takeIf { anchored } ?: return start(unit)
        show(TextPart(minOf(from.start, unit.start, order), maxOf(from.end, unit.end, order)))
    }

    /** All loaded messages. */
    fun selectAll() {
        fun end(indexes: IntProgression, last: Boolean): TextPoint? {
            for (i in indexes) {
                val message = blocks(i).let { m -> if (last) m.lastOrNull { it.blocks.isNotEmpty() } else m.firstOrNull { it.blocks.isNotEmpty() } } ?: continue
                val block = if (last) message.blocks.last() else message.blocks.first()
                return TextPoint(TextPlace(rows.key(i), message.number, block.index), if (last) block.text.length else 0)
            }
            return null
        }
        start(TextPart(end(0 until rows.count, last = false) ?: return, end(rows.count - 1 downTo 0, last = true) ?: return))
    }

    /** Ends the selection; a Shift+click still goes from the last press. */
    fun clear() = show(null)

    private fun forget() {
        anchor = null
        show(null)
    }

    private fun show(new: TextPart?) {
        if (part == new) return
        part = new
        drawn.forEach { it.selectionChanged() }
    }

    private val order = Comparator<TextPoint> { a, b -> compare(a.place, b.place).takeIf { it != 0 } ?: a.offset.compareTo(b.offset) }

    private fun compare(a: TextPlace, b: TextPlace): Int = when {
        a.row != b.row -> (rows.indexOf(a.row) ?: -1).compareTo(rows.indexOf(b.row) ?: -1)
        a.message != b.message -> a.message.compareTo(b.message)
        else -> a.block.compareTo(b.block)
    }

    operator fun contains(point: TextPoint): Boolean {
        val p = part?.takeIf { any } ?: return false
        return order.compare(p.start, point) <= 0 && order.compare(point, p.end) <= 0
    }

    /** What is selected of the text at [place]: null for nothing, an end of [Int.MAX_VALUE] for all the rest of it. */
    fun of(place: TextPlace): TextRange? {
        val p = part?.takeIf { any } ?: return null
        if (rows.indexOf(place.row) == null) return null
        val after = compare(place, p.start.place)
        val before = compare(place, p.end.place)
        if (after < 0 || before > 0) return null
        val from = if (after == 0) p.start.offset else 0
        val to = if (before == 0) p.end.offset else Int.MAX_VALUE
        return if (from < to) TextRange(from, to) else null
    }

    /** The text at [place] changed. A selection keeps its ends while the words before them stay (an answer that grows). */
    fun textChanged(place: TextPlace, old: String, new: String) {
        val p = part ?: return
        for (end in listOf(p.start, p.end)) if (end.place == place && !new.startsWith(old.take(end.offset))) return forget()
    }

    private fun blocks(row: Int) = rows.blocks(row, rows.key(row) in unfolded)

    /** The selection as plain text, messages and their blocks apart; null when there are no words in it. */
    fun text(): String? {
        val p = part?.takeIf { any } ?: return null
        val first = rows.indexOf(p.start.place.row) ?: return null
        val last = rows.indexOf(p.end.place.row) ?: return null
        val out = StringBuilder()
        for (i in first..last) for (message in blocks(i)) {
            var above: BlockKind? = null
            for (b in message.blocks) {
                val range = of(TextPlace(rows.key(i), message.number, b.index)) ?: continue
                val words = b.text.substring(range.start.coerceAtMost(b.text.length), range.end.coerceAtMost(b.text.length))
                if (words.isEmpty()) continue
                if (out.isNotEmpty()) out.append(above?.let { blockSeparator(it, b.kind) } ?: "\n\n")
                out.append(words)
                above = b.kind
            }
        }
        return out.toString().ifEmpty { null }
    }
}

internal interface DrawnText {
    fun selectionChanged()
}
