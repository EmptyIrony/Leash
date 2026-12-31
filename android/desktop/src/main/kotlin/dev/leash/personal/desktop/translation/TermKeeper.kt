package dev.leash.personal.desktop.translation

/**
 * Keeps [DeveloperTerms] English in a Chinese sentence: each goes to the model as "X1", "X2", ..., which it carries over like a name,
 * and is put back afterwards. If one does not come back exactly once, the sentence is translated without this.
 */
internal object TermKeeper {
    private val standIn = Regex("""X(\d+)""")
    private val spaced = Regex(""" ?X(\d+) ?""")
    private val endsWithTerm = Regex("""X\d+ ?$""")
    private val han = Regex("""\p{IsHan}""")
    private val mark = Regex("""(X\d+) ?([,;:?!.])(?=\s|$|\p{IsHan}|X\d) ?""")
    private val wide = mapOf(',' to '，', ';' to '；', ':' to '：', '?' to '？', '!' to '！', '.' to '。')

    fun translate(sentence: String, model: (String) -> String): String {
        val terms = DeveloperTerms.find(sentence)
        if (terms.isEmpty() || standIn.containsMatchIn(sentence)) return model(sentence)
        val asked = StringBuilder()
        var at = 0
        for ((i, term) in terms.withIndex()) {
            asked.append(sentence, at, term.first).append('X').append(i + 1)
            at = term.last + 1
        }
        asked.append(sentence, at, sentence.length)
        return restore(model(asked.toString()), terms.map { sentence.substring(it) }) ?: model(sentence)
    }

    /**
     * [translated] with [terms] for its stand-ins, one space between a term and a word beside it and none before a mark; null unless
     * each stand-in is there exactly once and nothing else looks like one.
     */
    fun restore(translated: String, terms: List<String>): String? {
        val found = standIn.findAll(translated).map { it.groupValues[1] }.toList()
        if (found.size != terms.size || found.toSet() != terms.indices.map { "${it + 1}" }.toSet()) return null
        val text = if (!han.containsMatchIn(translated)) translated else
            mark.replace(ChinesePunctuation.widen(translated)) { it.groupValues[1] + wide.getValue(it.groupValues[2][0]) }
        return spaced.replace(text) { m ->
            val before = text.getOrNull(m.range.first - 1)
            val after = text.getOrNull(m.range.last + 1)
            // of two terms in a row, the first brings the space
            val lead = needsSpace(before, m.value.startsWith(' '), tight = "(\"'*") && !endsWithTerm.containsMatchIn(text.substring(0, m.range.first))
            val trail = needsSpace(after, m.value.endsWith(' '), tight = ",.;:?!)\"'*")
            (if (lead) " " else "") + terms[m.groupValues[1].toInt() - 1] + (if (trail) " " else "")
        }
    }

    /** Always beside a word, never beside Chinese marks and [tight] ones; beside other ASCII marks as the model wrote it. */
    private fun needsSpace(neighbour: Char?, written: Boolean, tight: String) =
        neighbour != null && (neighbour.isLetterOrDigit() || written && neighbour.code in 0x21..0x7E && neighbour !in tight)
}
