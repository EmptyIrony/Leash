package dev.leash.personal.ui.markdown

import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle

/**
 * One contiguous UTF-16 slice of a string inside an italic context: [start] inclusive, [end] exclusive.
 * [italic] is `false` for upright runs (CJK, emoji, inline code, and neighbouring punctuation) and `true` for runs
 * that keep the font's real italic (Latin, digits, and their punctuation).
 */
data class ItalicRun(val start: Int, val end: Int, val italic: Boolean)

private enum class CharKind {
    UPRIGHT,
    ITALIC,
    OPEN,
    CLOSE,
    NEUTRAL,
    ATTACH_PREV,
    SPACE,
}

/**
 * Splits [text] into maximal contiguous upright and italic UTF-16 ranges so Skia never synthesizes slanted CJK glyphs.
 *
 * - CJK (Han including Extensions A–I, Kana, Hangul, Bopomofo, full-width/half-width forms, CJK punctuation) and emoji
 *   stay upright.
 * - Any UTF-16 index inside [uprightRanges] (such as inline code) stays upright.
 * - Latin letters, digits, and other italic-capable scripts keep real italics.
 * - Opening brackets and quotes look inward (forward) to follow the text inside them; closing brackets and quotes look
 *   inward (backward), so no slanted bracket stands next to upright Chinese.
 * - Neutral punctuation attaches to its adjacent text; surrogate pairs and combining/ZWJ sequences are never split.
 */
