package dev.leash.personal.ui.markdown

import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.buildAnnotatedString

// A line may end after any "/" and never at a "\", so a path from Windows was broken behind its drive ("C:") and then in the middle
// of a name. Compose has no say in where a line ends, except by characters that are not seen: inline code is drawn with them, and
// everything beside the drawing (the selection, copied text, links) keeps the text as it was written.

private const val MAY_BREAK = '\u200B'   // zero width space
private const val NO_BREAK = '\u2060'    // word joiner
private const val FIXED_SPACE = '\u00A0'

internal fun isUnseen(c: Char) = c == MAY_BREAK || c == NO_BREAK

/** [text] with unseen characters, and how places in it and in the words that were written correspond. */
class DrawnWords internal constructor(val text: AnnotatedString, private val words: Int, private val marks: IntArray) {
    /** Where the written place [offset] is in the drawn text: in front of an unseen character there as the [end] of something, else behind it. */
    fun drawn(offset: Int, end: Boolean = false): Int = if (offset > words) text.length else offset + count { marks[it] < offset || !end && marks[it] == offset }

    /** The written place for [offset] in the drawn text. */
    fun written(offset: Int): Int = offset - count { marks[it] + it < offset }

    /** How many marks [before] holds for; they are in order. */
    private inline fun count(before: (Int) -> Boolean): Int {
        var low = 0
        var high = marks.size
        while (low < high) {
            val mid = (low + high) / 2
            if (before(mid)) low = mid + 1 else high = mid
        }
        return low
    }
}

/**
 * Where the paths end in the inline code of one text, kept for the next state of it: while it is written all of it comes again with
 * every few letters, and in a long command the end takes about a millisecond to find.
 */
internal class PathEnds {
    private var last = emptyMap<String, Int>()
    private var now = HashMap<String, Int>()

    fun of(code: String, find: (String) -> Int): Int = now.getOrPut(code) { last[code] ?: find(code) }

    /** The text is through: what is no longer in it is let go. */
    fun turn() {
        last = now
        now = HashMap()
    }
}

/** The text with its inline code broken at the separators of a path and nowhere else; null when none of it has any. */
internal fun AnnotatedString.withPathBreaks(ends: PathEnds = PathEnds()): DrawnWords? {
    val code = getStringAnnotations(CODE_TAG, 0, length)
    if (code.isEmpty()) return null
    val chars = StringBuilder()
    val marks = ArrayList<Int>()
    var at = 0
    for (c in code.sortedBy { it.start }) {
        if (c.start < at) continue
        chars.append(text, at, c.start)
        val span = text.substring(c.start, c.end)
        val breaks = PathBreaks.of(span, behindSpace = c.start > 0 && text[c.start - 1].isWhitespace(), ends)
        for (i in span.indices) {
            breaks?.before(i)?.let {
                marks += c.start + i
                chars.append(it)
            }
            chars.append(if (breaks != null && i < breaks.pathEnd && span[i] == ' ') FIXED_SPACE else span[i])
        }
        at = c.end
    }
    ends.turn()
    if (marks.isEmpty()) return null
    chars.append(text, at, length)
    val places = DrawnWords(AnnotatedString(chars.toString()), length, marks.toIntArray())
    fun end(offset: Int) = places.drawn(offset, end = true)
    val source = this
    val drawn = buildAnnotatedString {
        append(places.text)
        for (s in source.spanStyles) addStyle(s.item, places.drawn(s.start), end(s.end))
        for (s in source.paragraphStyles) addStyle(s.item, places.drawn(s.start), end(s.end))
        for (s in source.getStringAnnotations(0, source.length)) addStringAnnotation(s.tag, s.item, places.drawn(s.start), end(s.end))
        for (l in source.getLinkAnnotations(0, source.length)) when (val link = l.item) {
            is LinkAnnotation.Url -> addLink(link, places.drawn(l.start), end(l.end))
            is LinkAnnotation.Clickable -> addLink(link, places.drawn(l.start), end(l.end))
        }
    }
    return DrawnWords(drawn, length, marks.toIntArray())
}

/**
 * Where a line may end in inline code that holds a path: behind its separators, but not in a name and not behind the root. The
 * spaces before [pathEnd] are in names.
 */
private class PathBreaks(private val marks: CharArray, val pathEnd: Int) {
    /** The unseen character in front of the letter at [index]. */
    fun before(index: Int): Char? = marks[index].takeIf { it != NONE }

