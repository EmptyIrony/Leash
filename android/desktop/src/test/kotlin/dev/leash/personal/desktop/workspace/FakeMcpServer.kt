package dev.leash.personal.desktop.workspace

import java.io.File
import java.util.Base64
import kotlin.system.exitProcess

/** A stdio MCP server for the tests, run as a process of its own; the first argument says how it behaves. */
object FakeMcpServer {
    val launcher = File(System.getProperty("java.home"), if (File.separatorChar == '\\') "bin/java.exe" else "bin/java").path

    fun arguments(vararg mode: String): List<String> {
        fun source(type: Class<*>) = File(type.protectionDomain.codeSource.location.toURI()).path
        // The launcher looks up every type in this object's functions, so the config class has to be there too.
        val classpath = listOf(source(FakeMcpServer::class.java), source(DesktopLocalMcpServerConfig::class.java), source(Unit::class.java)).distinct().joinToString(File.pathSeparator)
        return listOf("-Xshare:auto", "-cp", classpath, FakeMcpServer::class.java.name) + mode
    }

    fun config(id: String, vararg mode: String) = DesktopLocalMcpServerConfig(id = id, name = id, command = launcher, args = arguments(*mode))

    @JvmStatic
    fun main(args: Array<String>) {
        when (args[0]) {
            "answer" -> answer()
            "late" -> {
                Thread.sleep(6_000)
                answer()
            }
            // Far more than a pipe holds: a server that logs this much stands still unless somebody reads it.
            "noisy" -> {
                repeat(20_000) { System.err.println("log line $it " + "x".repeat(80)) }
                answer()
            }
            "quit" -> {
                System.err.println("no such database")
                exitProcess(3)
            }
            // Starts another process, notes both and never answers.
            "silent" -> {
                child(File(args[1]))
                Thread.sleep(300_000)
            }
            // The same, but quits itself and leaves the other behind, holding the pipes.
            "orphan" -> {
                child(File(args[1]))
                Thread.sleep(1_000)
            }
            // Says what came after its mode.
            "arguments" -> answer(args.drop(1).joinToString(",") { "\"" + Base64.getEncoder().encodeToString(it.toByteArray()) + "\"" })
            // Says the values of the named environment variables.
            "env" -> answer(args.drop(1).joinToString(",") { name -> "\"" + Base64.getEncoder().encodeToString(System.getenv(name).orEmpty().toByteArray()) + "\"" })
            "sleep" -> Thread.sleep(300_000)
        }
    }

    private fun child(pids: File) {
        val started = ProcessBuilder(listOf(launcher) + arguments("sleep")).inheritIO().start()
        pids.writeText("${ProcessHandle.current().pid()} ${started.pid()}")
    }

    private fun answer(content: String = "") {
        while (true) {
            val line = readLine() ?: return
            if ("\"id\":2" !in line) continue
            println("not json, just a greeting")
            println("""{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"echo","annotations":{"readOnlyHint":true}}],"content":[$content]}}""")
            System.out.flush()
        }
    }
}
