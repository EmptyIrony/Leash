package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspacePeerPlatform
import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.PosixFilePermissions
import java.util.UUID

/**
 * The one place where this app starts programs. Windows gives a program one command line, not a list of arguments. Java
 * makes that line by putting quotes around an argument with a space in it and leaves the quotes inside as they are, so
 * `git commit -m "a b"` came out cut in two. Here every argument is quoted before Java sees it, and a command for a shell
 * goes a way that leaves nothing to quote:
 *
 * - bash, zsh, sh: in environment variables, which the command's own programs do not get to see. Git's bash.exe is a
 *   wrapper around an MSYS program that reads its command line by rules of its own; it leaves the environment alone.
 * - PowerShell: as the quoted argument of `-Command`. `-EncodedCommand` looks made for this, but Windows PowerShell then
 *   writes errors and progress as XML, whatever `-OutputFormat` says.
 * - cmd: in an environment variable too. A first cmd sets the code page of the console to UTF-8 and starts a second one
 *   with the text of that variable as its line: `chcp` counts for programs that are started after it, and a cmd goes on
 *   in the old code page to the end of its line. cmd runs only the first line it is given, so
 *   several lines go into a batch file of their own, which is removed when they are done.
 *
 * `leash-bridge workspace` does the same for cmd, the only shell it uses on Windows (bridge-rs/src/workspace/shell.rs).
 */
internal object DesktopLocalProcess {
    private val windows: Boolean get() = DesktopLocalWorkspaceConfig.detectPlatform() == WorkspacePeerPlatform.Windows

    /** Replaced only in tests so the PC's real Windows proxy settings are never touched. */
    @Volatile internal var proxyEnv: DesktopProxyEnv = DesktopProxyEnv()

    /** `command` and its arguments, which arrive exactly as given. */
    fun builder(command: List<String>): ProcessBuilder {
        if (!windows) return ProcessBuilder(command)
        val line = listOf(command.first()) + command.drop(1).map(::quoted)
        tooLong(line.sumOf { it.length + 1 }, MAX_LINE, "Windows")
        return ProcessBuilder(line)
    }

    /**
     * A program the way it is written in a configuration: a path, or a name to look for. npx and its like are batch files,
     * which only cmd can start.
     */
    fun configured(command: String, args: List<String>, env: Map<String, String>): ProcessBuilder {
        val path = DesktopLocalWorkspaceConfig.expandHome(command)
        val builder = if (!windows) builder(listOf(path) + args) else {
            val found = if ('\\' in path || '/' in path) path else find(path, env)
            when {
                found == null -> ProcessBuilder(throughCmd(path, args)) // cmd says what is wrong with it, or knows it
                isBatch(found) -> ProcessBuilder(throughCmd("\"${plainPercent(found)}\"", args))
                else -> builder(listOf(found) + args)
            }
        }
        builder.environment().putAll(env)
        proxyEnv.applyTo(builder.environment())
        return builder
    }

    /** `command` in `shell`. There is nothing to type into it. */
    fun inShell(shell: DesktopLocalShell.Shell, command: String, folder: Path, errorsToOutput: Boolean): Process {
        val line = when (shell.kind) {
            DesktopLocalShell.Kind.Posix -> posix(shell.program, command)
            DesktopLocalShell.Kind.PowerShell -> powerShell(shell.program, command)
            DesktopLocalShell.Kind.Cmd -> cmd(shell.program, command)
        }
        val process = try {
            val builder = ProcessBuilder(line.words).directory(folder.toFile()).redirectErrorStream(errorsToOutput)
            builder.environment().putAll(line.env)
            proxyEnv.applyTo(builder.environment())
            builder.start()
        } catch (e: Exception) {
            line.script?.delete()
            throw e
        }
        line.script?.let { script -> process.onExit().thenRun { script.delete() } }
        runCatching { process.outputStream.close() }
        return process
    }

    class Line(val words: List<String>, val env: Map<String, String> = emptyMap(), val script: File? = null)

