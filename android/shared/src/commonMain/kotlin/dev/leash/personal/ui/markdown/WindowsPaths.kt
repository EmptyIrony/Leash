package dev.leash.personal.ui.markdown

/**
 * Windows paths as an agent writes them in inline code: C:\Users\me\a.md (also with forward slashes), \\server\share\a.md and
 * android\desktop\PLAN.md, each with an optional :line. A backslash is in a regular expression, LaTeX, an escape, a registry key
 * and DOMAIN\user as well, so in doubt a text is no path.
 */
internal object WindowsPaths {
    private val line = Regex(":\\d+$")
    private val drive = Regex("^[A-Za-z]:[/\\\\]")
    private val server = Regex("[A-Za-z0-9][A-Za-z0-9._$-]+")
    private val variable = Regex("%\\w+%|\\$\\{")
    private val registry = Regex("HKEY_\\w+|HKLM|HKCU|HKCR|HKU|HKCC", RegexOption.IGNORE_CASE)
    /** An option behind a program: C:\tools\ffmpeg -i. */
    private val option = Regex("\\s--?\\w")
    private val fileThenMore = Regex("\\.([A-Za-z0-9]{1,8})\\s")
    /** An escaped letter or a group with its quantifier, as only a regular expression has it. */
    private val pattern = Regex("^[A-Za-z][+*?](?!\\+)|[)\\]][+*?]|\\^")
    private const val NOT_IN_NAMES = "<>:\"|?*`"

    /** C:\ or C:/, which is a drive and not the scheme of a link. */
    fun startsAtDrive(text: String): Boolean = drive.containsMatchIn(text)

    fun isPath(text: String, isFile: (name: String) -> Boolean): Boolean {
        val t = line.replace(text, "")
        return when {
            startsAtDrive(t) -> steps(t.substring(3)).let { s ->
                // C:\n says nothing yet, and looks like an escape
                areNames(s, isFile) && (s.size > 1 || s[0].length > 1)
            }
            t.startsWith("\\\\") -> steps(t.substring(2)).let { s ->
                s.size >= 3 && server.matches(s[0]) && areNames(s, isFile) &&
                    // \\alpha\beta\gamma is LaTeX after a line break, \\NAS\films\new and \\pc-2\d\new are folders
                    (isFile(s.last()) || s[0].any { it.isDigit() || it in ".-$" } || s[0] == s[0].uppercase())
            }
            '\\' in t && !t.startsWith("\\") -> isRelative(t.split('\\', '/'), isFile)
            else -> false
        }
    }

    private fun isRelative(steps: List<String>, isFile: (String) -> Boolean): Boolean {
        val names = if (steps[0] == "~") steps.drop(1) else steps
        val first = steps[0]
        return areNames(names, isFile) && isFile(names.last()) &&
            // main\.kt is a regular expression
            !names.last().startsWith(".") &&
            // "git add docs\a.md", and $HOME\a.md
            first.none { it.isWhitespace() } && !first.startsWith("$") && !registry.matches(first) &&
            steps.none { s -> '{' in s || '}' in s || pattern.containsMatchIn(s) || !balanced(s, '(', ')') || !balanced(s, '[', ']') }
    }

    /** The folders and the file, without the empty step behind a last separator. */
    private fun steps(path: String): List<String> = path.split('\\', '/').let { if (it.size > 1 && it.last().isEmpty()) it.dropLast(1) else it }

    private fun areNames(steps: List<String>, isFile: (String) -> Boolean): Boolean = steps.isNotEmpty() && steps.all { s ->
        s == "." || s == ".." || s.isNotEmpty() &&
            !s.first().isWhitespace() && !s.last().isWhitespace() && s.last() != '.' && s.last() != '…' &&
            s.none { it < ' ' || it in NOT_IN_NAMES } && !variable.containsMatchIn(s) &&
            // more words behind a file are what a program is called with: C:\tools\run.exe in.txt
            !option.containsMatchIn(s) && fileThenMore.findAll(s).none { isFile(s.substring(0, it.range.last)) }
    }

    private fun balanced(s: String, open: Char, close: Char): Boolean {
        var depth = 0
        for (c in s) {
            if (c == open) depth++
            if (c == close && --depth < 0) return false
        }
        return depth == 0
    }
}