fun splitItalicRuns(text: String, uprightRanges: List<IntRange> = emptyList()): List<ItalicRun> {
    if (text.isEmpty()) return emptyList()

    val sortedUpright = if (uprightRanges.isEmpty()) {
        emptyList()
    } else {
        uprightRanges.filterNot { it.isEmpty() }.sortedBy { it.first }
    }

    // Pass 1: tokenize by Unicode code points (UTF-16 surrogate pairs stay intact).
    val starts = IntArray(text.length)
    val ends = IntArray(text.length)
    val cps = IntArray(text.length)
    val kinds = arrayOfNulls<CharKind>(text.length)
    var count = 0
    var rangeIdx = 0
    var i = 0
    while (i < text.length) {
        val cp = codePointAt(text, i)
        val charCount = if (cp > 0xFFFF) 2 else 1
        while (rangeIdx < sortedUpright.size && sortedUpright[rangeIdx].last < i) rangeIdx++
        val inUprightRange = rangeIdx < sortedUpright.size && i >= sortedUpright[rangeIdx].first && i <= sortedUpright[rangeIdx].last
        starts[count] = i
        ends[count] = i + charCount
        cps[count] = cp
        kinds[count] = if (inUprightRange) CharKind.UPRIGHT else baseKind(cp)
        count++
        i += charCount
    }

    // Pass 2: disambiguate symmetric ASCII quotes ('"' and '\'') into OPEN, CLOSE, or NEUTRAL (apostrophe).
    var doubleQuoteOpen = false
    var singleQuoteOpen = false
    for (k in 0 until count) {
        if (kinds[k] != CharKind.NEUTRAL) continue
        val cp = cps[k]
        if (cp != '"'.code && cp != '\''.code) continue
        val prevKind = if (k > 0) kinds[k - 1] else null
        val nextKind = if (k + 1 < count) kinds[k + 1] else null
        // Apostrophe inside a Latin/digit word (e.g. "don't", "it's"): keep neutral (resolves to italic) without toggling.
        if (cp == '\''.code && prevKind == CharKind.ITALIC && nextKind == CharKind.ITALIC) continue

        val prevIsSpaceOrBoundary = prevKind == null || prevKind == CharKind.SPACE || prevKind == CharKind.OPEN
        val nextIsSpaceOrBoundary = nextKind == null || nextKind == CharKind.SPACE || nextKind == CharKind.CLOSE
        val isOpen = when {
            prevIsSpaceOrBoundary && !nextIsSpaceOrBoundary -> true
            !prevIsSpaceOrBoundary && nextIsSpaceOrBoundary -> false
            cp == '"'.code -> !doubleQuoteOpen
            else -> !singleQuoteOpen
        }
        kinds[k] = if (isOpen) CharKind.OPEN else CharKind.CLOSE
        if (cp == '"'.code) doubleQuoteOpen = isOpen else singleQuoteOpen = isOpen
    }

    // Pass 3: resolve each token to upright (0) or italic (1); -1 means unresolved so far.
    val resolved = ByteArray(count) { -1 }
    for (k in 0 until count) {
        when (kinds[k]) {
            CharKind.UPRIGHT -> resolved[k] = 0
            CharKind.ITALIC -> resolved[k] = 1
            else -> Unit
        }
    }

    // Resolve OPEN (looks inward/forward before CLOSE) and CLOSE (looks inward/backward after OPEN).
    for (k in 0 until count) {
        when (kinds[k]) {
            CharKind.OPEN -> {
                var value: Byte = -1
                var j = k + 1
                while (j < count) {
                    val kj = kinds[j]
                    if (kj == CharKind.CLOSE) break
                    if (kj == CharKind.UPRIGHT || kj == CharKind.ITALIC) {
                        value = resolved[j]
                        break
                    }
                    j++
                }
                if (value < 0) value = nearestStrong(kinds, resolved, k, count)
                resolved[k] = if (value >= 0) value else 1
            }
            CharKind.CLOSE -> {
                var value: Byte = -1
                var j = k - 1
                while (j >= 0) {
                    val kj = kinds[j]
                    if (kj == CharKind.OPEN) break
                    if (kj == CharKind.UPRIGHT || kj == CharKind.ITALIC) {
                        value = resolved[j]
                        break
                    }
                    j--
                }
                if (value < 0) value = nearestStrong(kinds, resolved, k, count)
                resolved[k] = if (value >= 0) value else 1
            }
            else -> Unit
        }
    }

    // Resolve NEUTRAL punctuation: prefer immediate non-space left, then immediate non-space right, then nearest sides.
    for (k in 0 until count) {
        if (kinds[k] != CharKind.NEUTRAL) continue
        var value: Byte = -1
        var j = k - 1
        while (j >= 0 && kinds[j] != CharKind.SPACE) {
            if (isAnchor(kinds[j])) {
                value = resolved[j]
                break
            }
            j--
        }
        if (value < 0) {
            j = k + 1
            while (j < count && kinds[j] != CharKind.SPACE) {
                if (isAnchor(kinds[j])) {
                    value = resolved[j]
                    break
                }
                j++
            }
        }
        if (value < 0) {
            val left = nearestAnchorBackward(kinds, resolved, k - 1)
            val right = nearestAnchorForward(kinds, resolved, k + 1, count)
            value = when {
                left >= 0 && right >= 0 -> if (left == 1.toByte() && right == 1.toByte()) 1 else 0
                left >= 0 -> left
                right >= 0 -> right
                else -> 1
            }
        }
        resolved[k] = value
    }

    // Resolve ATTACH_PREV (combining marks, variation selectors, ZWJ) so grapheme clusters never split.
    for (k in 0 until count) {
        if (kinds[k] != CharKind.ATTACH_PREV) continue
        if (k > 0 && resolved[k - 1] >= 0) {
            resolved[k] = resolved[k - 1]
        } else {
            val next = nearestResolvedForward(resolved, k + 1, count)
            resolved[k] = if (next >= 0) next else 0
        }
    }

    // Resolve SPACE: keep uniform runs whole; at a boundary between upright and italic, stay upright.
    for (k in 0 until count) {
        if (kinds[k] != CharKind.SPACE) continue
        val left = nearestNonSpaceBackward(kinds, resolved, k - 1)
        val right = nearestNonSpaceForward(kinds, resolved, k + 1, count)
        resolved[k] = when {
            left >= 0 && right >= 0 -> if (left == right) left else 0
            left >= 0 -> left
            right >= 0 -> right
            else -> 0
        }
    }

    // Pass 4: coalesce neighbouring tokens with the same italicness.
    val runs = ArrayList<ItalicRun>()
    var runStart = starts[0]
    var runItalic = resolved[0] == 1.toByte()
    for (k in 1 until count) {
        val it = resolved[k] == 1.toByte()
        if (it != runItalic) {
            runs += ItalicRun(runStart, ends[k - 1], runItalic)
            runStart = starts[k]
            runItalic = it
        }
    }
    runs += ItalicRun(runStart, ends[count - 1], runItalic)
    return runs
}