    fun posix(program: String, command: String): Line {
        val parts = pieces(command)
        val names = parts.indices.map { "LEASH_COMMAND_${it + 1}" }
        val script = "eval \"unset ${names.joinToString(" ")}; ${names.joinToString("") { "$$it" }}\""
        return Line(listOf(program, "-lc", if (windows) quoted(script) else script), names.zip(parts).toMap())
    }

    /** One variable takes 32,767 characters on Windows and 128 KiB on Linux; there may be many. */
    private fun pieces(command: String): List<String> {
        val parts = mutableListOf<String>()
        var from = 0
        while (from < command.length || parts.isEmpty()) {
            var to = minOf(from + MAX_VARIABLE, command.length)
            if (to < command.length && command[to - 1].isHighSurrogate()) to--
            parts += command.substring(from, to)
            from = to
        }
        return parts
    }

    fun powerShell(program: String, command: String): Line {
        // nobody sees its progress bars, and they are slow. UTF-8 without a byte order mark: that would come before the first
        // text that is piped into a program.
        val script = "\$ProgressPreference='SilentlyContinue'\n[Console]::OutputEncoding=\$OutputEncoding=[Text.UTF8Encoding]::new(\$false)\n$command"
        val words = listOf(program, "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", quoted(script))
        tooLong(words.sumOf { it.length + 1 }, MAX_LINE, "Windows")
        return Line(words)
    }

    fun cmd(program: String, command: String): Line {
        val lines = command.trimEnd('\r', '\n').split("\r\n", "\n")
        lines.forEach { tooLong(it.length, MAX_CMD_LINE, "one line of cmd") }
        val script = if (lines.size > 1) Scripts.write(lines) else null
        // a batch file is `call`ed for its exit code
        return Line(listOf(program, "/D", "/V:ON", "/S", "/C", CMD_LINE), mapOf("LEASH_COMMAND" to if (script != null) "call \"${script.path}\"" else lines.single()), script)
    }

    /**
     * An argument the way C programs on Windows read their command line: quotes around it, `\"` for a quote, and backslashes
     * count double only before a quote. Java passes on as it is what begins and ends with a quote, unless it ends in `\"`:
     * that is why backslashes at the end come after the quotes, with an empty pair to follow them.
     */
    fun quoted(arg: String): String {
        if (arg.isNotEmpty() && arg.all(::isPlain)) return arg
        val text = arg.trimEnd('\\')
        val atEnd = arg.length - text.length
        return buildString {
            append('"')
            escape(text) { append("\\\"") }
            append('"')
            if (atEnd > 0) append("\\".repeat(2 * atEnd)).append("\"\"")
        }
    }

    /** The same for a program that cmd starts: the quotes stay in pairs, so that cmd takes nothing between them for its own. */
    fun quotedForCmd(arg: String): String {
        if ('\n' in arg || '\r' in arg) error("an argument with a line break cannot be given to a batch file: ${arg.take(80)}")
        if (arg.isNotEmpty() && arg.all { isPlain(it) && it != '=' } && !arg.endsWith('\\')) return arg
        return buildString {
            append('"')
            escape(plainPercent(arg)) { append("\"\"") }
            append("\\".repeat(arg.length - arg.trimEnd('\\').length))
            append('"')
        }
    }

    /** cmd puts in the variable that two % name; the one here is always empty, and the % before it stays. */
    private fun plainPercent(text: String) = text.replace("%", "%%cd:~,%")

    fun throughCmd(command: String, args: List<String>): List<String> {
        val line = (listOf(command) + args.map(::quotedForCmd)).joinToString(" ")
        tooLong(line.length, MAX_CMD_LINE, "one line of cmd")
        return listOf("cmd.exe", "/E:ON", "/V:OFF", "/S", "/C", "\"$line\"")
    }

    private inline fun StringBuilder.escape(text: String, quote: () -> Unit) {
        var backslashes = 0
        for (c in text) {
            if (c == '"') {
                repeat(backslashes) { append('\\') }
                quote()
            } else append(c)
            backslashes = if (c == '\\') backslashes + 1 else 0
        }
    }

