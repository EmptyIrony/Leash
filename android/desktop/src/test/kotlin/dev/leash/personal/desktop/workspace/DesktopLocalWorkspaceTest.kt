package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.DemoBridge
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.core.protocol.WorkspaceAbility
import dev.leash.personal.core.protocol.WorkspaceAnnounceFrame
import dev.leash.personal.core.protocol.WorkspaceBashArgs
import dev.leash.personal.core.protocol.WorkspaceCommandArgs
import dev.leash.personal.core.protocol.WorkspaceContext
import dev.leash.personal.core.protocol.WorkspaceRequestKind
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import dev.leash.personal.core.protocol.decodeProtocol
import dev.leash.personal.core.protocol.decodeResult
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class DesktopLocalWorkspaceTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun executorEnforcesPathConfinementAndRunsWorkspaceTools() {
        val home = Files.createTempDirectory("leash-desk-ws-").toFile()
        val root = File(home, "project").apply { mkdirs() }
        File(home, "secret.txt").writeText("not yours")
        try {
            val executor = DesktopLocalWorkspaceExecutor()
            val mcp = DesktopLocalMcpManager()
            val cfg = DesktopLocalWorkspaceConfig(enabled = true, allowedRoots = listOf(root.absolutePath))

            // Write inside root succeeds.
            val writeResp = executor.execute(
                WorkspaceRequestPush(
                    id = "r1",
                    kind = WorkspaceRequestKind.WorkspaceTool,
                    root = root.absolutePath,
                    payload = ToolCalls.write("src/hello.txt", "line1\nline2\n"),
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue("write ok: ${writeResp.error}", writeResp.ok)

            // Edit inside root succeeds.
            val editResp = executor.execute(
                WorkspaceRequestPush(
                    id = "r2",
                    kind = WorkspaceRequestKind.WorkspaceTool,
                    root = root.absolutePath,
                    payload = ToolCalls.edit("src/hello.txt", "line2", "updated"),
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue("edit ok: ${editResp.error}", editResp.ok)

            // Read returns updated line.
            val readResp = executor.execute(
                WorkspaceRequestPush(
                    id = "r3",
                    kind = WorkspaceRequestKind.WorkspaceTool,
                    root = root.absolutePath,
                    payload = ToolCalls.read("src/hello.txt"),
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue(readResp.ok)
            val text = json.parseToJsonElement(readResp.payload!!).jsonObject["text"]!!.jsonPrimitive.content
            assertTrue("expected updated text, got $text", "updated" in text)

            // Path escape is rejected.
            val escapeResp = executor.execute(
                WorkspaceRequestPush(
                    id = "r4",
                    kind = WorkspaceRequestKind.WorkspaceTool,
                    root = root.absolutePath,
                    payload = ToolCalls.read("../secret.txt"),
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertFalse("path escape must fail", escapeResp.ok)
            assertTrue(escapeResp.error!!.contains("escapes", ignoreCase = true))

            // Inspector Browse returns src directory.
            val browseResp = executor.execute(
                WorkspaceRequestPush(
                    id = "r5",
                    kind = WorkspaceRequestKind.Browse,
                    root = root.absolutePath,
                    payload = """{}""",
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue("browse ok: ${browseResp.error}", browseResp.ok)
            val dirs = json.parseToJsonElement(browseResp.payload!!).jsonObject["dirs"]!!.jsonArray.map { it.jsonPrimitive.content }
            assertEquals(listOf("src"), dirs)
        } finally {
            home.deleteRecursively()
        }
    }

    @Test
    fun theProjectsContextIsToldOnlyOfAPermittedFolder() {
        val home = Files.createTempDirectory("leash-desk-context-").toRealPath().toFile()
        val root = File(home, "project").apply { mkdirs() }
        File(root, "CLAUDE.md").writeText("Use tabs.")
        File(home, "other").mkdirs()
        fun ask(folder: String) = DesktopLocalWorkspaceExecutor().execute(
            WorkspaceRequestPush(
                id = "c1", kind = WorkspaceRequestKind.ProjectContext, root = File(home, folder).path,
                payload = """{"instructions":"claude","maxFileChars":40000,"maxChars":100000}""", timeoutMs = 15_000L,
            ),
            DesktopLocalWorkspaceConfig(enabled = true, allowedRoots = listOf(root.path)),
            DesktopLocalMcpManager(),
        )
        try {
            val answer = ask("project")
            assertTrue("answered: ${answer.error}", answer.ok)
            val context = decodeResult<WorkspaceContext>(json.parseToJsonElement(answer.payload!!), "project context")
            assertEquals(root.path, context.root)
            assertTrue(context.files.any { it.path == File(root, "CLAUDE.md").path && it.text == "Use tabs." })
            assertFalse("a folder nobody permitted", ask("other").ok)
        } finally {
            home.deleteRecursively()
        }
    }

    @Test
    fun skillScannerParsesFrontmatterAndConfinesReadSkill() {
        val dir = Files.createTempDirectory("leash-skills-").toFile()
        try {
            val skillDir = File(dir, "win-gpu").apply { mkdirs() }
            File(skillDir, "SKILL.md").writeText(
                """
                ---
                name: win-gpu-build
                description: Build GPU shaders on Windows 9070Ti
                ---
                # Instructions
                Run cmake --build .
                """.trimIndent(),
            )
            val found = DesktopLocalSkillScanner.scan(listOf(dir.absolutePath))
            assertEquals(1, found.size)
            assertEquals("win-gpu-build", found[0].name)
            assertEquals("Build GPU shaders on Windows 9070Ti", found[0].description)

            val content = DesktopLocalSkillScanner.readSkill(
                name = "win-gpu-build",
                relativeFile = null,
                skillPaths = listOf(dir.absolutePath),
                disabledSkills = emptySet(),
                projectRoot = null,
            )
            assertTrue("cmake --build" in content)

            // Escaping skill directory must fail.
            val escaped = runCatching {
                DesktopLocalSkillScanner.readSkill(
                    name = "win-gpu-build",
                    relativeFile = "../outside.txt",
                    skillPaths = listOf(dir.absolutePath),
                    disabledSkills = emptySet(),
                    projectRoot = null,
                )
            }
            assertTrue("skill path escape must throw", escaped.isFailure)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun worktreeExecutorCreatesStatusesMergesAndRemovesManagedWorktrees() {
        val repo = Files.createTempDirectory("leash-desk-wt-repo-").toFile()
        val worktrees = Files.createTempDirectory("leash-desk-wt-base-").toFile()
        val projectId = "proj_a"
        val taskA = "task_a"
        val taskB = "task_b"
        fun git(dir: File, vararg args: String) {
            val pb = ProcessBuilder(listOf("git") + args).directory(dir)
            pb.environment()["LC_ALL"] = "C"
            pb.environment()["GIT_AUTHOR_NAME"] = "Test"
            pb.environment()["GIT_AUTHOR_EMAIL"] = "test@example.com"
            pb.environment()["GIT_COMMITTER_NAME"] = "Test"
            pb.environment()["GIT_COMMITTER_EMAIL"] = "test@example.com"
            val p = pb.start()
            val out = p.inputStream.bufferedReader().readText() + p.errorStream.bufferedReader().readText()
            assertEquals("git ${args.joinToString(" ")} failed: $out", 0, p.waitFor())
        }
        try {
            git(repo, "init", "-b", "main")
            git(repo, "config", "user.name", "Test")
            git(repo, "config", "user.email", "test@example.com")
            git(repo, "config", "core.autocrlf", "false")
            File(repo, "README.md").writeText("hello\n")
            git(repo, "add", "README.md")
            git(repo, "commit", "-m", "init")

            val commands = DesktopLocalCommands(File(worktrees, "commands"))
            val executor = DesktopLocalWorkspaceExecutor(worktreesBase = worktrees, commands = commands)
            val mcp = DesktopLocalMcpManager()
            // Notice allowedRoots ONLY contains the repo root; its managed worktrees under <base>/<proj>/<task> must still be allowed.
            val cfg = DesktopLocalWorkspaceConfig(enabled = true, allowedRoots = listOf(repo.absolutePath))

            // 1. Create worktree for taskA.
            val createResp = executor.execute(
                WorkspaceRequestPush(
                    id = "wt-create-a",
                    kind = WorkspaceRequestKind.Worktree,
                    root = repo.absolutePath,
                    payload = """{"op":"create","args":[${jsonString(repo.absolutePath)},"$projectId","$taskA","leash/task-a"]}""",
                    timeoutMs = 30_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue("worktree create ok: ${createResp.error}", createResp.ok)
            val created = json.parseToJsonElement(createResp.payload!!).jsonObject
            assertTrue("supported", created["supported"]!!.jsonPrimitive.content == "true")
            val wtPath = created["path"]!!.jsonPrimitive.content
            val wtRoot = created["root"]!!.jsonPrimitive.content
            val wtBranch = created["branch"]!!.jsonPrimitive.content
            val base = created["base"]!!.jsonPrimitive.content
            val baseHead = created["baseHead"]!!.jsonPrimitive.content
            assertTrue("worktree dir exists", File(wtPath).isDirectory)

            // 2. Writing a file inside the managed worktree succeeds via WorkspaceTool even though allowedRoots only has repo.
            val writeResp = executor.execute(
                WorkspaceRequestPush(
                    id = "wt-write-a",
                    kind = WorkspaceRequestKind.WorkspaceTool,
                    root = wtPath,
                    payload = ToolCalls.write("feature.txt", "from-worktree\n"),
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue("write in managed worktree ok: ${writeResp.error}", writeResp.ok)
            git(File(wtPath), "add", "feature.txt")
            git(File(wtPath), "commit", "-m", "add feature")

            // 3. Status reports ahead == 1 and clean.
            val statusResp = executor.execute(
                WorkspaceRequestPush(
                    id = "wt-status-a",
                    kind = WorkspaceRequestKind.Worktree,
                    root = wtPath,
                    payload = """{"op":"status","args":[${jsonString(wtPath)},${jsonString(base)},${jsonString(baseHead)}]}""",
                    timeoutMs = 30_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue("status ok: ${statusResp.error}", statusResp.ok)
            val statusObj = json.parseToJsonElement(statusResp.payload!!).jsonObject
            assertEquals("1", statusObj["ahead"]!!.jsonPrimitive.content)
            assertEquals("false", statusObj["dirty"]!!.jsonPrimitive.content)

            // 4. Non-force remove refuses while unmerged.
            val unmergedResp = executor.execute(
                WorkspaceRequestPush(
                    id = "wt-rm-a",
                    kind = WorkspaceRequestKind.Worktree,
                    root = wtRoot,
                    payload = """{"op":"remove","args":[${jsonString(wtRoot)},${jsonString(wtPath)},${jsonString(wtBranch)},${jsonString(base)},${jsonString(baseHead)},""]}""",
                    timeoutMs = 30_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue(unmergedResp.ok)
            val unmergedObj = json.parseToJsonElement(unmergedResp.payload!!).jsonObject
            assertEquals("false", unmergedObj["removed"]!!.jsonPrimitive.content)
            assertEquals("unmerged", unmergedObj["reason"]!!.jsonPrimitive.content)

            // 5. Merge integrates commit into main and removes the worktree.
            val mergeResp = executor.execute(
                WorkspaceRequestPush(
                    id = "wt-merge-a",
                    kind = WorkspaceRequestKind.Worktree,
                    root = wtRoot,
                    payload = """{"op":"merge","args":[${jsonString(wtRoot)},${jsonString(wtPath)},${jsonString(wtBranch)}]}""",
                    timeoutMs = 30_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue("merge ok: ${mergeResp.error}", mergeResp.ok)
            val mergeObj = json.parseToJsonElement(mergeResp.payload!!).jsonObject
            assertEquals("true", mergeObj["merged"]!!.jsonPrimitive.content)
            assertEquals("true", mergeObj["removed"]!!.jsonPrimitive.content)
            assertTrue("merged file present in repo", File(repo, "feature.txt").readText().contains("from-worktree"))
            assertFalse("worktree directory removed", File(wtPath).exists())

            // 6. Create taskB, make dirty file, force remove cleans up both directory and branch.
            val createB = executor.execute(
                WorkspaceRequestPush(
                    id = "wt-create-b",
                    kind = WorkspaceRequestKind.Worktree,
                    root = repo.absolutePath,
                    payload = """{"op":"create","args":[${jsonString(repo.absolutePath)},"$projectId","$taskB","leash/task-b"]}""",
                    timeoutMs = 30_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue(createB.ok)
            val createdB = json.parseToJsonElement(createB.payload!!).jsonObject
            val wtPathB = createdB["path"]!!.jsonPrimitive.content
            val wtBranchB = createdB["branch"]!!.jsonPrimitive.content
            File(wtPathB, "scratch.txt").writeText("dirty")

            // While a command runs in it, neither merge nor a forced remove touches it.
            val running = commands.start(DesktopLocalJobs.Job(), "claude:s1", WorkspaceBashArgs(command = "sleep 30", timeoutMs = 60_000L, maxBytes = 0, background = true), File(wtPathB).toPath().toRealPath(), "auto")
            for ((op, end) in listOf("merge" to "", "remove" to ""","","","force"""")) {
                val refused = executor.execute(
                    WorkspaceRequestPush(
                        id = "wt-busy-$op",
                        kind = WorkspaceRequestKind.Worktree,
                        root = wtRoot,
                        payload = """{"op":"$op","args":[${jsonString(wtRoot)},${jsonString(wtPathB)},${jsonString(wtBranchB)}$end]}""",
                        timeoutMs = 30_000L,
                    ),
                    cfg,
                    mcp,
                )
                assertTrue("$op answered: ${refused.error}", refused.ok)
                val said = json.parseToJsonElement(refused.payload!!).jsonObject
                assertEquals("busy" to "sleep 30", said["reason"]!!.jsonPrimitive.content to said["message"]!!.jsonPrimitive.content)
                assertTrue(File(wtPathB, "scratch.txt").exists())
            }
            commands.stop("claude:s1", WorkspaceCommandArgs(running.id, waitMs = 0, maxBytes = 0))

            val forceRm = executor.execute(
                WorkspaceRequestPush(
                    id = "wt-rm-b",
                    kind = WorkspaceRequestKind.Worktree,
                    root = wtRoot,
                    payload = """{"op":"remove","args":[${jsonString(wtRoot)},${jsonString(wtPathB)},${jsonString(wtBranchB)},${jsonString(base)},${jsonString(baseHead)},"force"]}""",
                    timeoutMs = 30_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue("force remove ok: ${forceRm.error}", forceRm.ok)
            val forceRmObj = json.parseToJsonElement(forceRm.payload!!).jsonObject
            assertEquals("true", forceRmObj["removed"]!!.jsonPrimitive.content)
            assertEquals("true", forceRmObj["branchGone"]!!.jsonPrimitive.content)
            assertFalse("taskB worktree removed", File(wtPathB).exists())
        } finally {
            worktrees.deleteRecursively()
            repo.deleteRecursively()
        }
    }

    @Test
    fun writeRejectsExistingSymlinkEscapeAndDanglingSymlink() {
        val root = Files.createTempDirectory("leash-desk-sym-root-").toFile()
        val outside = Files.createTempDirectory("leash-desk-sym-out-").toFile()
        try {
            val secret = File(outside, "secret.txt").apply { writeText("keep-me") }
            val linkToOutside = File(root, "escape.txt").toPath()
            val danglingLink = File(root, "dangling.txt").toPath()
            val links = runCatching {
                Files.createSymbolicLink(linkToOutside, secret.toPath())
                Files.createSymbolicLink(danglingLink, File(outside, "new-outside.txt").toPath())
            }
            assumeTrue("Windows lets only some users make links", links.isSuccess)

            val executor = DesktopLocalWorkspaceExecutor()
            val mcp = DesktopLocalMcpManager()
            val cfg = DesktopLocalWorkspaceConfig(enabled = true, allowedRoots = listOf(root.absolutePath))

            val r1 = executor.execute(
                WorkspaceRequestPush(
                    id = "sym-1",
                    kind = WorkspaceRequestKind.WorkspaceTool,
                    root = root.absolutePath,
                    payload = ToolCalls.write("escape.txt", "pwned"),
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertFalse("Write through outside symlink must fail", r1.ok)
            assertEquals("keep-me", secret.readText())

            val r2 = executor.execute(
                WorkspaceRequestPush(
                    id = "sym-2",
                    kind = WorkspaceRequestKind.WorkspaceTool,
                    root = root.absolutePath,
                    payload = ToolCalls.write("dangling.txt", "pwned"),
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertFalse("Write through dangling symlink must fail", r2.ok)
            assertFalse("Outside target must not be created", File(outside, "new-outside.txt").exists())
        } finally {
            root.deleteRecursively()
            outside.deleteRecursively()
        }
    }

    @Test
    fun concurrentEditsOnSameFilePreserveAllUpdates() {
        val root = Files.createTempDirectory("leash-desk-conc-").toFile()
        try {
            val n = 8
            val target = File(root, "shared.txt")
            target.writeText((0 until n).joinToString("\n") { "item_$it=old" } + "\n")

            val executor = DesktopLocalWorkspaceExecutor()
            val mcp = DesktopLocalMcpManager()
            val cfg = DesktopLocalWorkspaceConfig(enabled = true, allowedRoots = listOf(root.absolutePath))

            val errors = java.util.Collections.synchronizedList(mutableListOf<String>())
            val threads = (0 until n).map { i ->
                Thread {
                    val res = executor.execute(
                        WorkspaceRequestPush(
                            id = "edit-$i",
                            kind = WorkspaceRequestKind.WorkspaceTool,
                            root = root.absolutePath,
                            payload = ToolCalls.edit("shared.txt", "item_$i=old", "item_$i=new"),
                            timeoutMs = 10_000L,
                        ),
                        cfg,
                        mcp,
                    )
                    if (!res.ok) errors.add("edit $i failed: ${res.error}")
                }
            }
            threads.forEach { it.start() }
            threads.forEach { it.join(10_000) }

            assertTrue("All concurrent edits must succeed: $errors", errors.isEmpty())
            val finalContent = target.readText()
            for (i in 0 until n) {
                assertTrue("Missing update for item_$i in:\n$finalContent", "item_$i=new" in finalContent)
            }
        } finally {
            root.deleteRecursively()
        }
    }

    /** What Claude Code writes for its own tools: absolute paths, a multi-line old_string with \n, an empty one for a new file. */
    @Test
    fun editsAndPathsWorkTheWayClaudeWritesThem() {
        val root = Files.createTempDirectory("leash-desk-edit-").toRealPath().toFile()
        try {
            val executor = DesktopLocalWorkspaceExecutor()
            val cfg = DesktopLocalWorkspaceConfig(enabled = true, allowedRoots = listOf(root.path))
            fun call(payload: String) = executor.execute(
                WorkspaceRequestPush(id = "e-${System.nanoTime()}", kind = WorkspaceRequestKind.WorkspaceTool, root = root.path, payload = payload, timeoutMs = 10_000L),
                cfg, DesktopLocalMcpManager(),
            )
            fun result(payload: String) = call(payload).let { r -> assertTrue("${r.error}", r.ok); json.parseToJsonElement(r.payload!!).jsonObject.mapValues { it.value.toString() } }
            val file = File(root, "win.txt")
            file.writeText("first\r\nsecond\r\nthird\r\n")
            assertEquals("1", result(ToolCalls.edit(file.path, "second\nthird", "SECOND\n2.5\nTHIRD"))["replaced"])
            assertEquals("first\r\nSECOND\r\n2.5\r\nTHIRD\r\n", file.readText())

            file.writeText("a b a")
            assertTrue(call(ToolCalls.edit("win.txt", "a", "c")).error!!.startsWith("Found 2 matches"))
            assertEquals("2", result(ToolCalls.edit("win.txt", "a", "$1", all = true))["replaced"])
            assertEquals("$1 b $1", file.readText())
            assertTrue(call(ToolCalls.edit("win.txt", "absent", "c")).error!!.startsWith("String to replace not found"))
            assertTrue(call(ToolCalls.edit("gone.txt", "a", "c")).error!!.contains("does not exist"))

            assertEquals("true", result(ToolCalls.edit("sub/new.txt", "", "made"))["created"])
            assertEquals("made", File(root, "sub/new.txt").readText())
            assertTrue(call(ToolCalls.edit("sub/new.txt", "", "again")).error!!.contains("already exists"))
            assertEquals("false", result(ToolCalls.write(File(root, "sub/new.txt").path, "over"))["created"])
            assertFalse(call(ToolCalls.write(File(root.parentFile, "beside.txt").path, "x")).ok)

            val gbk = File(root, "gbk.txt").apply { writeBytes("数据".toByteArray(java.nio.charset.Charset.forName("GBK"))) }
            assertTrue("what is not UTF-8 is not rewritten as if it were", call(ToolCalls.edit(gbk.path, "a", "b")).error!!.contains("not UTF-8"))
            assertTrue(call("""{"tool":"Read","arguments":{"path":"a"}}""").error!!.contains("malformed"))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun sameComputerIsRefusedWithoutReadingFilesAndNotAnnounced() {
        val dir = Files.createTempDirectory("leash-desk-same-").toFile()
        val cfgFile = File(dir, "workspace.json")
        val cfg = DesktopLocalWorkspaceConfig(enabled = true, allowedRoots = listOf(dir.absolutePath))
        DesktopLocalWorkspaceConfig.save(cfg, cfgFile)
        val executor = DesktopLocalWorkspaceExecutor()
        val mcp = DesktopLocalMcpManager()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val resp = executor.execute(
                WorkspaceRequestPush(
                    id = "same-1",
                    kind = WorkspaceRequestKind.SameComputer,
                    root = "",
                    payload = """{"id":"0123456789abcdef0123456789abcdef"}""",
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertFalse("SameComputer must be refused on desktop", resp.ok)
            assertEquals(null, resp.payload)
            assertTrue("refusal must carry an error message", !resp.error.isNullOrBlank())

            val sent = mutableListOf<JsonElement>()
            val demo = DemoBridge(scope)
            val link = object : BridgeLink by demo {
                override fun send(frame: JsonElement) {
                    sent += frame
                }
            }
            val model = AppModel(scope, InMemorySettingsStore(Settings(useDemo = true)), realLink = link, demoLink = { link })
            model.start()
            runBlocking {
                withTimeout(5_000) { model.state.first { it.isConnected } }
            }
            val controller = DesktopLocalWorkspaceController(model, scope, configFile = cfgFile, autoBind = false)
            controller.announceCurrentState()
            val announceJson = sent.lastOrNull { (it as? JsonObject)?.get("op")?.jsonPrimitive?.content == "workspace_announce" }
            assertTrue("expected workspace_announce frame", announceJson != null)
            val announced = decodeProtocol<WorkspaceAnnounceFrame>(announceJson!!, "workspace_announce")!!
            assertFalse("desktop must not announce SameComputer", WorkspaceAbility.SameComputer in announced.abilities.orEmpty())
            assertTrue("desktop still announces Tools", WorkspaceAbility.Tools in announced.abilities.orEmpty())
        } finally {
            scope.cancel()
            dir.deleteRecursively()
        }
    }

    private fun jsonString(s: String): String =
        "\"" + s.replace("\\", "\\\\").replace("\"", "\\\"") + "\""
}
