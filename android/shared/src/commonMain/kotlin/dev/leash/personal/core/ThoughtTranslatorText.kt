package dev.leash.personal.core

import dev.leash.personal.core.platform.platformLanguageCode
import dev.leash.personal.ui.markdown.CodeFence

data class TranslationLanguageOption(
    val code: String,
    val nativeName: String,
)

/**
 * Pure text segmentation, language heuristics, and Markdown-preserving helpers for on-device thought translation
 * (mirrors iOS `ThoughtTranslator+Text.swift`, generalized for English -> any ML Kit target language).
 */
object ThoughtTranslatorText {
    val supportedTargets: List<TranslationLanguageOption> = listOf(
        TranslationLanguageOption("zh", "中文"),
        TranslationLanguageOption("ja", "日本語"),
        TranslationLanguageOption("ko", "한국어"),
        TranslationLanguageOption("fr", "Français"),
        TranslationLanguageOption("de", "Deutsch"),
        TranslationLanguageOption("es", "Español"),
        TranslationLanguageOption("pt", "Português"),
        TranslationLanguageOption("ru", "Русский"),
        TranslationLanguageOption("it", "Italiano"),
        TranslationLanguageOption("ar", "العربية"),
        TranslationLanguageOption("hi", "हिन्दी"),
        TranslationLanguageOption("vi", "Tiếng Việt"),
        TranslationLanguageOption("th", "ไทย"),
        TranslationLanguageOption("id", "Bahasa Indonesia"),
        TranslationLanguageOption("tr", "Türkçe"),
    )

    private val supportedCodes: Set<String> = supportedTargets.map { it.code }.toSet()

    /** Resolves stored target language, falling back to [deviceLanguage] (or Chinese if device is English/unsupported). */
    fun resolveTargetLanguage(saved: String?, deviceLanguage: String = platformLanguageCode()): String {
        val clean = saved?.trim()?.lowercase().orEmpty()
        if (clean in supportedCodes) return clean
        val device = deviceLanguage.trim().lowercase().substringBefore('-').substringBefore('_')
        if (device != "en" && device in supportedCodes) return device
        return "zh"
    }

    fun languageLabel(code: String): String =
        supportedTargets.firstOrNull { it.code == code }?.nativeName ?: code.uppercase()

    /**
     * Heuristic deciding whether [text] is predominantly English prose worth translating into [targetLang].
     * Skips inline `` `code` `` spans so technical identifiers do not skew the ratio.
     */
    fun needsTranslationFromEnglish(text: String, targetLang: String): Boolean {
        if (targetLang == "en") return false
        var latin = 0
        var targetScript = 0
        var inCode = false
        for (ch in text) {
            if (ch == '`') {
                inCode = !inCode
                continue
            }
            if (inCode) continue
            val cp = ch.code
            if (cp in 0x41..0x5A || cp in 0x61..0x7A) {
                latin++
            } else if (isTargetScriptChar(cp, targetLang)) {
                targetScript++
            }
        }
        if (latin < 6) return false
        return if (usesDistinctScript(targetLang)) {
            targetScript == 0 || targetScript * 3 < latin
        } else {
            // For Latin-script targets (fr, de, es, ...), skip very short lines or lines already accented heavily.
            targetScript == 0 || targetScript * 4 < latin
        }
    }

    private fun usesDistinctScript(lang: String): Boolean =
        lang in setOf("zh", "ja", "ko", "ru", "ar", "hi", "th")

    private fun isTargetScriptChar(cp: Int, lang: String): Boolean = when (lang) {
        "zh" -> cp in 0x4E00..0x9FFF || cp in 0x3400..0x4DBF
        "ja" -> cp in 0x3040..0x30FF || cp in 0x4E00..0x9FFF
        "ko" -> cp in 0xAC00..0xD7AF || cp in 0x1100..0x11FF
        "ru" -> cp in 0x0400..0x04FF
        "ar" -> cp in 0x0600..0x06FF
        "hi" -> cp in 0x0900..0x097F
        "th" -> cp in 0x0E00..0x0E7F
        else -> cp in 0x00C0..0x024F // accented Latin characters
    }

