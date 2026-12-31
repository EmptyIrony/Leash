package dev.leash.personal.desktop.workspace

import java.io.File
import java.nio.file.FileSystems
import java.nio.file.Files
import java.nio.file.Path
import kotlin.io.path.isDirectory
import kotlin.io.path.isRegularFile
import kotlin.io.path.name

/**
 * The searching and reading tools on files the executor has already confined to the workspace. An answer that leaves
 * something out says so in the words of the bridge's own workspace tools: an agent takes silence for "that was all".
 */
internal object DesktopLocalFileTools {
    private const val MAX_FILE_BYTES = 16L * 1024 * 1024
    private const val MAX_OUTPUT_BYTES = 256 * 1024
    private const val MAX_WALKED_FILES = 50_000
    private const val MAX_GLOB_MATCHES = 500
    private const val MAX_GREP_HITS = 200
    private val SKIPPED_FOLDERS = setOf(".git", "node_modules", "target", ".gradle", "build", ".idea", "DerivedData")

    /** Lines `offset` (from 1) and on, at most `limit`, numbered. */
    fun read(file: File, shownPath: String, offset: Int, limit: Int, maxOutputBytes: Int = MAX_OUTPUT_BYTES): String {
        if (!file.isFile) error("not a file: $shownPath")
        val size = file.length()
        if (size > MAX_FILE_BYTES) error("File is too large to read ($size bytes; limit $MAX_FILE_BYTES bytes)")
        if (isBinary(file)) error("cannot read binary file as text: $shownPath")
        val out = StringBuilder()
        var bytes = 0
        var line = 0
        var shown = 0
        var more = false
        file.bufferedReader(Charsets.UTF_8).use { reader ->
            while (true) {
                val text = reader.readLine() ?: break
                line++
                if (line < offset) continue
                val row = String.format("%6d\t%s", line, text)
                val rowBytes = row.toByteArray(Charsets.UTF_8).size + 1
                if (shown >= limit || bytes + rowBytes > maxOutputBytes) {
                    more = true
                    break
                }
                if (shown > 0) out.append('\n')
                out.append(row)
                bytes += rowBytes
                shown++
            }
        }
        val note = when {
            more && shown == 0 -> "[truncated: output byte cap reached before line $line]"
            more -> "[truncated: showed lines $offset-${offset + shown - 1}; more lines follow]"
            line == 0 -> "(the file is empty)"
            shown == 0 -> "[truncated: offset $offset is past the last line ($line)]"
            else -> return out.toString()
        }
        if (out.isNotEmpty()) out.append('\n')
        return out.append(note).toString()
    }

    fun glob(start: Path, root: Path, pattern: String, check: () -> Unit = {}): String {
        val walk = walk(start, root, check) { globMatches(pattern, it) }
        val shown = walk.files.take(MAX_GLOB_MATCHES)
        val notes = listOfNotNull(
            "[truncated: showed ${shown.size} of ${walk.files.size} matches]".takeIf { shown.size < walk.files.size },
            walk.note,
        )
        return (shown.ifEmpty { listOf("(no matches)") } + notes).joinToString("\n")
    }

    /** `start` is a folder or a single file; `glob` narrows down the files of a folder. */
    fun grep(start: Path, root: Path, regex: Regex, glob: String?, check: () -> Unit = {}): String {
        val walk = if (start.isDirectory()) walk(start, root, check) { glob == null || globMatches(glob, it) } else Walk(listOf(relative(root, start)), false)
        val hits = mutableListOf<String>()
        var bytes = 0
        var full = false
        var tooLarge = 0
        for (rel in walk.files) {
            check()
            val file = root.resolve(rel).toFile()
            if (!file.isFile) continue
            if (file.length() > MAX_FILE_BYTES) {
                tooLarge++
                continue
            }
            if (isBinary(file)) continue
            runCatching {
                file.bufferedReader(Charsets.UTF_8).use { reader ->
                    var number = 0
                    while (!full) {
                        val line = reader.readLine() ?: break
                        number++
                        if (!regex.containsMatchIn(line)) continue
                        val hit = "$rel:$number:${line.take(300)}"
                        val hitBytes = hit.toByteArray(Charsets.UTF_8).size + 1
                        if (hits.size >= MAX_GREP_HITS || bytes + hitBytes > MAX_OUTPUT_BYTES) {
                            full = true
                        } else {
                            hits += hit
                            bytes += hitBytes
                        }
                    }
                }
            }
            if (full) break
        }
        val notes = listOfNotNull(
            "[truncated: showed ${hits.size} lines]".takeIf { full },
            "[skipped $tooLarge file(s) larger than ${MAX_FILE_BYTES / (1024 * 1024)} MiB]".takeIf { tooLarge > 0 },
            walk.note,
        )
        return (hits.ifEmpty { listOf("(no matches)") } + notes).joinToString("\n")
    }

    private class Walk(val files: List<String>, stopped: Boolean) {
        val note: String? = if (stopped) "[truncated: looked at the first $MAX_WALKED_FILES files only; narrow the path]" else null
    }

    private fun walk(start: Path, root: Path, check: () -> Unit, predicate: (String) -> Boolean): Walk {
        val found = mutableListOf<String>()
        var seen = 0
        var stopped = false
        // `real` is where `dir` really is.
        fun visit(dir: Path, real: Path) {
            check()
            val children = runCatching { Files.list(dir).use { it.toList() } }.getOrNull().orEmpty().sortedBy { it.name }
            for (child in children) {
                if (stopped) return
                if (child.name.startsWith(".") || child.name in SKIPPED_FOLDERS) continue
                if (child.isDirectory()) {
                    if (!leadsElsewhere(child, real)) visit(child, real.resolve(child.name))
                } else if (child.isRegularFile() && !Files.isSymbolicLink(child)) {
                    if (++seen > MAX_WALKED_FILES) {
                        stopped = true
                        return
                    }
                    val rel = relative(root, child)
                    if (predicate(rel)) found += rel
                }
            }
        }
        if (start.isDirectory()) visit(start, start.toRealPath())
        return Walk(found.sorted(), stopped)
    }

    /**
     * Whether the folder `child` is a link: out of the workspace, or to a parent and so round in circles. A Windows junction
     * does not count as a symbolic link, so this goes by where the folder really is.
     */
    private fun leadsElsewhere(child: Path, realParent: Path): Boolean =
        runCatching { child.toRealPath() != realParent.resolve(child.name) }.getOrDefault(true)

    private fun relative(root: Path, file: Path): String = root.relativize(file).toString().replace('\\', '/')

    private fun globMatches(pattern: String, relPath: String): Boolean {
        val normalized = pattern.replace('\\', '/')
        val matcher = runCatching {
            val full = if ('/' in normalized) normalized else "**/$normalized"
            FileSystems.getDefault().getPathMatcher("glob:$full")
        }.getOrNull() ?: return relPath.contains(normalized)
        return matcher.matches(Path.of(relPath)) || matcher.matches(Path.of("/$relPath"))
    }

    private fun isBinary(file: File): Boolean = runCatching {
        file.inputStream().use { input -> input.readNBytes(8192).any { it == 0.toByte() } }
    }.getOrDefault(false)
}
