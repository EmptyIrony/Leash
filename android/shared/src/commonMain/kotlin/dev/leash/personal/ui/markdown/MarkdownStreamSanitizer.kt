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
        if (lastFenceCloseEnd >= 0) {
            if (lastFenceCloseEnd >= raw.length) return raw
            val tail = raw.substring(lastFenceCloseEnd)
            val sanitizedTail = sanitizeInline(tail)
            return if (sanitizedTail == tail) raw else raw.substring(0, lastFenceCloseEnd) + sanitizedTail
        }
        return sanitizeInline(raw)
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
