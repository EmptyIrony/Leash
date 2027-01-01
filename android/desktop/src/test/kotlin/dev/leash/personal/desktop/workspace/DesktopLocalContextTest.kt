package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceContextArgs
import dev.leash.personal.core.protocol.WorkspaceInstructionScope
import dev.leash.personal.core.protocol.WorkspaceInstructionSet
import dev.leash.personal.core.protocol.WorkspaceShellKind
import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** The same cases as in bridge-rs/src/workspace/context.rs. */
class DesktopLocalContextTest {
    private val top = Files.createTempDirectory("leash-context-").toRealPath()
    private val project = top.resolve("up/proj")

    @After fun tearDown() { top.toFile().deleteRecursively() }

    private fun put(vararg files: Pair<String, String>) = files.forEach { (path, text) ->
        val file = top.resolve(path)
        Files.createDirectories(file.parent)
        Files.writeString(file, text)
    }

    private fun gather(set: WorkspaceInstructionSet, max: Long = 1000) =
        DesktopLocalContext.gather(project, top.resolve("home"), DesktopLocalShell.Shell(DesktopLocalShell.Kind.PowerShell, "powershell.exe"), WorkspaceContextArgs(set, 40, max))

    private fun names(set: WorkspaceInstructionSet) = gather(set).files.map { top.relativize(Path.of(it.path)).toString().replace('\\', '/') }

    @Test fun claudeFilesComeInClaudeCodesOrder() {
        put(
            "home/.claude/CLAUDE.md" to "me @~/more.md", "home/more.md" to "more", "home/.claude/rules/a.md" to "my rule",
            "up/CLAUDE.md" to "above", "up/CLAUDE.local.md" to "above, mine", "outside.md" to "no",
            "up/proj/CLAUDE.md" to "see @docs/x.md and @../../outside.md but not `@docs/y.md`\n```\n@docs/y.md\n```\nmail a@docs/y.md",
            "up/proj/docs/x.md" to "x @x.md", "up/proj/docs/y.md" to "y", "up/proj/AGENTS.md" to "for others",
            "up/proj/.claude/rules/sub/r.md" to "r", "up/proj/.claude/rules/p.md" to "---\npaths:\n  - \"src/**\"\n---\nonly there",
        )
        assertEquals(
            listOf(
                "home/.claude/CLAUDE.md", "home/more.md", "home/.claude/rules/a.md", "up/CLAUDE.md", "up/CLAUDE.local.md",
                "up/proj/CLAUDE.md", "up/proj/docs/x.md", "up/proj/.claude/rules/p.md", "up/proj/.claude/rules/sub/r.md",
            ),
            names(WorkspaceInstructionSet.Claude),
        )
        val c = gather(WorkspaceInstructionSet.Claude)
        assertEquals(listOf(WorkspaceInstructionScope.User, WorkspaceInstructionScope.Local, WorkspaceInstructionScope.Project), listOf(0, 4, 5).map { c.files[it].scope })
        assertEquals("\"src/**\"" to "only there", c.files[7].onlyFor to c.files[7].text)
        assertTrue(c.omitted.size == 1 && c.omitted[0].endsWith("outside.md"))
        assertTrue(c.files[5].cut && c.files[5].text.length <= 40)
        assertEquals(WorkspaceShellKind.PowerShell to "powershell.exe", c.shell to c.shellProgram)
        assertTrue(c.system.isNotEmpty())
        assertNull("not a repository", c.git)
    }

    @Test fun agentsFilesStartAtTheTopOfTheRepository() {
        put(
            "AGENTS.md" to "not in the repository", "up/.git/HEAD" to "ref: refs/heads/main", "up/AGENTS.md" to "top", "up/proj/AGENTS.md" to "here",
            "up/proj/AGENTS.override.md" to "instead", "home/.codex/AGENTS.md" to "mine", "up/proj/CLAUDE.md" to "for claude",
        )
        assertEquals(listOf("up/AGENTS.md", "up/proj/AGENTS.md"), names(WorkspaceInstructionSet.Agents))
        assertEquals(listOf("home/.codex/AGENTS.md", "up/AGENTS.md", "up/proj/AGENTS.override.md"), names(WorkspaceInstructionSet.Codex))
        val short = gather(WorkspaceInstructionSet.Agents, max = 3)
        assertEquals("what does not fit is named", 1 to 1, short.files.size to short.omitted.size)
    }