    companion object {
        private const val NONE = '\u0000'
        private const val LONGEST_PATH = 300   // of MarkdownImages.filePath
        private val space = Regex("\\s+")
        private val optionBegins = Regex("\\s--?$")

        /** [behindSpace]: whether a space stands in front of the code. */
        fun of(code: String, behindSpace: Boolean, ends: PathEnds): PathBreaks? {
            if ('/' !in code && '\\' !in code) return null
            val marks = CharArray(code.length) { NONE }
            val from = code.length - code.trimStart().length
            val pathEnd = ends.of(code, ::pathEnd)
            var at = from
            for (gap in space.findAll(code, maxOf(from, pathEnd))) {
                word(code, at, gap.range.first, marks, behindSpace)
                at = gap.range.last + 1
            }
            word(code, at, code.length, marks, behindSpace)
            return PathBreaks(marks, pathEnd)
        }

        /**
         * Where the path that [code] starts with ends, when its names may have spaces. While it is written it is no path for a letter
         * or two ("C:\My Files\a." on the way to "a.md"): what was one before stays one, or its spaces would let lines end there
         * again and words would jump back up.
         */
        private fun pathEnd(code: String): Int {
            // only a path on Windows has spaces
            if (code.none { it.isWhitespace() } || '\\' !in code && !drive.containsMatchIn(code)) return 0
            return (minOf(code.length, LONGEST_PATH) downTo 1).firstOrNull { end ->
                !code[end - 1].isWhitespace() && !optionBegins.containsMatchIn(code.substring(0, end)) && MarkdownImages.filePath(code.substring(0, end)) != null
            } ?: 0
        }

        private fun word(code: String, start: Int, end: Int, marks: CharArray, behindSpace: Boolean) {
            val word = code.substring(start, end)
            val backslash = separatesWithBackslash(word)
            fun separates(c: Char) = c == '/' || c == '\\' && backslash
            // a fraction or a date
            if (word.none(::separates) || word.all { it.isDigit() || it == '/' }) return
            // by itself no line ends between a space and "/" or ".": the path would hang on the word before it
            if (word[0] in "/." && (start > 0 || behindSpace)) marks[start] = MAY_BREAK
            var name = 0   // where the last name began
            for (i in 1 until word.length) {
                val before = word[i - 1]
                val c = word[i]
                if (separates(before) && !separates(c)) {
                    val step = word.substring(name, i).trimEnd('/', '\\')
                    name = i
                    // C:\, https://, \\server, ~/ and ../ stay with what follows
                    if (!isRoot(step)) {
                        marks[start + i] = MAY_BREAK
                        continue
                    }
                }
                if (!(staysAnyway(before) && staysAnyway(c)) && !joins(before, c)) marks[start + i] = NO_BREAK
            }
        }

        private fun isRoot(step: String) = step.endsWith(':') || step.all { it in "./\\~\"'([<=" }

        /** Letters, digits and dots are never parted, whatever stands beside them. */
        private fun staysAnyway(c: Char) = c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c == '.' || c == '_'

        /** Parts of one character that is seen. */
        private fun joins(a: Char, b: Char) = a.isHighSurrogate() && b.isLowSurrogate() || a == '\u200D' || b == '\u200D' ||
            b in '\uFE00'..'\uFE0F' || b.category.let { it == CharCategory.NON_SPACING_MARK || it == CharCategory.ENCLOSING_MARK || it == CharCategory.COMBINING_SPACING_MARK }

        /** Whether "\" stands between names here. It may also escape the letter behind it, and is no place for a line to end then. */
        private fun separatesWithBackslash(word: String): Boolean {
            if ('\\' !in word) return false
            if (drive.containsMatchIn(word) || server.containsMatchIn(word)) return true
            return word.none { it in "*+?^{}|" } && word.indices.all { i ->
                word[i] != '\\' || i > 0 && isInName(word[i - 1]) && (i == word.lastIndex || isInName(word[i + 1]))
            }
        }

        private val drive = Regex("(?:^|[^A-Za-z])[A-Za-z]:[/\\\\]")
        private val server = Regex("^[\"'(]*\\\\\\\\[A-Za-z0-9][A-Za-z0-9.$-]+\\\\[A-Za-z0-9]")
        private fun isInName(c: Char) = c.isLetterOrDigit() || c in "_-.$~%()[]@#&" || c.isSurrogate()
    }
}
