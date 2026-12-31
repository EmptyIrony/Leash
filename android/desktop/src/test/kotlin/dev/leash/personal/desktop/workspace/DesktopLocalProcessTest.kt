package dev.leash.personal.desktop.workspace

import dev.leash.personal.desktop.workspace.ToolCalls.bashArgs
import java.io.File
import java.nio.file.Files
import java.util.Base64
import java.util.concurrent.TimeUnit
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** What this app hands to another program arrives there to the letter. Real programs answer: CI runs this on Windows too. */
class DesktopLocalProcessTest {
    private val windows = File.separatorChar == '\\'
    private val folder = Files.createTempDirectory("leash process & more-").toRealPath()

    @After fun tearDown() { folder.toFile().deleteRecursively() }

    private fun run(shell: String, command: String) = DesktopLocalShell.run(DesktopLocalJobs.Job(), bashArgs(command, 90_000, 1_000_000), folder, shell)

    private class Case(val command: String, val output: String, val exitCode: Int = 0)

    private fun check(shell: String, cases: List<Case>, also: () -> List<String> = { emptyList() }, explain: () -> String = { "" }) {
        val wrong = cases.mapNotNull { c ->
            val r = run(shell, c.command)
            if (r.output == c.output && r.exitCode == c.exitCode) null
            else "${c.command.take(300)}\n  wanted ${c.exitCode}: ${visible(c.output)}\n  got    ${r.exitCode}: ${visible(r.output)}"
        } + also()
        if (wrong.isNotEmpty()) throw AssertionError("$shell:\n${wrong.joinToString("\n")}\n${explain()}")
    }

    private fun visible(text: String) = text.replace("\r", "<CR>").replace("\n", "<LF>").take(600)

    /** The shell that has to be there: on a developer's Windows without Git the test is skipped, on CI it fails. */
    private fun bash(): String {
        val there = DesktopLocalShell.shell("git-bash").kind == DesktopLocalShell.Kind.Posix
        if (System.getenv("CI") != null) assertTrue("Git Bash is missing on this runner", there)
        assumeTrue("needs Git Bash", there)
        return if (windows) "git-bash" else "bash"
    }

    // MARK: - Shells

