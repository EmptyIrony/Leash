package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceGlobArgs
import dev.leash.personal.core.protocol.WorkspaceGlobResult
import dev.leash.personal.core.protocol.WorkspaceGrepArgs
import dev.leash.personal.core.protocol.WorkspaceGrepFile
import dev.leash.personal.core.protocol.WorkspaceGrepLine
import dev.leash.personal.core.protocol.WorkspaceGrepMode
import dev.leash.personal.core.protocol.WorkspaceGrepResult
import dev.leash.personal.core.protocol.WorkspaceImage
import dev.leash.personal.core.protocol.WorkspaceReadArgs
import dev.leash.personal.core.protocol.WorkspaceReadResult
import java.io.BufferedReader
import java.io.File
import java.nio.charset.Charset
import java.nio.file.Files
import java.nio.file.Path
import java.util.BitSet
import java.util.Base64
import kotlin.io.path.isDirectory
import kotlin.io.path.isRegularFile
import kotlin.io.path.name

/**
 * The searching and reading tools on files the executor has already confined to the workspace. An answer that leaves
 * something out says so (`more`, `unfinished`, `tooLarge`): an agent takes silence for "that was all".
 */
internal object DesktopLocalFileTools {
    private const val MAX_FILE_BYTES = 16L * 1024 * 1024

    /** What the model takes of one picture is about 5 MB of base64. */
    private const val MAX_IMAGE_BYTES = 3_500_000L
    private const val MAX_WALKED_FILES = 200_000
    private const val MAX_SHOWN_LINE_CHARS = 2000

    /** Folders of files nobody wrote, left out of a search unless its path or pattern names them. */
    private val SKIPPED_FOLDERS = setOf(".git", "node_modules", "target", ".gradle", "build", ".idea", "DerivedData")

    /** The lines from `offset` on, as many as `limit` and `maxBytes` allow, or the picture the file is. */
    fun read(file: File, args: WorkspaceReadArgs): WorkspaceReadResult {
        val name = args.filePath
        if (file.isDirectory) error("$name is a directory, not a file. Use Glob, or ls through Bash, to see what is in it.")
        if (!file.isFile) error("Cannot read $name: not a regular file")
        val size = file.length()
        val start = head(file)
        imageType(start)?.let { type ->
            if (size > MAX_IMAGE_BYTES) error("$name is an image of $size bytes, too large to look at (limit $MAX_IMAGE_BYTES). Make a smaller copy of it with a command and read that.")
            val data = Base64.getEncoder().encodeToString(file.readBytes())
            return WorkspaceReadResult(text = "", lines = 0, more = false, image = WorkspaceImage(mimeType = type, data = data))
        }
        if (size > MAX_FILE_BYTES) error("File is too large to read ($size bytes; limit $MAX_FILE_BYTES bytes). Use Grep, or a command that prints a part of it.")
        val charset = charsetOf(start) ?: error("Refusing to read binary file: $name")
        val out = StringBuilder()
        var bytes = 0L
        var line = 0L
        var shown = 0L
        var more = false
        reader(file, charset).use { reader ->
            while (true) {
                val text = reader.readLine() ?: break
                line++
                if (line < args.offset) continue
                bytes += text.toByteArray(Charsets.UTF_8).size + 1
                if (shown >= args.limit || bytes > args.maxBytes) {
                    more = true
                    break
                }
                if (shown > 0) out.append('\n')
                out.append(text)
                shown++
            }
        }
        return WorkspaceReadResult(text = out.toString(), lines = shown, totalLines = line.takeUnless { more }, more = more)
    }

    fun glob(start: Path, root: Path, args: WorkspaceGlobArgs, check: () -> Unit = {}): WorkspaceGlobResult {
        if (!start.isDirectory()) error("Path is not a directory: ${args.path ?: start}")
        val wanted = DesktopLocalGlob(listOf(args.pattern))
        val walk = walk(start, asked = args.pattern + " " + args.path.orEmpty(), check) { wanted.takes(it) }
        val found = newestFirst(walk.files)
        val limit = args.limit.coerceIn(0, Int.MAX_VALUE.toLong()).toInt()
        return WorkspaceGlobResult(files = found.take(limit).map { relative(root, it) }, more = found.size > limit, unfinished = walk.stopped)
    }

