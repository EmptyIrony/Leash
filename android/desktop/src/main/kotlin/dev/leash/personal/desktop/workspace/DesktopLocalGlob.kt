package dev.leash.personal.desktop.workspace

/**
 * Which files a search takes: one of the patterns must fit, and none of those with a `!` before them. A pattern without a
 * `/` is about the name alone, as ripgrep has it. Java's own glob is not that: its double star wants a folder.
 */
internal class DesktopLocalGlob(patterns: List<String>) {
    private class Pattern(val wholePath: Boolean, val regex: Regex)

    private val take: List<Pattern>
    private val leave: List<Pattern>

    init {
        val (without, with) = patterns.map { it.replace('\\', '/') }.partition { it.startsWith("!") }
        take = with.map(::compile)
        leave = without.map { compile(it.drop(1)) }
    }

    fun takes(relative: String): Boolean {
        val name = relative.substringAfterLast('/')
        fun fits(list: List<Pattern>) = list.any { it.regex.matches(if (it.wholePath) relative else name) }
        return (take.isEmpty() || fits(take)) && !fits(leave)
    }

    private fun compile(pattern: String): Pattern {
        val plain = pattern.removePrefix("./").removePrefix("/")
        val regex = try {
            Regex(translate(plain))
        } catch (_: IllegalArgumentException) {
            error("invalid glob '$pattern'")
        }
        return Pattern('/' in plain, regex)
    }

    private fun translate(glob: String): String {
        val out = StringBuilder()
        var depth = 0
        var i = 0
        while (i < glob.length) {
            val c = glob[i]
            when {
                glob.startsWith("**/", i) && (i == 0 || glob[i - 1] == '/') -> { out.append("(?:.*/)?"); i += 2 }
                glob.startsWith("**", i) -> { out.append(".*"); i++ }
                c == '*' -> out.append("[^/]*")
                c == '?' -> out.append("[^/]")
                c == '[' -> {
                    val end = glob.indexOf(']', if (glob.getOrNull(i + 1) in setOf('!', '^', ']')) i + 2 else i + 1)
                    if (end < 0) error("invalid glob '$glob'")
                    val set = glob.substring(i + 1, end)
                    val negated = set.startsWith("!") || set.startsWith("^")
                    out.append(if (negated) "[^/" else "[")
                    (if (negated) set.drop(1) else set).forEach { if (it in "\\[]&^") out.append('\\'); out.append(it) }
                    out.append(']')
                    i = end
                }
                c == '{' -> { out.append("(?:"); depth++ }
                c == '}' && depth > 0 -> { out.append(')'); depth-- }
                c == ',' && depth > 0 -> out.append('|')
                else -> { if (!c.isLetterOrDigit()) out.append('\\'); out.append(c) }
            }
            i++
        }
        if (depth > 0) error("invalid glob '$glob'")
        return out.toString()
    }
}