    @Test fun bashGetsEveryCommandToTheLetter() {
        val shell = bash()
        val all = "a b 'c' \\ \\\\ \$HOME `id` 100% %PATH% ^ & | < > ! * ? ~ /c/x C:\\y\\ 中文 😀"
        check(shell, listOf(
            Case("""echo "double quoted  words" 'single  quoted'""", "double quoted  words single  quoted\n"),
            Case("""printf '%s\n' "a b" 'c "d" e' f\ g""", "a b\nc \"d\" e\nf g\n"),
            Case(""""printf" "a b"""", "a b"),
            Case("""'printf' '%s' 'a "b"'""", "a \"b\""),
            Case("""printf %s "say \"hi there\"" \\ "C:\\dir name\\"""", "say \"hi there\"\\C:\\dir name\\"),
            Case("""printf '%s' 'back\"slash' 'at the end\'""", "back\\\"slashat the end\\"),
            Case("printf '%s' '${all.replace("'", "'\\''")}'", all),
            Case("""x="a  b"; printf '%s' "${'$'}x" "$(printf 'in  ner')" "`printf 'o  ld'`" "${'$'}{#x}"""", "a  bin  nero  ld4"),
            Case("true && printf one | cat; false || printf two; (printf 3 >&2) 2>&1", "onetwo3"),
            Case("printf 'one two\\n'\nprintf \"three\nfour\"\n", "one two\nthree\nfour"),
            Case("cat <<'EOF'\n$all \"x\"\n  \$(no)\nEOF\nprintf end", "$all \"x\"\n  \$(no)\nend"),
            Case("cat <<EOF\n$((1 + 2)) \"q\"\nEOF", "3 \"q\"\n"),
            Case("printf '%s' /c/Windows //x 'a;b' 'C:/x;/y'", "/c/Windows//xa;bC:/x;/y"),
            Case("# only a comment \"\nprintf x # \"another", "x"),
            Case("printf '%s' '${"long 中 ".repeat(20_000)}'", "long 中 ".repeat(20_000)),
            Case("printf '%s' '${"😀".repeat(40_001)}' | wc -c | tr -d ' \\n'", "160004"),
            Case("env | grep -c LEASH_COMMAND", "0\n", exitCode = 1),
            Case("printf x; exit 7", "x", exitCode = 7),
            Case("sh -c 'exit 5'", "", exitCode = 5),
            Case("cat; printf 'no input'", "no input"),
        ))
        assertEquals("a syntax error", 2, run(shell, "echo \"never closed").exitCode)
        assertEquals("the login profile is read", "yes", run(shell, "shopt -q login_shell && printf yes").output)
    }

    @Test fun powerShellGetsEveryCommandToTheLetter() {
        assumeTrue(windows)
        val all = "a b \"c\" \\ \\\\ \$HOME `n 100% %PATH% ^ & | < > ! 中文 😀 C:\\y\\"
        val errors = {
            val merged = run("powershell", "Write-Error 'it is \"broken\"'")
            val apart = DesktopLocalShell.start("Get-Date | Out-Null; 'out'; Get-Item 'no such'", folder, "powershell", apart = true)
            val out = apart.inputStream.reader().readText()
            val err = apart.errorStream.reader().readText()
            val long = runCatching { run("powershell", "'${"x".repeat(33_000)}'") }.exceptionOrNull()?.message.orEmpty()
            listOfNotNull(
                "an error: ${merged.exitCode} ${visible(merged.output)}".takeUnless { merged.exitCode == 1 && "it is \"broken\"" in merged.output && "CLIXML" !in merged.output },
                "an error apart: ${visible(out)} / ${visible(err)}".takeUnless { out == "out\r\n" && err.startsWith("Get-Item : ") && "CLIXML" !in err },
                "a long one: $long".takeUnless { "too long" in long },
            )
        }
        check("powershell", also = errors, cases = listOf(
            Case("""Write-Output "double quoted  words"""", "double quoted  words\r\n"),
            Case(""""a  b"""", "a  b\r\n"),
            Case("""'it''s "quoted"'""", "it's \"quoted\"\r\n"),
            Case("'$all'", "$all\r\n"),
            Case("""${'$'}x = "a  b"; "${'$'}x $(1 + 1) `"q`" $(${'$'}x.Length)"""", "a  b 2 \"q\" 4\r\n"),
            Case("1..3 | ForEach-Object { \$_ * 2 } | Where-Object { \$_ -gt 2 }", "4\r\n6\r\n"),
            Case("Write-Output one\nif (\$true) {\n  Write-Output \"two 2\"\n}\n", "one\r\ntwo 2\r\n"),
            Case("@'\n$all\n'@", "$all\r\n"),
            Case("'${"long 中 ".repeat(4_000)}'", "long 中 ".repeat(4_000) + "\r\n"),
            Case("[Console]::Error.WriteLine('an \"error\"')", "an \"error\"\r\n"),
            Case("Write-Progress -Activity 'a b' -Status s -PercentComplete 50; 'done'", "done\r\n"),
            Case("\$ProgressPreference='Continue'; Write-Progress -Activity 'a b' -Status s -PercentComplete 50; 'done'", "done\r\n"),
            Case("'x'; exit 7", "x\r\n", exitCode = 7),
            Case("cmd /c exit 3", "", exitCode = 1),
        ))
    }

    @Test fun cmdGetsEveryCommandToTheLetter() {
        assumeTrue(windows)
        check("cmd", explain = ::codePages, cases = listOf(
            Case("""echo "double quoted  words" 'single'""", "\"double quoted  words\" 'single'\r\n"),
            Case(""""%SystemRoot%\System32\cmd.exe" /c echo "a  b"""", "\"a  b\"\r\n"),
            Case("""echo "a & b | c < d > e ^ f" ^& ^| ^< ^> ^^ $ ` ! 中文 😀""", "\"a & b | c < d > e ^ f\" & | < > ^ $ ` ! 中文 😀\r\n"),
            Case("""echo C:\dir name\""", "C:\\dir name\\\r\n"),
            Case("""echo "C:\dir name\"""", "\"C:\\dir name\\\"\r\n"),
            Case("""echo \"x\" \\"y z\\"""", "\\\"x\\\" \\\\\"y z\\\\\"\r\n"),
            Case("echo 100% %OS%", "100% Windows_NT\r\n"),
            Case("(echo one)&&echo two||echo three", "one\r\ntwo\r\n"),
            Case("for %i in (1 2) do @echo %i", "1\r\n2\r\n"),
            Case("echo one\necho \"two  2\" 中文 😀\nif 1==1 (\n  echo three\n)\n", "one\r\n\"two  2\" 中文 😀\r\nthree\r\n"),
            Case("echo ${"long 中 ".repeat(1_100)}.", "long 中 ".repeat(1_100) + ".\r\n"),
            Case("echo ${"long ".repeat(1_500)}.", "long ".repeat(1_500) + ".\r\n"),
            Case("if defined LEASH_COMMAND (echo seen) else echo gone", "gone\r\n"),
            Case("exit 7", "", exitCode = 7),
            Case("cmd /c exit 3", "", exitCode = 3),
            Case("echo x\ncmd /c exit 4", "x\r\n", exitCode = 4),
            Case("echo x\nexit /b 5\necho y", "x\r\n", exitCode = 5),
        ))
        for (command in listOf("echo ${"x".repeat(9_000)}", "echo a\necho ${"x".repeat(9_000)}")) {
            val long = runCatching { run("cmd", command) }.exceptionOrNull()?.message.orEmpty()
            assertTrue(long, "too long" in long)
        }
        val scripts = File(DesktopLocalWorkspaceConfig.homeDir(), ".leash/scripts")
        val until = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        fun left() = scripts.list().orEmpty().filter { it.startsWith("${ProcessHandle.current().pid()}-") }
        while (left().isNotEmpty() && System.nanoTime() < until) Thread.sleep(50)
        assertEquals("no batch file stays behind", emptyList<String>(), left())
    }

    /** Ways to have cmd write UTF-8 to a pipe and what each gives here, to tell why a character was lost. */
    private fun codePages(): String {
        fun bytes(vararg words: String, env: Map<String, String> = emptyMap(), input: Boolean = false): String = runCatching {
            val p = ProcessBuilder(*words).redirectErrorStream(true).apply { environment().putAll(env) }.start()
            if (!input) p.outputStream.close()
            val out = p.inputStream.readAllBytes()
            "${p.waitFor()} ${visible(String(out))} [${out.take(60).joinToString(" ") { "%02x".format(it) }}]"
        }.getOrElse { it.toString() }
        fun cmd(line: String) = bytes("cmd.exe", "/D", "/S", "/C", "\"$line\"")
        val batch = folder.resolve("code page.cmd").toFile().apply { writeText("@echo off\r\nchcp 65001\r\necho 中😀\r\n") }
        return listOf(
            "windows ${System.getProperty("os.version")}, native.encoding ${System.getProperty("native.encoding")}, SystemRoot ${System.getenv("SystemRoot")}",
            "where chcp: " + cmd("where chcp"),
            "chcp before, change, after: " + cmd("chcp&chcp 65001&chcp"),
            "echo alone: " + cmd("echo 中😀"),
            "same line: " + cmd("chcp 65001>nul 2>&1&echo 中😀"),
            "same line, not redirected: " + cmd("chcp 65001&echo 中😀"),
            "same line, full path: " + cmd("\"%SystemRoot%\\System32\\chcp.com\" 65001&echo 中😀"),
            "same line, input open: " + bytes("cmd.exe", "/D", "/S", "/C", "\"chcp 65001&echo 中😀\"", input = true),
            "mode: " + cmd("mode con cp select=65001&echo 中😀"),
            "batch file: " + cmd("\"${batch.path}\""),
            "a second cmd: " + cmd("chcp 65001&cmd /D /C echo 中😀"),
            "as the app does it: " + DesktopLocalProcess.cmd("cmd.exe", "chcp&echo 中😀").let { bytes(*it.words.toTypedArray(), env = it.env) },
            "/U (UTF-16): " + bytes("cmd.exe", "/D", "/U", "/S", "/C", "\"echo 中😀\""),
            "a console, by PowerShell: " + bytes("powershell.exe", "-NoProfile", "-Command", "[Console]::OutputEncoding.CodePage;[Console]::OutputEncoding=[Text.Encoding]::UTF8;[Console]::OutputEncoding.CodePage;cmd /D /C chcp"),
        ).joinToString("\n")
    }

    @Test fun aCommandForTheUserKeepsItsErrorsApart() {
        val p = DesktopLocalShell.start("""echo "a  b"; echo "c  d" >&2""", folder, bash(), apart = true)
        assertEquals("a  b\n", p.inputStream.reader().readText())
        assertEquals("c  d\n", p.errorStream.reader().readText())
    }

    // MARK: - Programs

    private fun git(vararg args: String): String {
        val p = DesktopLocalProcess.builder(listOf("git", "-c", "user.name=t", "-c", "user.email=t@example.invalid") + args).directory(folder.toFile()).redirectErrorStream(true).start()
        val said = p.inputStream.reader().readText()
        assertEquals(said, 0, p.waitFor())
        return said
    }

    private fun lastMessage() = git("log", "-1", "--format=%B").trimEnd('\r', '\n')

    @Test fun gitGetsACommitMessageToTheLetter() {
        git("init", "-q")
        val identity = "-c user.name=t -c user.email=t@example.invalid"
        fun commit(shell: String, message: String, expected: String) {
            val r = run(shell, "git $identity commit -q --allow-empty -m $message")
            assertEquals("$shell: ${r.output}", 0, r.exitCode)
            assertEquals(shell, expected, lastMessage())
        }
        commit(bash(), """"fix(app): two  words, \"quoted\" and 中文 😀"""", "fix(app): two  words, \"quoted\" and 中文 😀")
        if (windows) {
            commit("powershell", """"fix(app): two  words and 中文 😀"""", "fix(app): two  words and 中文 😀")
            commit("cmd", """"fix(app): two  words & 中文 😀"""", "fix(app): two  words & 中文 😀")
        }
        for (message in listOf("a b", "say \"hi there\"", "\"all of it\"", "ends in \\", "ends in \\\\\"", "two\n\nlines \"here\"", "a\"b", "%PATH% \$HOME ^ & | < > ! *", "中文 😀")) {
            git("commit", "-q", "--allow-empty", "-m", message)
            assertEquals(message, lastMessage())
        }
    }

    private val hard = listOf(
        "a b", "", "say \"hi there\"", "\"all of it\"", "{\"a b\":\"c\\\\d\"}", "C:\\dir name\\", "C:\\dir\\", "a\\\"b", "ends \\\\\"", "a\"b", "\"", "50%", "%PATH%", "%OS% x",
        "^", "a^&b", "x & y", "|<>", "!OS!", "*", "?.*", "'single quoted'", "a=b", "a,b;c", "tab\there", "(x)", "/c", "~",
    )

    private fun received(command: String, args: List<String>, env: Map<String, String> = emptyMap()): List<String> {
        val config = DesktopLocalMcpServerConfig(id = "x", name = "x", command = command, args = args, env = env)
        val answer = DesktopLocalMcpProcess(config, 60_000, DesktopLocalJobs.Job()).ask(listOf("""{"id":2}"""), 2, "tools/list")
        return answer["result"]!!.jsonObject["content"]!!.jsonArray.map { String(Base64.getDecoder().decode(it.jsonPrimitive.content)) }
    }

    @Test fun anMcpServerGetsItsArgumentsToTheLetter() {
        val withLines = hard + "two\nlines"
        assertEquals(withLines, received(FakeMcpServer.launcher, FakeMcpServer.arguments("arguments") + withLines))
    }

    /** Most servers are started by npx and the like: batch files, found by their names. */
    @Test fun anMcpServerBehindABatchFileGetsThemToo() {
        assumeTrue(windows)
        val shim = folder.resolve("start-it.cmd").toFile()
        shim.writeText("@echo off\r\n\"${FakeMcpServer.launcher}\" %*\r\n")
        val args = FakeMcpServer.arguments("arguments") + hard
        assertEquals("by its path", hard, received(shim.path, args))
        assertEquals("by its name", hard, received("start-it", args, mapOf("PATH" to "$folder;${System.getenv("PATH")}")))
        val refused = runCatching { received(shim.path, args + "two\nlines") }.exceptionOrNull()?.message.orEmpty()
        assertTrue(refused, "line break" in refused)
    }

    // MARK: - The same on paper, on every system

    /** What java.lang.ProcessImpl does to an argument, before and since JDK-8282008. */
    private fun javaLine(args: List<String>, since: Boolean) = args.joinToString(" ") { arg ->
        val quoted = arg.length >= 2 && arg.startsWith("\"") && arg.endsWith("\"") && !(since && arg.endsWith("\\\""))
        if (!quoted && (' ' in arg || '\t' in arg || since && arg.isEmpty())) "\"$arg${"\\".repeat(arg.length - arg.trimEnd('\\').length)}\"" else arg
    }

    /** How a C program on Windows takes its command line apart. */
    private fun parsed(line: String): List<String> {
        val args = mutableListOf<String>()
        var i = 0
        while (i < line.length) {
            if (line[i] == ' ' || line[i] == '\t') { i++; continue }
            val arg = StringBuilder()
            var inside = false
            while (i < line.length && (inside || line[i] != ' ' && line[i] != '\t')) {
                val slashes = line.drop(i).takeWhile { it == '\\' }.length
                i += slashes
                val quote = line.getOrNull(i) == '"'
                arg.append("\\".repeat(if (quote) slashes / 2 else slashes))
                if (quote) {
                    when {
                        slashes % 2 == 1 -> arg.append('"')
                        inside && line.getOrNull(i + 1) == '"' -> { arg.append('"'); i++ }
                        else -> inside = !inside
                    }
                    i++
                } else if (slashes == 0) arg.append(line[i++])
            }
            args += arg.toString()
        }
        return args
    }

    @Test fun quotedArgumentsComeOutOfTheCommandLineAsTheyWere() {
        val args = hard + listOf("two\nlines", "中文 😀", "\\", "\\\\", " ", " \\", "\" \\", "a \\\\\\", "\\\"")
        for (since in listOf(false, true)) {
            assertEquals(args, parsed(javaLine(args.map(DesktopLocalProcess::quoted), since)))
            val forCmd = args.filter { '\n' !in it && '%' !in it }
            assertEquals(forCmd, parsed(forCmd.joinToString(" ", transform = DesktopLocalProcess::quotedForCmd)))
            // cmd's own line has to reach it as it is, and the command is not in it
            assertEquals("echo \"a\" & b", DesktopLocalProcess.cmd("cmd.exe", "echo \"a\" & b\n").env["LEASH_COMMAND"])
            for (line in args.filter { '\n' !in it }.map { DesktopLocalProcess.cmd("cmd.exe", "echo $it").words } + listOf(DesktopLocalProcess.throughCmd("npx", forCmd))) {
                assertEquals(line.joinToString(" "), javaLine(line, since))
            }
            for (command in args) {
                val line = DesktopLocalProcess.powerShell("powershell", command).words
                val got = parsed(javaLine(line, since))
                assertEquals(line.dropLast(1), got.dropLast(1))
                assertTrue(got.last(), got.last().endsWith("(\$false)\n$command"))
            }
            val bash = DesktopLocalProcess.quoted("eval \"unset A; \$A\"")
            assertEquals(bash, javaLine(listOf(bash), since))
        }
    }

    @Test fun noOtherPlaceStartsPrograms() {
        val sources = File("src/main/kotlin").walk().filter { it.extension == "kt" }.toList()
        assertFalse(sources.isEmpty())
        val starts = sources.filter { f -> Regex("""ProcessBuilder\(|\.exec\(""").containsMatchIn(f.readText()) }.map { it.name }
        assertEquals(listOf("DesktopLocalProcess.kt"), starts)
    }
}