    /**
     * Returns the trimmed prefix ending at the latest blank-line paragraph break outside a fenced code block,
     * or null when no complete paragraph break exists yet.
     */
    fun completedParagraphPrefix(rawText: String): String? {
        val body = rawText.trimStart()
        if (body.isEmpty()) return null
        var openFence: CodeFence? = null
        var sawContentBeforeBreak = false
        var lastClosedBreak = -1
        var idx = 0
        while (idx < body.length) {
            val nl = body.indexOf('\n', idx)
            val lineEnd = if (nl >= 0) nl else body.length
            val nextFence = CodeFence.update(openFence, body, idx, lineEnd)
            if (nextFence != openFence) {
                openFence = nextFence
                sawContentBeforeBreak = true
            } else if (isBlankSlice(body, idx, lineEnd)) {
                if (openFence == null && sawContentBeforeBreak && nl >= 0) {
                    lastClosedBreak = idx
                }
            } else {
                sawContentBeforeBreak = true
            }
            if (nl < 0) break
            idx = nl + 1
        }
        if (lastClosedBreak <= 0) return null
        return body.substring(0, lastClosedBreak).trim().takeIf { it.isNotEmpty() }
    }

    private fun isBlankSlice(text: CharSequence, start: Int, end: Int): Boolean {
        for (i in start until end) {
            if (!text[i].isWhitespace()) return false
        }
        return true
    }

    private val inlineCodeRegex = Regex("`[^`\n]+`")
    private val orderedListRegex = Regex("""^(\d+[.)]\s+)(.*)$""")

    /** Replaces inline `` `code` `` spans with neutral placeholders so ML Kit does not mangle identifiers. */
    fun protectInlineCode(text: String): Pair<String, List<String>> {
        if ('`' !in text) return text to emptyList()
        val spans = mutableListOf<String>()
        val protectedText = inlineCodeRegex.replace(text) { m ->
            val i = spans.size
            spans += m.value
            "LEASHCODE${i}TOKEN"
        }
        return protectedText to spans
    }

    /** Restores placeholders produced by [protectInlineCode], handling case/whitespace drift from ML models. */
    fun restoreInlineCode(translated: String, spans: List<String>): String {
        if (spans.isEmpty()) return translated
        var out = translated
        for (i in spans.indices) {
            val pattern = Regex("""(?i)LEASH\s*CODE\s*${i}\s*TOKEN""")
            out = pattern.replace(out, Regex.escapeReplacement(spans[i]))
        }
        return out
    }

    /**
     * Translates a multi-line thought preserving fenced code blocks, indentation, Markdown list prefixes,
     * whole-line `**Bold Headers**`, and inline `` `code` `` spans.
     */
    suspend fun translatePreservingStructure(
        source: String,
        targetLang: String,
        lookupLine: (String) -> String?,
        storeLine: (String, String) -> Unit,
        translateSegment: suspend (String) -> String,
    ): String {
        val lines = source.split('\n')
        val out = ArrayList<String>(lines.size)
        var openFence: CodeFence? = null
        for (line in lines) {
            val nextFence = CodeFence.update(openFence, line)
            if (nextFence != openFence) {
                openFence = nextFence
                out += line
                continue
            }
            val trimmed = line.trim()
            if (openFence != null || trimmed.isEmpty() || !needsTranslationFromEnglish(trimmed, targetLang)) {
                out += line
                continue
            }
            val leadLen = line.indexOfFirst { it != ' ' && it != '\t' }.let { if (it < 0) line.length else it }
            val indent = line.substring(0, leadLen)
            val rest = line.substring(leadLen)
            val (listPrefix, body) = splitListPrefix(rest)
            val isWholeBold = body.length > 4 && body.startsWith("**") && body.endsWith("**") &&
                !body.substring(2, body.length - 2).contains("**")
            val core = if (isWholeBold) body.substring(2, body.length - 2) else body
            if (!needsTranslationFromEnglish(core, targetLang)) {
                out += line
                continue
            }
            val translatedCore = lookupLine(core) ?: run {
                val (protectedCore, spans) = protectInlineCode(core)
                val rawTranslated = translateSegment(protectedCore).trim()
                val restored = restoreInlineCode(rawTranslated, spans).ifEmpty { core }
                storeLine(core, restored)
                restored
            }
            val rebuiltBody = if (isWholeBold) "**$translatedCore**" else translatedCore
            out += indent + listPrefix + rebuiltBody
        }
        return out.joinToString("\n")
    }

    private fun splitListPrefix(rest: String): Pair<String, String> {
        for (p in listOf("- ", "* ", "+ ")) {
            if (rest.startsWith(p)) return p to rest.substring(p.length)
        }
        val m = orderedListRegex.matchEntire(rest)
        if (m != null) return m.groupValues[1] to m.groupValues[2]
        return "" to rest
    }
}
