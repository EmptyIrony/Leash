package dev.leash.personal.desktop.translation

import java.text.BreakIterator
import java.util.Locale

/** A line of English to its translation; the second argument runs often and may throw to give up. */
internal typealias LineTranslator = (String, () -> Unit) -> String

/** Translates a line of English text with one model: sentence by sentence, as the models were trained. */
internal class TextTranslator(
    private val language: String,
    private val source: SentencePieceVocabulary,
    private val target: SentencePieceVocabulary,
    private val engine: MarianTranslator,
) {
    fun translate(text: String, checkpoint: () -> Unit): String {
        val joiner = if (language in UNSPACED) "" else " "
        fun plain(sentence: String) = chunks(source.encode(sentence)).map { tokens ->
            target.decode(engine.translate(tokens + source.end, target.end, target.unknown, checkpoint))
        }.filter { it.isNotEmpty() }.joinToString(joiner)
        // terms only for Chinese: how the other models treat the stand-ins was not tried
        val out = sentences(text).map { if (language == "zh") TermKeeper.translate(it, ::plain) else plain(it) }
            .filter { it.isNotEmpty() }.joinToString(joiner)
        return if (language == "zh") ChinesePunctuation.widen(out) else out
    }

    private fun sentences(text: String): List<String> {
        val breaks = BreakIterator.getSentenceInstance(Locale.ENGLISH).apply { setText(text) }
        val out = ArrayList<String>()
        var start = breaks.first()
        while (true) {
            val end = breaks.next()
            if (end == BreakIterator.DONE) return out
            out += text.substring(start, end)
            start = end
        }
    }

    /** The models know sentences of up to about [LONGEST] tokens; longer ones are cut before a word. */
    private fun chunks(tokens: IntArray): List<IntArray> {
        val out = ArrayList<IntArray>()
        var start = 0
        while (tokens.size - start > LONGEST) {
            val end = (start + LONGEST downTo start + LONGEST / 2).firstOrNull { source.startsWord(tokens[it]) } ?: (start + LONGEST)
            out += tokens.copyOfRange(start, end)
            start = end
        }
        if (start < tokens.size) out += tokens.copyOfRange(start, tokens.size)
        return out
    }

    companion object {
        private const val LONGEST = 128
        private val UNSPACED = setOf("zh", "ja")

        fun load(language: String, pack: TranslationPack, store: TranslationPackStore): TextTranslator {
            val shared = pack.files.any { it.name == PackFile.VOCABULARY }
            val source = SentencePieceVocabulary.read(store.read(pack, if (shared) PackFile.VOCABULARY else PackFile.SOURCE_VOCABULARY))
            val target = if (shared) source else SentencePieceVocabulary.read(store.read(pack, PackFile.TARGET_VOCABULARY))
            val engine = MarianTranslator(MarianModel.read(store.read(pack, PackFile.MODEL)), Shortlist.read(store.read(pack, PackFile.SHORTLIST)))
            return TextTranslator(language, source, target, engine)
        }
    }
}

/** The Chinese model writes commas and the like in their ASCII form; beside Chinese characters they get their full width. */
internal object ChinesePunctuation {
    private const val HAN = """\p{IsHan}"""
    private val mark = Regex("""(?<=[$HAN。）”])([,;:?!]) ?|([,;:?!]) ?(?=$HAN)""")
    private val brackets = Regex("""\(([^()]*$HAN[^()]*)\)""")
    private val wide = mapOf(',' to '，', ';' to '；', ':' to '：', '?' to '？', '!' to '！')

    fun widen(text: String): String =
        brackets.replace(text) { "（" + it.groupValues[1] + "）" }.let { t -> mark.replace(t) { m -> wide.getValue(m.value[0]).toString() } }
}