    @Test fun aFolderWithoutClaudeMdGivesItsAgentsMd() {
        put("up/proj/AGENTS.md" to "\uFEFFfor all", "up/CLAUDE.md" to "above", "up/AGENTS.md" to "not this")
        assertEquals(listOf("up/CLAUDE.md", "up/proj/AGENTS.md"), names(WorkspaceInstructionSet.Claude))
        assertEquals("without the mark Windows editors put first", "for all", gather(WorkspaceInstructionSet.Claude).files[1].text)
    }

    @Test fun aClaudeFolderThatIsALinkHidesNoAgentsMd() {
        put("up/proj/AGENTS.md" to "agents", "up/proj/shared/settings.json" to "{}")
        assumeTrue("Windows lets only some users make links", runCatching { Files.createSymbolicLink(project.resolve(".claude"), Path.of("shared")) }.isSuccess)
        assertEquals(listOf("up/proj/AGENTS.md"), names(WorkspaceInstructionSet.Claude))
        put("up/proj/shared/CLAUDE.md" to "claude")
        assertEquals(listOf("up/proj/.claude/CLAUDE.md"), names(WorkspaceInstructionSet.Claude))
    }

    @Test fun linksDoNotLeadOutOfTheFolder() {
        put("home/.ssh/id" to "secret", "up/proj/README.md" to "read me", "up/proj/.claude/rules/x.txt" to "")
        val links = runCatching {
            Files.createSymbolicLink(project.resolve("CLAUDE.md"), top.resolve("home/.ssh/id"))
            Files.createSymbolicLink(project.resolve("CLAUDE.local.md"), Path.of("README.md"))
            Files.createSymbolicLink(project.resolve(".claude/rules/h"), top.resolve("home"))
        }
        assumeTrue("Windows lets only some users make links", links.isSuccess)
        val c = gather(WorkspaceInstructionSet.Claude)
        assertEquals(listOf("up/proj/CLAUDE.local.md"), names(WorkspaceInstructionSet.Claude))
        assertTrue(c.omitted.any { it.endsWith("CLAUDE.md") } && "secret" !in c.toString())
    }

    @Test fun anImportToAnotherComputerIsNotLookedAt() {
        val named = listOf("//host.invalid/share/x.md", "\\\\host.invalid\\share\\x.md", "~//host.invalid/x.md", "\\\\?\\UNC\\host.invalid\\share\\x.md", "C:/other/x.md")
        put("up/proj/CLAUDE.md" to named.joinToString("\n") { "@$it" } + "\n@docs/x.md", "up/proj/docs/x.md" to "x")
        // the names go through whole: `@\\\\` starts with neither a letter nor a slash and is no import at all
        val c = gather(WorkspaceInstructionSet.Claude)
        assertEquals(listOf("up/proj/CLAUDE.md", "up/proj/docs/x.md"), names(WorkspaceInstructionSet.Claude))
        assertEquals(named.filter { it[0] != '\\' }, c.omitted)
    }

    @Test fun aLinkToAnotherComputerIsNotFollowed() {
        put("up/proj/README.md" to "read me", "up/proj/.claude/x" to "")
        val links = runCatching {
            Files.createSymbolicLink(project.resolve("CLAUDE.md"), Path.of("//host.invalid/share/x.md"))
            Files.createSymbolicLink(project.resolve(".claude/rules"), Path.of("//host.invalid/share"))
        }
        assumeTrue("Windows lets only some users make links", links.isSuccess)
        val c = gather(WorkspaceInstructionSet.Claude)
        assertEquals(emptyList<String>() to listOf(project.resolve("CLAUDE.md").toString()), c.files.map { it.path } to c.omitted)
    }

    private fun git(vararg args: String) = assertEquals(
        0, ProcessBuilder(listOf("git", "-c", "user.name=t", "-c", "user.email=t@example.invalid") + args).directory(project.toFile()).start().waitFor(),
    )

    /** With time enough for a busy computer: what is asked here is what is known, not how fast. */
    private fun limits(folders: Int = 20_000, foldersMs: Long = 120_000) = DesktopLocalGitState.Limits(commandMs = 60_000, allMs = 300_000, folders = folders, foldersMs = foldersMs)

    private fun state(root: Path = project, links: Boolean = File.separatorChar == '/', limits: DesktopLocalGitState.Limits = limits()) =
        DesktopLocalGitState.read(root, top.resolve("home"), links, limits)

