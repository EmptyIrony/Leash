package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceRequestKind
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import dev.leash.personal.core.protocol.WorkspaceResponseFrame
import java.io.File
import java.nio.file.Files
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test

/** Without a list in Settings, a request may work only where the user picked a folder on this computer. */
class DesktopLocalRootsTest {
    private lateinit var home: File
    private lateinit var base: File
    private lateinit var executor: DesktopLocalWorkspaceExecutor
    private val mcp = DesktopLocalMcpManager()

    @Before fun setUp() {
        home = Files.createTempDirectory("leash-roots-").toRealPath().toFile()
        base = File(home, "worktrees")
        executor = DesktopLocalWorkspaceExecutor(worktreesBase = base)
    }

    @After fun tearDown() { home.deleteRecursively() }

    @Test fun aFolderNobodyPickedIsRefused() {
        val folder = folder("project")
        File(folder, "a.txt").writeText("hello")
        val nothingPicked = DesktopLocalWorkspaceConfig(enabled = true)
        for (kind in listOf(WorkspaceRequestKind.WorkspaceTool, WorkspaceRequestKind.Browse, WorkspaceRequestKind.Shell, WorkspaceRequestKind.Worktree)) {
            assertFalse("$kind", request(kind, folder, payloadFor(kind, folder), nothingPicked).ok)
        }
        assertTrue(read(folder, nothingPicked.withPickedRoot(folder.path)).ok)
    }

    @Test fun pickingAFolderAllowsWhatIsInItAndNothingBesideIt() {
        val picked = folder("picked")
        val inside = folder("picked/sub")
        val beside = folder("picked-too")
        listOf(picked, inside, beside).forEach { File(it, "a.txt").writeText("hello") }
        val config = DesktopLocalWorkspaceConfig(enabled = true).withPickedRoot(picked.path)
        assertTrue(read(picked, config).ok)
        assertTrue(read(inside, config).ok)
        assertFalse(read(beside, config).ok)
    }

    /** What a link says decides, before anything follows it: a `..` behind a name stands for all that may not be looked at. */
    @Test fun aLinkIsReadBeforeItIsFollowed() {
        val root = folder("picked")
        File(folder("picked/other"), "a.txt").writeText("needle")
        File(folder("picked/docs"), "a.txt").writeText("needle")
        File(home, "x.txt").writeText("not yours")
        fun link(name: String, target: String) = Files.createSymbolicLink(File(root, name).toPath(), java.nio.file.Path.of(target))
        assumeTrue("Windows lets only some users make links", runCatching { link("bad", "docs/../other"); link("good", "docs"); link("away", home.path) }.isSuccess)
        val config = DesktopLocalWorkspaceConfig(enabled = true).withPickedRoot(root.path)
        assertTrue(read(root, config, "good/a.txt").ok)
        assertTrue(request(WorkspaceRequestKind.WorkspaceTool, root, ToolCalls.write("good/new/b.txt", "b"), config).ok && File(root, "docs/new/b.txt").exists())
        for (name in listOf("bad/a.txt", "away/x.txt")) assertTrue(read(root, config, name).error!!.contains("escapes"))
        for (name in listOf("bad/b.txt", "away/x.txt")) assertFalse(request(WorkspaceRequestKind.WorkspaceTool, root, ToolCalls.write(name, "b"), config).ok)
        val seen = Json.parseToJsonElement(request(WorkspaceRequestKind.Browse, root, "{}", config).payload!!).jsonObject["dirs"].toString()
        assertTrue(seen, "good" in seen && "bad" !in seen)
        assertFalse("nor as the folder to work in", read(File(root, "bad"), config).ok)
        assertFalse(read(File("//host.invalid/share"), config).error!!.isEmpty())
    }

    @Test fun aListInSettingsCountsInsteadOfThePickedFolders() {
        val picked = folder("picked")
        val listed = folder("listed")
        listOf(picked, listed).forEach { File(it, "a.txt").writeText("hello") }
        val config = DesktopLocalWorkspaceConfig(enabled = true, allowedRoots = listOf(listed.path)).withPickedRoot(picked.path)
        assertTrue(read(listed, config).ok)
        assertFalse(read(picked, config).ok)
    }

    @Test fun pickedFoldersAreKeptOnceAndTheWiderOneWins() {
        val outer = folder("work")
        val inner = folder("work/app")
        val start = DesktopLocalWorkspaceConfig()
        assertEquals(start, start.withPickedRoot(File(home, "missing").path))
        val one = start.withPickedRoot(inner.path)
        assertEquals(listOf(inner.path), one.pickedRoots)
        assertEquals(one, one.withPickedRoot(inner.path))
        val wider = one.withPickedRoot(outer.path)
        assertEquals(listOf(outer.path), wider.pickedRoots)
        assertEquals(wider, wider.withPickedRoot(inner.path))
    }