/**
 * Applies script-aware [FontStyle.Italic] spans for every contiguous italic sequence in [spans] onto this builder,
 * treating inline code spans (`s.code`) as upright so neither code nor adjacent brackets slant.
 */
internal fun AnnotatedString.Builder.addScriptAwareItalics(spans: List<Span>) {
    var offset = 0
    var i = 0
    while (i < spans.size) {
        val s = spans[i]
        if (!s.italic) {
            offset += s.text.length
            i++
            continue
        }
        val groupStart = offset
        val sb = StringBuilder()
        val codeRanges = ArrayList<IntRange>()
        while (i < spans.size && spans[i].italic) {
            val cur = spans[i]
            val relStart = sb.length
            sb.append(cur.text)
            if (cur.code && cur.text.isNotEmpty()) {
                codeRanges += relStart until sb.length
            }
            offset += cur.text.length
            i++
        }
        val runs = splitItalicRuns(sb.toString(), codeRanges)
        for (r in runs) {
            if (r.italic) addStyle(SpanStyle(fontStyle = FontStyle.Italic), groupStart + r.start, groupStart + r.end)
        }
    }
}

/**
 * Styles this [AnnotatedString] for a whole-italic context (such as a thought row): Latin runs get real italics while
 * CJK, emoji, and [CODE_TAG] inline code stay upright. All existing styles, links, and annotations are preserved.
 */
fun AnnotatedString.withScriptAwareItalics(): AnnotatedString {
    if (isEmpty()) return this
    val codeRanges = getStringAnnotations(CODE_TAG, 0, length)
        .mapNotNull { if (it.start < it.end) it.start until it.end else null }
    val runs = splitItalicRuns(text, codeRanges)
    if (runs.none { it.italic }) return this
    return buildAnnotatedString {
        append(this@withScriptAwareItalics)
        for (r in runs) {
            if (r.italic) addStyle(SpanStyle(fontStyle = FontStyle.Italic), r.start, r.end)
        }
    }
}

/** Styles a plain string for a whole-italic context, keeping CJK upright and Latin italic. */
fun String.withScriptAwareItalics(): AnnotatedString {
    if (isEmpty()) return AnnotatedString("")
    val runs = splitItalicRuns(this)
    if (runs.none { it.italic }) return AnnotatedString(this)
    return buildAnnotatedString {
        append(this@withScriptAwareItalics)
        for (r in runs) {
            if (r.italic) addStyle(SpanStyle(fontStyle = FontStyle.Italic), r.start, r.end)
        }
    }
}

private fun isAnchor(kind: CharKind?): Boolean =
    kind == CharKind.UPRIGHT || kind == CharKind.ITALIC || kind == CharKind.OPEN || kind == CharKind.CLOSE

private fun nearestStrong(kinds: Array<CharKind?>, resolved: ByteArray, index: Int, count: Int): Byte {
    var j = index - 1
    while (j >= 0) {
        if (kinds[j] == CharKind.UPRIGHT || kinds[j] == CharKind.ITALIC) return resolved[j]
        j--
    }
    j = index + 1
    while (j < count) {
        if (kinds[j] == CharKind.UPRIGHT || kinds[j] == CharKind.ITALIC) return resolved[j]
        j++
    }
    return -1
}

private fun nearestAnchorBackward(kinds: Array<CharKind?>, resolved: ByteArray, start: Int): Byte {
    var j = start
    while (j >= 0) {
        if (isAnchor(kinds[j])) return resolved[j]
        j--
    }
    return -1
}

private fun nearestAnchorForward(kinds: Array<CharKind?>, resolved: ByteArray, start: Int, count: Int): Byte {
    var j = start
    while (j < count) {
        if (isAnchor(kinds[j])) return resolved[j]
        j++
    }
    return -1
}

private fun nearestResolvedForward(resolved: ByteArray, start: Int, count: Int): Byte {
    var j = start
    while (j < count) {
        if (resolved[j] >= 0) return resolved[j]
        j++
    }
    return -1
}

