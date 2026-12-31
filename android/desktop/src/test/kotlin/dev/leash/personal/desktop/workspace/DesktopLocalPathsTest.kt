package dev.leash.personal.desktop.workspace

import java.nio.file.Files
import java.nio.file.Path
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** The same cases as in bridge-rs/src/workspace/inside.rs. All but the links are about spelling and mean the same on every system. */
class DesktopLocalPathsTest {
    private val top = Files.createTempDirectory("leash-paths-").toRealPath()

    @After fun tearDown() { top.toFile().deleteRecursively() }

    private val elsewhere = listOf(
        "//host/share/x.md", "\\\\host\\share\\x.md", "/\\host/share/x.md", "\\/host/share/x.md", "///host/x.md", " //host/x.md",
        "\\\\?\\C:\\x.md", "\\\\?\\UNC\\host\\share\\x.md", "\\\\.\\pipe\\x", "//?/C:/x.md", "//./pipe/x", "\\??\\UNC\\host\\x.md",
        "~//host/x.md", "~///host/x.md", "~/\\\\host\\x.md", "~\\\\host\\x.md", "~\\/host/x.md",
    )

    @Test fun theSpellingOfAnotherComputer() {
        for (name in elsewhere) assertTrue(name, DesktopLocalPaths.isNetwork(name))
        for (name in listOf("docs/x.md", "docs//x.md", "/docs/x.md", "~/docs/x.md", "C:/docs/x.md", "C:\\docs\\x.md", "./x.md", "../x.md", "")) {
            assertFalse(name, DesktopLocalPaths.isNetwork(name))
        }
    }

    @Test fun whereANameLeads() {
        fun below(name: String) = DesktopLocalPaths.below(name, listOf("docs"), top, home = top.resolve("home"))?.joinToString("/")
        for (name in elsewhere) assertNull(name, below(name))
        for (name in listOf(
            "C:x.md", "C:/other/x.md", "C:\\other\\x.md", "/x.md", "\\x.md", "../../x.md", "a/../../../x.md", "..\\..\\x.md", "NUL", "aux.md", "../Con.txt",
            "com1", "lpt¹.md", "nul .md", "conin$", "x.md:stream", "x.md::${"$"}DATA", "x.md.", "x.md ", "a?.md", "a*.md", "a\nb.md", "a${Char(0)}b.md", "", "x".repeat(2000),
            "$top-other/x.md", "$top/../x.md",
        )) assertNull(name, below(name))
        assertEquals(
            listOf("docs/x.md", "docs/a/x.md", "x.md", "docs/x.md", "docs/a/x.md", "a/x.md", "home/x.md", "docs/console.md", "docs/.git", "docs/~x"),
            listOf("x.md", "a\\x.md", "../x.md", "./x.md", "a//b/../x.md", "$top/a/x.md", "~/x.md", "console.md", ".git", "~x").map(::below),
        )
        assertNull("no home folder is known", DesktopLocalPaths.below("~/x.md", emptyList(), top))
    }

    @Test fun whatIsOnTheDisk() {
        Files.createDirectories(top.resolve("in/docs"))
        Files.writeString(top.resolve("in/docs/x.md"), "x")
        Files.writeString(top.resolve("out.md"), "no")
        val within = top.resolve("in")
        fun find(name: String) = DesktopLocalPaths.find(name.split('/'), within).let { it.file?.let(within::relativize)?.joinToString("/") ?: if (it.there) "refused" else "missing" }
        assertEquals(listOf("docs/x.md", "missing", "missing"), listOf("docs/x.md", "docs/y.md", "no/x.md").map(::find))

        val links = runCatching {
            for ((name, target) in listOf(
                "good" to "docs/x.md", "docs/up" to "../docs", "whole" to "$within/docs", "out" to "../out.md", "nothing" to "docs/y.md", "round" to "round",
                "net" to "//host.invalid/share/x.md", "folder" to "//host.invalid/share", "linked" to "docs", "docs/gone" to "y.md",
            )) Files.createSymbolicLink(within.resolve(name), Path.of(target))
        }
        assumeTrue("Windows lets only some users make links", links.isSuccess)
        assertEquals(
            listOf("docs/x.md", "docs/x.md", "docs/x.md", "refused", "refused", "refused", "refused", "refused"),
            listOf("good", "docs/up/x.md", "whole/x.md", "out", "nothing", "round", "net", "folder/x.md").map(::find),
        )
        assertEquals("only a name that is a link itself counts as there", listOf("missing", "refused"), listOf("linked/y.md", "linked/gone").map(::find))
        fun local(name: String) = DesktopLocalPaths.findLocal(name, within).let { it.file?.let(top::relativize)?.joinToString("/") ?: if (it.there) "refused" else "missing" }
        assertEquals(
            listOf("in/docs/x.md", "out.md", "out.md", "in/docs/x.md", "missing", "refused", "refused", "refused"),
            listOf("good", "../out.md", "$top/out.md", "docs/up/x.md", "docs/y.md", "docs/../good", "//host.invalid/x", "round").map(::local),
        )
        // refused on Windows; elsewhere Java reads the link as the plain path /host.invalid/share
        assertNull(DesktopLocalPaths.findLocal("folder/x.md", within).file)
        assertTrue("no link at all", DesktopLocalPaths.findLocal("good", within, links = false).let { it.there && it.file == null })
        assertEquals(within.resolve("docs/x.md"), DesktopLocalPaths.findLocal("docs/x.md", within, links = false).file)
        assertEquals(
            listOf(within.resolve("docs/new/x.md"), top.resolve("out.md"), within.resolve("docs/y.md"), null),
            listOf("whole/new/x.md", "out", "nothing", "round").map { DesktopLocalPaths.withoutLinks(within.resolve(it)) },
        )
    }
}