    @Test fun aTaskWorktreeOfAPickedFolderWorksFromStartToMerge() {
        val repo = repository("repo")
        val sub = File(repo, "app")
        // Picked is a folder inside the repository: git still merges into the whole of it.
        val config = DesktopLocalWorkspaceConfig(enabled = true).withPickedRoot(sub.path)
        val made = json(worktree("create", repo, config, sub.path, "p1", "t1", "leash/t1"))
        val path = made.text("path")
        val cwd = made.text("cwd")
        assertTrue(File(cwd).path != File(path).path)
        val write = request(WorkspaceRequestKind.WorkspaceTool, File(cwd), ToolCalls.write("new.txt", "from the task"), config)
        assertTrue("${write.error}", write.ok)
        git(File(path), "add", ".")
        git(File(path), "commit", "-m", "work")
        assertEquals("true", json(worktree("status", repo, config, path, made.text("base"), made.text("baseHead"))).text("exists"))
        assertEquals("true", json(worktree("merge", repo, config, made.text("root"), path, made.text("branch"))).text("merged"))
        assertEquals("from the task", File(sub, "new.txt").readText())
        assertEquals("false", json(worktree("status", repo, config, path, made.text("base"), made.text("baseHead"))).text("exists"))
    }

    @Test fun aWorktreeOfAnotherRepositoryIsRefused() {
        val mine = repository("mine")
        val other = repository("other")
        val all = DesktopLocalWorkspaceConfig(enabled = true).withPickedRoot(other.path)
        val path = json(worktree("create", other, all, other.path, "p2", "t1", "leash/t1")).text("path")
        assertTrue(read(File(path), all, "app/a.txt").ok)

        val config = DesktopLocalWorkspaceConfig(enabled = true).withPickedRoot(mine.path)
        assertFalse(read(File(path), config, "app/a.txt").ok)
        assertFalse(worktree("status", other, config, path, "", "").ok)
        assertFalse(worktree("merge", other, config, other.path, path, "leash/t1").ok)

        // A folder that only claims to belong to the picked repository does not get in either.
        val forged = File(base, "p2/t2").apply { mkdirs() }
        File(forged, "a.txt").writeText("hello")
        File(forged, ".git").writeText("gitdir: ${File(mine, ".git").path}\n")
        assertFalse(read(forged, config).ok)
        val linked = json(worktree("create", mine, config, mine.path, "p3", "t1", "leash/t1")).text("path")
        assertTrue(read(File(linked), config, "app/a.txt").ok)
        File(linked, ".git").copyTo(File(forged, ".git"), overwrite = true)
        assertFalse(read(forged, config).ok)
    }

    // MARK: helpers

    private fun folder(path: String) = File(home, path).apply { mkdirs() }

    private fun repository(name: String): File {
        val repo = folder(name)
        git(repo, "init", "-b", "main")
        git(repo, "config", "user.name", "Test")
        git(repo, "config", "user.email", "test@example.com")
        git(repo, "config", "core.autocrlf", "false")
        File(repo, "app").mkdirs()
        File(repo, "app/a.txt").writeText("hello\n")
        git(repo, "add", ".")
        git(repo, "commit", "-m", "init")
        return repo
    }

    private fun git(dir: File, vararg args: String) {
        val p = ProcessBuilder(listOf("git") + args).directory(dir).redirectErrorStream(true).start()
        val out = p.inputStream.bufferedReader().readText()
        assertEquals("git ${args.joinToString(" ")}: $out", 0, p.waitFor())
    }

    private fun payloadFor(kind: WorkspaceRequestKind, folder: File): String = when (kind) {
        WorkspaceRequestKind.WorkspaceTool -> ToolCalls.read("a.txt")
        WorkspaceRequestKind.Shell -> """{"command":"echo hi"}"""
        WorkspaceRequestKind.Worktree -> worktreePayload("create", listOf(folder.path, "p", "t", "leash/t"))
        else -> "{}"
    }

    private fun read(folder: File, config: DesktopLocalWorkspaceConfig, path: String = "a.txt") =
        request(WorkspaceRequestKind.WorkspaceTool, folder, ToolCalls.read("$path"), config)

    private fun worktree(op: String, root: File, config: DesktopLocalWorkspaceConfig, vararg args: String) =
        request(WorkspaceRequestKind.Worktree, root, worktreePayload(op, args.toList()), config)

    private fun worktreePayload(op: String, args: List<String>): String = buildJsonObject {
        put("op", op)
        put("args", buildJsonArray { args.forEach { add(JsonPrimitive(it)) } })
    }.toString()

    private fun request(kind: WorkspaceRequestKind, root: File, payload: String, config: DesktopLocalWorkspaceConfig): WorkspaceResponseFrame =
        executor.execute(WorkspaceRequestPush(id = "r-${System.nanoTime()}", kind = kind, root = root.path, payload = payload, timeoutMs = 30_000L), config, mcp)

    private fun json(response: WorkspaceResponseFrame): JsonObject {
        assertTrue("${response.error}", response.ok)
        return Json.parseToJsonElement(response.payload!!).jsonObject
    }

    private fun JsonObject.text(key: String): String = getValue(key).jsonPrimitive.content
}
