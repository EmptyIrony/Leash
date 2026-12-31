package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceContextArgs
import dev.leash.personal.core.protocol.WorkspaceInstructionScope
import dev.leash.personal.core.protocol.WorkspaceInstructionSet
import dev.leash.personal.core.protocol.WorkspaceShellKind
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

    @Test fun theStateOfTheRepository() {
        put("up/proj/a.txt" to "a")
        fun git(vararg args: String) = assertEquals(
            0, ProcessBuilder(listOf("git", "-c", "user.name=t", "-c", "user.email=t@example.invalid") + args).directory(project.toFile()).start().waitFor(),
        )
        git("init", "-q", "-b", "trunk")
        assertEquals("trunk" to emptyList<String>(), DesktopLocalContext.gitState(project)!!.let { it.branch to it.commits })
        git("add", ".")
        git("commit", "-q", "-m", "first")
        for (i in 10..54) Files.writeString(project.resolve("n$i.txt"), "")
        val state = DesktopLocalContext.gitState(project)!!
        assertEquals(listOf<Any?>("trunk", 40, "?? n10.txt", 5L), listOf(state.branch, state.status?.size, state.status?.first(), state.moreStatus))
        assertTrue(state.commits.single().endsWith(" first"))
        git("checkout", "-q", "--detach")
        assertNull(DesktopLocalContext.gitState(project)!!.branch)
    }
}