    @Test fun lookingRunsNothingTheRepositoryNames() {
        put("up/proj/a.txt" to "a", "up/proj/.gitattributes" to "* filter=evil diff=evil")
        git("init", "-q", "-b", "trunk")
        git("add", ".")
        git("commit", "-q", "-m", "first")
        val ran = top.resolve("ran")
        // each of them leaves a file behind when it is run
        val program = "echo x > '${ran.toString().replace('\\', '/')}'; cat"
        val config = project.resolve(".git/config")
        val clean = Files.readString(config)
        for ((key, value) in listOf(
            "core.fsmonitor" to program, "core.pager" to program, "pager.log" to program, "pager.status" to program, "diff.evil.textconv" to program,
            "diff.evil.command" to program, "diff.external" to program, "gpg.program" to program, "log.showSignature" to "true", "credential.helper" to "!$program",
        )) git("config", key, value)
        fun touched() = Files.writeString(project.resolve("a.txt"), "b${System.nanoTime()}")
        touched()
        assertEquals("a status without filters is told", listOf(" M a.txt"), state()?.status)
        assertTrue("nothing ran", !Files.exists(ran))

        put("home/evil.inc" to "[filter \"evil\"]\n\tprocess = x\n")
        val filter = "[filter \"evil\"]\n\tclean = \"$program\"\n"
        val places = mapOf(
            "config" to { Files.writeString(config, clean + filter) },
            "include" to { put("up/proj/.git/more.inc" to filter); Files.writeString(config, "$clean[include]\n\tpath = more.inc\n") },
            "include of the home folder" to { Files.writeString(config, "$clean[includeIf \"onbranch:other\"]\n\tpath = ~/evil.inc\n") },
            "worktree" to { put("up/proj/.git/config.worktree" to filter); Files.writeString(config, "$clean[extensions]\n\tworktreeConfig = true\n") },
        )
        for ((name, set) in places) {
            set()
            touched()
            val state = state()!!
            assertEquals(name, listOf("trunk", null, 1), listOf(state.branch, state.status, state.commits.size))
            assertTrue("$name: nothing ran", !Files.exists(ran))
        }
    }

    @Test fun gitIsNotSentToAnotherComputer() {
        put("up/proj/a.txt" to "a")
        git("init", "-q", "-b", "trunk")
        val config = Files.readString(project.resolve(".git/config"))
        assertEquals("trunk", state()?.branch)
        for (more in listOf("[include]\n\tpath = //host.invalid/x", "[core]\n\texcludesFile = //host.invalid/x", "[core]\n\tworktree = //host.invalid/x", "[core]\n\tworktree = ../..",
            "[diff]\n\torderFile = //host.invalid/x", "[some \"thing\"]\n\tnew = \"\\\\\\\\host.invalid\\\\x\"", "[commit]\n\ttemplate = :(optional)//host.invalid/x",
        )) {
            put("up/proj/.git/config" to "$config$more\n")
            assertNull(more, state())
        }
        put("up/proj/.git/config" to config, "up/proj/.git/objects/info/alternates" to "//host.invalid/objects\n")
        assertNull("alternates", state())
        Files.delete(project.resolve(".git/objects/info/alternates"))
        assertEquals("trunk", state()?.branch)
        put("up/proj/.git/commondir" to "//host.invalid/git")
        assertNull("commondir", state())
        project.resolve(".git").toFile().deleteRecursively()
        put("up/proj/.git" to "gitdir: //host.invalid/git")
        assertNull("gitdir", state())
    }

    /** git waits for ever when it opens a pipe that nobody writes to. */
    @Test fun aSettingOfTheRepositorySendsGitNowhere() {
        put("up/proj/a.txt" to "a")
        git("init", "-q", "-b", "trunk")
        git("add", ".")
        git("commit", "-q", "-m", "first")
        put("up/proj/a.txt" to "changed")
        val pipe = top.resolve("pipe")
        if (runCatching { ProcessBuilder("mkfifo", pipe.toString()).start().waitFor() }.getOrNull() == 0) {
            git("config", "diff.orderFile", pipe.toString())
            assertEquals(listOf(" M a.txt"), state()?.status)
        }
        git("config", "remote.origin.url", "//host.invalid/share/x.git")
        git("config", "url.//host.invalid/share/.insteadOf", "x:")
        assertEquals("an address is only that", listOf(" M a.txt"), state()?.status)
        git("config", "lfs.storage", top.resolve("lfs").toString())
        assertEquals("git-lfs would write there", listOf("trunk", null), state().let { listOf(it?.branch, it?.status) })
    }