    /** `start` is a folder or a single file; the globs narrow down the files of a folder. */
    fun grep(start: Path, root: Path, args: WorkspaceGrepArgs, check: () -> Unit = {}): WorkspaceGrepResult {
        val pattern = pattern(args)
        val wanted = DesktopLocalGlob(args.globs)
        val walk = if (start.isDirectory()) walk(start, asked = args.globs.joinToString(" ") + " " + args.path.orEmpty(), check) { wanted.takes(it) } else Walk(listOf(start), false)
        val files = if (args.mode == WorkspaceGrepMode.Files) newestFirst(walk.files) else walk.files.sorted()
        val lines = mutableListOf<WorkspaceGrepLine>()
        val counted = mutableListOf<WorkspaceGrepFile>()
        val page = Page(args.skip, if (args.limit == 0L) Long.MAX_VALUE else args.limit, args.maxBytes)
        var tooLarge = 0L
        for (path in files) {
            check()
            val file = path.toFile()
            if (!file.isFile) continue
            if (file.length() > MAX_FILE_BYTES) {
                tooLarge++
                continue
            }
            val charset = runCatching { charsetOf(head(file)) }.getOrNull() ?: continue
            val name = relative(root, path)
            val search = Search(pattern, args, check) { number, text, matched ->
                val entry = WorkspaceGrepLine(file = name, line = number, text = shown(text), matched = matched)
                page.take(name.length + entry.text.toByteArray(Charsets.UTF_8).size + 8) { lines += entry }
            }
            val count = try {
                reader(file, charset).use { if (args.multiline) search.whole(it.readText()) else search.lines(it) }
            } catch (_: java.io.IOException) {
                continue // it cannot be read, or went away: the next one
            } catch (_: StackOverflowError) {
                error("the pattern is too complicated for a line of $name: write it without a repeated group")
            }
            if (count > 0 && args.mode != WorkspaceGrepMode.Content) {
                page.take(name.length + 8) { counted += WorkspaceGrepFile(file = name, count = count) }
            }
            if (page.full) break
        }
        return WorkspaceGrepResult(lines = lines, files = counted, more = page.full, tooLarge = tooLarge, unfinished = walk.stopped)
    }

    private fun pattern(args: WorkspaceGrepArgs): Regex {
        val options = buildSet {
            if (args.ignoreCase) add(RegexOption.IGNORE_CASE)
            if (args.multiline) { add(RegexOption.DOT_MATCHES_ALL); add(RegexOption.MULTILINE) }
        }
        return try {
            Regex(args.pattern, options)
        } catch (e: IllegalArgumentException) {
            error("invalid regex '${args.pattern}': ${e.message?.lineSequence()?.firstOrNull()}")
        }
    }

    private fun shown(text: String): String =
        if (text.length > MAX_SHOWN_LINE_CHARS) text.take(MAX_SHOWN_LINE_CHARS) + " …[line truncated]" else text

    /** The part of a Grep's entries that is asked for and fits. */
    private class Page(private var skip: Long, private var left: Long, private var bytesLeft: Long) {
        var full = false
            private set

        fun take(bytes: Int, add: () -> Unit): Boolean {
            when {
                skip > 0 -> skip--
                left == 0L || bytes > bytesLeft -> full = true
                else -> {
                    left--
                    bytesLeft -= bytes
                    add()
                }
            }
            return !full
        }
    }

    /** The matches of one file. `show` gets the lines to show, in order, and answers false when there is no more room. */
    private class Search(private val pattern: Regex, private val args: WorkspaceGrepArgs, private val check: () -> Unit, private val show: (Long, String, Boolean) -> Boolean) {
        private val content = args.mode == WorkspaceGrepMode.Content
        private val before = ArrayDeque<Pair<Long, String>>()
        private var after = 0L

        fun lines(reader: BufferedReader): Long {
            var count = 0L
            var number = 0L
            while (true) {
                val text = reader.readLine() ?: return count
                number++
                val found = Watched(text, check)
                if (args.onlyMatching) {
                    val parts = pattern.findAll(found).map { it.value }.filter { it.isNotEmpty() }.toList()
                    count += parts.size
                    if (content && !parts.all { show(number, it, true) }) return count
                    continue
                }
                val matched = pattern.containsMatchIn(found)
                if (matched) count++
                if (matched && args.mode == WorkspaceGrepMode.Files) return count
                if (content && !line(number, text, matched)) return count
            }
        }

        /** The pattern may run over line breaks: every line a match touches is a matching line. */
        fun whole(raw: String): Long {
            val text = raw.replace("\r\n", "\n")
            val lines = text.split('\n')
            val starts = lines.runningFold(0) { at, l -> at + l.length + 1 }
            fun lineAt(offset: Int): Int = starts.binarySearch(offset).let { if (it >= 0) it else -it - 2 }
            val matching = BitSet()
            for (match in pattern.findAll(Watched(text, check))) {
                if (match.value.isEmpty()) continue
                val first = lineAt(match.range.first)
                if (args.onlyMatching && content) {
                    if (!show(first + 1L, match.value.trimEnd('\n'), true)) return 1
                }
                matching.set(first, lineAt(match.range.last) + 1)
                if (args.mode == WorkspaceGrepMode.Files) return 1
            }
            if (content && !args.onlyMatching && !matching.isEmpty) {
                for ((i, l) in lines.withIndex()) {
                    if (i == lines.size - 1 && l.isEmpty()) break
                    if (!line(i + 1L, l, matching[i])) break
                }
            }
            return matching.cardinality().toLong()
        }

