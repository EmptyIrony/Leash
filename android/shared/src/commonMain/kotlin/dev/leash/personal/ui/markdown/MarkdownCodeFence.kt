package dev.leash.personal.ui.markdown

/**
 * CommonMark fenced code block opener/closer matching, shared by [MarkdownParser],
 * [MarkdownStreamSanitizer], and [dev.leash.personal.core.ThoughtTranslatorText] so all
 * block parsers and streaming splitters agree on fence boundaries.
 *
 * Rules (CommonMark §4.5, keeping arbitrary leading indentation so fences inside lists work):
 * - Opening fence: any leading whitespace, then at least 3 backticks (`` ` ``) or 3 tildes (`~`),
 *   followed by an optional info string. For backtick fences, the info string may not contain any
 *   backtick characters (so inline ```` ```code``` ```` is not an opener). [lang] is the first
 *   whitespace-delimited word of the info string, or `""` when absent.
 * - Closing fence: any leading whitespace, then at least [length] repetitions of [char],
 *   followed only by whitespace until the end of the line.
 */
data class CodeFence(
    val char: Char,
    val length: Int,
    val lang: String,
) {
    /** True when `line[start until end]` closes this opening fence. */
    fun isClosedBy(line: CharSequence, start: Int = 0, end: Int = line.length): Boolean {
        var i = start
        while (i < end && line[i].isWhitespace()) i++
        if (i >= end || line[i] != char) return false
        var j = i
        while (j < end && line[j] == char) j++
        if (j - i < length) return false
        while (j < end) {
            if (!line[j].isWhitespace()) return false
            j++
        }
        return true
    }

    companion object {
        /** Parses a fenced code block opener from `line[start until end]`, or returns null. */
        fun parseOpening(line: CharSequence, start: Int = 0, end: Int = line.length): CodeFence? {
            var i = start
            while (i < end && line[i].isWhitespace()) i++
            if (i >= end) return null
            val ch = line[i]
            if (ch != '`' && ch != '~') return null
            var j = i
            while (j < end && line[j] == ch) j++
            val len = j - i
            if (len < 3) return null
            if (ch == '`') {
                for (k in j until end) {
                    if (line[k] == '`') return null
                }
            }
            var infoStart = j
            while (infoStart < end && line[infoStart].isWhitespace()) infoStart++
            var langEnd = infoStart
            while (langEnd < end && !line[langEnd].isWhitespace()) langEnd++
            val lang = if (langEnd > infoStart) line.subSequence(infoStart, langEnd).toString() else ""
            return CodeFence(char = ch, length = len, lang = lang)
        }

        /**
         * Advances fence state across a single line (`line[start until end]`):
         * - Outside a fence (`current == null`): returns the new [CodeFence] if the line opens one, else null.
         * - Inside a fence (`current != null`): returns null if the line closes [current], else [current].
         */
        fun update(current: CodeFence?, line: CharSequence, start: Int = 0, end: Int = line.length): CodeFence? =
            if (current == null) parseOpening(line, start, end)
            else if (current.isClosedBy(line, start, end)) null
            else current
    }
}