    @Test fun theGitOfANestedFolderDoesNotLeadAway() {
        put("other/b.txt" to "b", "up/proj/a.txt" to "a", "up/proj/.gitignore" to "/ignored/\n")
        fun inOther(vararg args: String) = ProcessBuilder(listOf("git", "-c", "user.name=t", "-c", "user.email=t@example.invalid") + args)
            .directory(top.resolve("other").toFile()).start().waitFor()
        inOther("init", "-q", "-b", "trunk")
        inOther("add", ".")
        inOther("commit", "-q", "-m", "other")
        git("init", "-q", "-b", "trunk")
        git("-c", "protocol.file.allow=always", "submodule", "--quiet", "add", "../../other", "deep/sub")
        git("add", ".")
        git("commit", "-q", "-m", "first")
        put("up/proj/new/x.txt" to "")
        assertEquals("an ordinary submodule costs nothing", listOf("?? new/"), state()?.status)
        // without the new files it would read as clean
        for ((why, limits) in listOf("too many folders to know them" to limits(folders = 1), "no time to know them" to limits(foldersMs = 0))) {
            assertEquals(why, listOf("trunk", null, 1), state(limits = limits).let { listOf(it?.branch, it?.status, it?.commits?.size) })
        }

        val away = "gitdir: //host.invalid/git"
        put("up/proj/ignored/x/.git" to away)
        assertEquals("git does not go there", listOf("?? new/"), state()?.status)
        put("up/proj/new/.git" to away)
        assertEquals(listOf("trunk", null, 1), state().let { listOf(it?.branch, it?.status, it?.commits?.size) })
        Files.delete(project.resolve("new/.git"))
        put("up/proj/new/.git/HEAD" to "ref: refs/heads/x", "up/proj/new/.git/commondir" to "//host.invalid/git")
        assertNull("the folder names another one", state()!!.status)
        project.resolve("new").toFile().deleteRecursively()
        assertEquals(emptyList<String>(), state()?.status)
        put("up/proj/deep/sub/.git" to away)
        assertNull("a submodule", state()!!.status)
        assertNull("also with too many folders", state(limits = limits(folders = 1))!!.status)
    }

    @Test fun whereJavaMisreadsLinksNoneIsTakenAmongGitsFiles() {
        put("up/proj/a.txt" to "a")
        git("init", "-q", "-b", "trunk")
        // so Java gives on Windows what is \??\unc\host.invalid\share
        assumeTrue("Windows lets only some users make links", runCatching { Files.createSymbolicLink(project.resolve(".git/refs/x"), Path.of("unc/host.invalid/share")) }.isSuccess)
        assertNull(state(links = false))
        Files.delete(project.resolve(".git/refs/x"))
        assertEquals("trunk", state(links = false)?.branch)
    }

    @Test fun theStateOfAWorktree() {
        put("up/proj/a.txt" to "a")
        git("init", "-q", "-b", "trunk")
        git("add", ".")
        git("commit", "-q", "-m", "first")
        git("worktree", "add", "-q", "-b", "side", "../side")
        val state = state(top.resolve("up/side"))!!
        assertEquals(listOf("side", emptyList<String>(), 1), listOf(state.branch, state.status, state.commits.size))
    }

    @Test fun theStateOfTheRepository() {
        put("up/proj/a.txt" to "a")
        git("init", "-q", "-b", "trunk")
        assertEquals("trunk" to emptyList<String>(), state()!!.let { it.branch to it.commits })
        git("add", ".")
        git("commit", "-q", "-m", "first")
        for (i in 10..54) Files.writeString(project.resolve("n$i.txt"), "")
        val state = state()!!
        assertEquals(listOf<Any?>("trunk", 40, "?? n10.txt", 5L), listOf(state.branch, state.status?.size, state.status?.first(), state.moreStatus))
        assertTrue(state.commits.single().endsWith(" first"))
        val below = Files.createDirectories(project.resolve("deep/er"))
        assertEquals("from the top of the repository", state, state(below))
        git("checkout", "-q", "--detach")
        assertNull(state()!!.branch)
    }
}