    private fun isPlain(c: Char) = c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c in "-_./:\\+@="

    private fun isBatch(path: String) = path.endsWith(".cmd", ignoreCase = true) || path.endsWith(".bat", ignoreCase = true)

    /**
     * Explorer with `file` selected in its folder. Explorer reads its line by rules of its own: `/select,` stays bare, and the
     * path has quotes even without a space in it, as a comma would end it.
     */
    fun explorerAt(file: File): ProcessBuilder =
        ProcessBuilder(File(System.getenv("SystemRoot") ?: "C:\\Windows", "explorer.exe").path, "/select,", "\"" + file.absolutePath + "\"")

    /** The file that `name` starts, looked for as cmd does it: folder by folder, each time all the extensions. */
    private fun find(name: String, env: Map<String, String>): String? {
        fun value(key: String) = (System.getenv() + env).entries.lastOrNull { it.key.equals(key, ignoreCase = true) }?.value
        val known = (value("PATHEXT") ?: ".COM;.EXE;.BAT;.CMD").split(';').filter { it.isNotEmpty() }
        val extensions = if (known.any { name.endsWith(it, ignoreCase = true) }) listOf("") else known
        return value("PATH").orEmpty().split(';').map { it.trim().trim('"') }.filter { it.isNotEmpty() }.firstNotNullOfOrNull { folder ->
            extensions.map { File(folder, name + it) }.firstOrNull { it.isFile }
        }?.path?.takeIf { p -> isBatch(p) || p.endsWith(".exe", ignoreCase = true) || p.endsWith(".com", ignoreCase = true) }
    }

    private fun tooLong(length: Int, limit: Int, where: String) {
        if (length > limit) error("The command is too long: $length characters, and $where takes about $limit. Write it to a script file and run that.")
    }

    /** Batch files with several lines for cmd, readable to this user alone and gone when their command is. */
    private object Scripts {
        private val dir = File(DesktopLocalWorkspaceConfig.homeDir(), ".leash/scripts")

        /** The name begins with the process id of the app that wrote it. */
        fun sweep() = dir.listFiles().orEmpty()
            .filter { f -> f.name.endsWith(".cmd") && f.name.substringBefore('-').toLongOrNull()?.let { ProcessHandle.of(it).isPresent } != true }
            .forEach { it.delete() }

        fun write(lines: List<String>): File {
            val file = File(dir, "${ProcessHandle.current().pid()}-${UUID.randomUUID()}.cmd").toPath()
            if ("posix" in file.fileSystem.supportedFileAttributeViews()) {
                Files.createDirectories(file.parent, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rwx------")))
                Files.createFile(file, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
            } else {
                Files.createDirectories(file.parent)
                Files.createFile(file)
            }
            file.toFile().deleteOnExit()
            Files.writeString(file, (listOf("@echo off") + lines).joinToString("\r\n", postfix = "\r\n"))
            return file.toFile()
        }
    }

    /** Removes what an earlier run of the app left behind because it was ended by force. */
    fun sweepScripts() = Scripts.sweep()

    /**
     * cmd and most programs it starts write in the code page of their console: with 65001 no character is lost. `!…!` is put
     * in after the line was taken apart, so nothing in the command means anything to the first cmd; the second one removes
     * the variable before it goes on to the command. Full paths, as cmd would look in the folder of the project first.
     */
    private const val CMD_LINE = "\"\"%SystemRoot%\\System32\\chcp.com\" 65001>nul 2>&1&\"%SystemRoot%\\System32\\cmd.exe\" /S /C \"set LEASH_COMMAND=&!LEASH_COMMAND!\"\""
    /** CreateProcess takes 32,767 characters, cmd 8,191 in a line. */
    private const val MAX_LINE = 32_700
    private const val MAX_CMD_LINE = 8_000
    private const val MAX_VARIABLE = 30_000
}