        private fun line(number: Long, text: String, matched: Boolean): Boolean {
            if (!matched && after == 0L) {
                if (args.before > 0) {
                    if (before.size >= args.before) before.removeFirst()
                    before.addLast(number to text)
                }
                return true
            }
            while (before.isNotEmpty()) {
                val (n, t) = before.removeFirst()
                if (!show(n, t, false)) return false
            }
            after = if (matched) args.after else after - 1
            return show(number, text, matched)
        }
    }

    /** Text for a regular expression that can take forever: a cancel gets through while it runs. */
    private class Watched(private val text: CharSequence, private val check: () -> Unit) : CharSequence {
        private var reads = 0
        override val length: Int get() = text.length
        override fun get(index: Int): Char {
            if (++reads and 0xFFFF == 0) check()
            return text[index]
        }
        override fun subSequence(startIndex: Int, endIndex: Int): CharSequence = text.subSequence(startIndex, endIndex)
        override fun toString(): String = text.toString()
    }

    private class Walk(val files: List<Path>, val stopped: Boolean)

    /** The files under `start` whose path from there fits. */
    private fun walk(start: Path, asked: String, check: () -> Unit, fits: (String) -> Boolean): Walk {
        val found = mutableListOf<Path>()
        val skipped = SKIPPED_FOLDERS.filterNot { it in asked }.toSet()
        var seen = 0
        var stopped = false
        // `real` is where `dir` really is.
        fun visit(dir: Path, real: Path) {
            check()
            val children = runCatching { Files.list(dir).use { it.toList() } }.getOrNull().orEmpty().sortedBy { it.name }
            for (child in children) {
                if (stopped) return
                // first of all: only to ask what it leads to would follow it, perhaps to another computer
                if (Files.isSymbolicLink(child)) continue
                if (child.isDirectory()) {
                    if (child.name !in skipped && !leadsElsewhere(child, real)) visit(child, real.resolve(child.name))
                } else if (child.isRegularFile()) {
                    if (++seen > MAX_WALKED_FILES) {
                        stopped = true
                        return
                    }
                    if (fits(relative(start, child))) found.add(child)
                }
            }
        }
        visit(start, start.toRealPath())
        return Walk(found, stopped)
    }

    private fun newestFirst(files: List<Path>): List<Path> =
        files.map { it to runCatching { Files.getLastModifiedTime(it).toMillis() }.getOrDefault(0L) }
            .sortedWith(compareByDescending<Pair<Path, Long>> { it.second }.thenBy { it.first })
            .map { it.first }

    /**
     * Whether the folder `child` is a Windows junction: out of the workspace, or to a parent and so round in circles. It does
     * not count as a symbolic link, so this goes by where the folder really is.
     */
    private fun leadsElsewhere(child: Path, realParent: Path): Boolean =
        runCatching { child.toRealPath() != realParent.resolve(child.name) }.getOrDefault(true)

    private fun relative(root: Path, file: Path): String = root.relativize(file).toString().replace('\\', '/')

    private fun head(file: File): ByteArray = file.inputStream().use { it.readNBytes(8192) }

    /** Null for a binary file. Windows programs write UTF-16 too, with a mark at the start. */
    private fun charsetOf(head: ByteArray): Charset? = when {
        head.startsWith(0xFF, 0xFE) || head.startsWith(0xFE, 0xFF) -> Charsets.UTF_16
        head.any { it == 0.toByte() } -> null
        else -> Charsets.UTF_8
    }

    private fun reader(file: File, charset: Charset): BufferedReader = file.bufferedReader(charset).apply {
        mark(1)
        if (read() != 0xFEFF) reset() // the mark of a UTF-8 file is not part of its first line
    }

    private fun imageType(head: ByteArray): String? = when {
        head.startsWith(0x89, 0x50, 0x4E, 0x47) -> "image/png"
        head.startsWith(0xFF, 0xD8, 0xFF) -> "image/jpeg"
        head.startsWith(0x47, 0x49, 0x46, 0x38) -> "image/gif"
        head.startsWith(0x52, 0x49, 0x46, 0x46) && head.size > 12 && String(head, 8, 4, Charsets.ISO_8859_1) == "WEBP" -> "image/webp"
        else -> null
    }

    private fun ByteArray.startsWith(vararg bytes: Int): Boolean = size >= bytes.size && bytes.indices.all { this[it] == bytes[it].toByte() }
}