private fun nearestNonSpaceBackward(kinds: Array<CharKind?>, resolved: ByteArray, start: Int): Byte {
    var j = start
    while (j >= 0) {
        if (kinds[j] != CharKind.SPACE && resolved[j] >= 0) return resolved[j]
        j--
    }
    return -1
}

private fun nearestNonSpaceForward(kinds: Array<CharKind?>, resolved: ByteArray, start: Int, count: Int): Byte {
    var j = start
    while (j < count) {
        if (kinds[j] != CharKind.SPACE && resolved[j] >= 0) return resolved[j]
        j++
    }
    return -1
}

private fun codePointAt(text: String, index: Int): Int {
    val c1 = text[index]
    if (c1.isHighSurrogate() && index + 1 < text.length) {
        val c2 = text[index + 1]
        if (c2.isLowSurrogate()) {
            return ((c1.code - 0xD800) shl 10) + (c2.code - 0xDC00) + 0x10000
        }
    }
    return c1.code
}

private fun baseKind(cp: Int): CharKind {
    if (isUprightCodePoint(cp)) return CharKind.UPRIGHT
    if (isAttachPrev(cp)) return CharKind.ATTACH_PREV
    return when (cp) {
        '('.code, '['.code, '{'.code, 0x201C, 0x2018, 0x00AB, 0x2039 -> CharKind.OPEN
        ')'.code, ']'.code, '}'.code, 0x201D, 0x2019, 0x00BB, 0x203A -> CharKind.CLOSE
        else -> {
            if (cp <= 0xFFFF) {
                val ch = cp.toChar()
                when {
                    ch.isWhitespace() -> CharKind.SPACE
                    ch.isLetterOrDigit() -> CharKind.ITALIC
                    else -> CharKind.NEUTRAL
                }
            } else {
                CharKind.ITALIC
            }
        }
    }
}

private fun isAttachPrev(cp: Int): Boolean = when (cp) {
    0x200D, // Zero-Width Joiner
    in 0x0300..0x036F, // Combining Diacritical Marks
    in 0x1AB0..0x1AFF, // Combining Diacritical Marks Extended
    in 0x1DC0..0x1DFF, // Combining Diacritical Marks Supplement
    in 0x20D0..0x20FF, // Combining Diacritical Marks for Symbols
    in 0xFE00..0xFE0F, // Variation Selectors
    in 0xFE20..0xFE2F, // Combining Half Marks
    in 0xE0020..0xE007F, // Tags (flag emoji sequences)
    in 0xE0100..0xE01EF, // Variation Selectors Supplement
    -> true
    else -> false
}

/** CJK (Han, Kana, Hangul, Bopomofo, full-width forms, CJK punctuation) and emoji code points that must not slant. */
internal fun isUprightCodePoint(cp: Int): Boolean = when (cp) {
    in 0x1100..0x11FF, // Hangul Jamo
    in 0x2600..0x27BF, // Misc Symbols & Dingbats (common emoji symbols)
    in 0x2E80..0x2FFF, // CJK Radicals Supplement, Kangxi Radicals, IDC
    in 0x3000..0x9FFF, // CJK Punctuation/Symbols, Kana, Bopomofo, Hangul Compat Jamo, CJK Strokes/Compat, Ext A, Han
    in 0xA960..0xA97F, // Hangul Jamo Extended-A
    in 0xAC00..0xD7FF, // Hangul Syllables, Hangul Jamo Extended-B
    in 0xF900..0xFAFF, // CJK Compatibility Ideographs
    in 0xFE10..0xFE1F, // Vertical Forms
    in 0xFE30..0xFE6F, // CJK Compatibility Forms, Small Form Variants
    in 0xFF00..0xFFEF, // Halfwidth and Fullwidth Forms
    in 0x1AFF0..0x1B16F, // Kana Extended-B, Kana Supplement, Kana Extended-A, Small Kana Extension
    in 0x1F000..0x1FAFF, // Enclosed Ideographic Supplement & SMP Emoji / Pictographs / Symbols
    in 0x20000..0x3FFFF, // Supplementary & Tertiary Ideographic Planes (CJK Extensions B–I, Compat Supplement)
    -> true
    else -> false
}
