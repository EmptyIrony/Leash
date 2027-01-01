package dev.leash.personal.ui.markdown

/**
 * Sanitizes in-progress streaming markdown so unclosed inline emphasis/code markers and partial code fences
 * never flash raw syntax mid-stream (ported from iOS `MarkdownStreamSanitizer.swift`).
 */
object MarkdownStreamSanitizer {
    /**
     * Auto-closes unclosed inline code (`), bold (**), italic (*), and strikethrough (~~) markers
     * and strips dangling trailing syntax characters on the active streaming line.
     */
    fun sanitizeInline(raw: String): String {
        if (raw.isEmpty()) return raw
        var s = raw
        // Strip dangling incomplete escape or unstarted delimiter at the very end
        while (s.endsWith("\\")) s = s.dropLast(1)

        // Balance inline backticks (ignore fenced blocks)
        var inCode = false
        var i = 0
        while (i < s.length) {
            if (s[i] == '`') inCode = !inCode
            i++
        }
        if (inCode) return "$s`"

        // Balance ** (bold) and ~~ (strike) on the final paragraph
        val lastBreak = s.lastIndexOf("\n\n")
        val tail = if (lastBreak >= 0) s.substring(lastBreak + 2) else s
        val boldCount = countOccurrences(tail, "**")
        val strikeCount = countOccurrences(tail, "~~")
        val sb = StringBuilder(s)
        if (boldCount % 2 == 1) {
            if (s.endsWith("**")) sb.setLength(sb.length - 2) else sb.append("**")
        }
        if (strikeCount % 2 == 1) {
            if (sb.endsWith("~~")) sb.setLength(sb.length - 2) else sb.append("~~")
        }
        // Single dangling * at very end (after removing **)
        if (sb.endsWith("*") && !sb.endsWith("**") && (sb.length < 2 || sb[sb.length - 2] != ' ')) {
            val singleStars = countSingleStars(if (lastBreak >= 0) sb.substring(lastBreak + 2) else sb.toString())
            if (singleStars % 2 == 1) sb.setLength(sb.length - 1)
        }
        return sb.toString()
    }

    /**
     * Sanitizes a full streaming markdown document: holds an open code fence header until its first body line arrives,
     * and applies [sanitizeInline] to the trailing text outside code fences.
     */
    fun sanitizeDocument(raw: String): String {
        if (raw.isEmpty()) return raw
        var openFence: CodeFence? = null
        var fenceOpenLineStart = -1
        var lastFenceCloseEnd = -1
        var lineStart = 0
        while (lineStart <= raw.length) {
            val nl = raw.indexOf('\n', lineStart)
            val lineEnd = if (nl >= 0) nl else raw.length
            val nextFence = CodeFence.update(openFence, raw, lineStart, lineEnd)
            if (openFence == null && nextFence != null) {
                fenceOpenLineStart = lineStart
            } else if (openFence != null && nextFence == null) {
                fenceOpenLineStart = -1
                lastFenceCloseEnd = if (nl >= 0) nl + 1 else raw.length
            }
            openFence = nextFence
            if (nl < 0) break
            lineStart = nl + 1
        }
        if (openFence != null) {
            // Hide a brand-new fence line with zero content yet so it doesn't flash empty
            if (fenceOpenLineStart == lineStart) {
                return if (fenceOpenLineStart == 0) "" else raw.substring(0, fenceOpenLineStart - 1)
            }
            return raw
        }
        // The parser holds back an unfinished table line, so nothing is closed in one. A lone marker in a cell (2**3) must
        // not count for the text below the table either: its closing marker would show there as a line of its own.
        val from = endOfLastTableLine(raw, lastFenceCloseEnd.coerceAtLeast(0))
        if (from >= raw.length) return raw
        if (from == 0) return sanitizeInline(raw)
        val tail = raw.substring(from)
        val sanitizedTail = sanitizeInline(tail)
        return if (sanitizedTail == tail) raw else raw.substring(0, from) + sanitizedTail
    }

    /** The index after the last line from [from] on that starts with a pipe, its line break included; [from] when there is none. */
    private fun endOfLastTableLine(text: String, from: Int): Int {
        var end = from
        var lineStart = from
        while (lineStart < text.length) {
            val nl = text.indexOf('\n', lineStart)
            val next = if (nl >= 0) nl + 1 else text.length
            var at = lineStart
            while (at < next && text[at].isWhitespace()) at++
            if (at < next && text[at] == '|') end = next
            lineStart = next
        }
        return end
    }

    private fun countOccurrences(text: String, token: String): Int {
        var count = 0
        var idx = text.indexOf(token)
        while (idx >= 0) {
            count++
            idx = text.indexOf(token, idx + token.length)
        }
        return count
    }

    private fun countSingleStars(text: String): Int {
        var count = 0
        var i = 0
        while (i < text.length) {
            if (text[i] == '*') {
                if (i + 1 < text.length && text[i + 1] == '*') {
                    i += 2
                    continue
                }
                count++
            }
            i++
        }
        return count
    }
}
