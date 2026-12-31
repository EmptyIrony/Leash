package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceGrepArgs
import dev.leash.personal.core.protocol.WorkspaceGrepMode
import dev.leash.personal.core.protocol.WorkspaceGrepResult
import dev.leash.personal.desktop.workspace.ToolCalls.globArgs
import dev.leash.personal.desktop.workspace.ToolCalls.grepArgs
import dev.leash.personal.desktop.workspace.ToolCalls.readArgs
import java.io.File
import java.nio.file.Files
import java.nio.file.Path
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** An answer that leaves something out has to say so: an agent takes silence for "that was all". */
class DesktopLocalFileToolsTest {
    private val root = Files.createTempDirectory("leash-file-tools-").toRealPath()

    @After fun tearDown() { root.toFile().deleteRecursively() }

    private fun file(path: String, text: String): File = root.resolve(path).toFile().apply { parentFile.mkdirs(); writeText(text) }
    private fun glob(pattern: String, start: Path = root, path: String? = null) = DesktopLocalFileTools.glob(start, root, globArgs(pattern, path))
    private fun WorkspaceGrepResult.said() = lines.map { "${it.file}${if (it.matched) ':' else '-'}${it.line}${if (it.matched) ':' else '-'}${it.text}" }

    @Test fun aLongFileCanBeReadToItsEnd() {
        val big = file("big.txt", (1..40_000).joinToString("\n") { "line number $it" })
        val end = DesktopLocalFileTools.read(big, readArgs("big.txt", offset = 39_999))
        assertEquals("line number 39999\nline number 40000", end.text)
        assertEquals(listOf(2L, 40_000L, false), listOf(end.lines, end.totalLines, end.more))
        val start = DesktopLocalFileTools.read(big, readArgs("big.txt", limit = 2))
        assertEquals(listOf(2L, null, true), listOf(start.lines, start.totalLines, start.more))
        val past = DesktopLocalFileTools.read(big, readArgs("big.txt", offset = 50_000))
        assertEquals(listOf(0L, 40_000L, false), listOf(past.lines, past.totalLines, past.more))
    }

    @Test fun aReadStopsAtItsSizeWithWholeLines() {
        val wide = file("wide.txt", List(10) { "x".repeat(100) }.joinToString("\n"))
        val cut = DesktopLocalFileTools.read(wide, readArgs("wide.txt", maxBytes = 350))
        assertEquals(listOf(3L, true), listOf(cut.lines, cut.more))
        val none = DesktopLocalFileTools.read(wide, readArgs("wide.txt", maxBytes = 50))
        assertEquals(listOf(0L, true), listOf(none.lines, none.more))
    }

    @Test fun textIsReadWhateverWindowsWroteItWith() {
        assertEquals("a\nb", DesktopLocalFileTools.read(file("ab.txt", "a\r\nb\r\n"), readArgs("ab.txt")).text)
        assertEquals("a", DesktopLocalFileTools.read(file("bom.txt", "\uFEFFa"), readArgs("bom.txt")).text)
        val utf16 = file("utf16.txt", "").apply { writeBytes(byteArrayOf(-1, -2) + "数据\r\n2".toByteArray(Charsets.UTF_16LE)) }
        assertEquals("数据\n2", DesktopLocalFileTools.read(utf16, readArgs("utf16.txt")).text)
        val empty = DesktopLocalFileTools.read(file("empty.txt", ""), readArgs("empty.txt"))
        assertEquals(listOf(0L, 0L, false), listOf(empty.lines, empty.totalLines, empty.more))
        assertTrue(runCatching { DesktopLocalFileTools.read(file("bin", "a\u0000b"), readArgs("bin")) }.exceptionOrNull()!!.message!!.contains("binary"))
        assertTrue(runCatching { DesktopLocalFileTools.read(root.toFile(), readArgs(".")) }.exceptionOrNull()!!.message!!.contains("directory"))
    }

    @Test fun aPictureComesAsAPicture() {
        val bytes = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 13, 10, 26, 10, 0, 0, 0, 1)
        val shot = DesktopLocalFileTools.read(file("shot.png", "").apply { writeBytes(bytes) }, readArgs("shot.png")).image!!
        assertEquals("image/png", shot.mimeType)
        assertArrayEquals(bytes, java.util.Base64.getDecoder().decode(shot.data))
        val huge = file("huge.png", "").apply { writeBytes(bytes + ByteArray(3_600_000)) }
        assertTrue(runCatching { DesktopLocalFileTools.read(huge, readArgs("huge.png")) }.exceptionOrNull()!!.message!!.contains("too large to look at"))
    }

    @Test fun grepSearchesASingleFileOrAFolder() {
        file("src/one.txt", "needle here\nnothing\nneedle again")
        file("src/two.txt", "needle too")
        fun grep(start: Path = root, args: WorkspaceGrepArgs) = DesktopLocalFileTools.grep(start, root, args)
        assertEquals(listOf("src/one.txt:1:needle here", "src/one.txt:3:needle again"), grep(root.resolve("src/one.txt"), grepArgs("needle")).said())
        assertEquals(3, grep(args = grepArgs("needle", globs = listOf("*.txt"))).lines.size)
        assertEquals(1, grep(args = grepArgs("needle", globs = listOf("*.txt", "!one.*"))).lines.size)
        assertEquals(3, grep(args = grepArgs("NEEDLE", ignoreCase = true)).lines.size)
        assertTrue(grep(args = grepArgs("absent")).lines.isEmpty())
        assertTrue(runCatching { grep(args = grepArgs("(")) }.exceptionOrNull()!!.message!!.contains("invalid regex"))

        val counted = grep(args = grepArgs("needle", mode = WorkspaceGrepMode.Count))
        assertEquals(setOf("src/one.txt" to 2L, "src/two.txt" to 1L), counted.files.map { it.file to it.count }.toSet())
        root.resolve("src/two.txt").toFile().setLastModified(1_000_000)
        val files = grep(args = grepArgs("needle", mode = WorkspaceGrepMode.Files))
        assertEquals("newest first", listOf("src/one.txt", "src/two.txt"), files.files.map { it.file })
    }

    @Test fun grepShowsWhatIsAroundAMatch() {
        file("a.txt", "1\n2 hit\n3\n4\n5 hit\n6 hit\n7\n8\n9")
        val near = DesktopLocalFileTools.grep(root, root, grepArgs("hit", before = 1, after = 1)).said()
        assertEquals(listOf("a.txt-1-1", "a.txt:2:2 hit", "a.txt-3-3", "a.txt-4-4", "a.txt:5:5 hit", "a.txt:6:6 hit", "a.txt-7-7"), near)
        val parts = DesktopLocalFileTools.grep(root, root, grepArgs("[0-9] h", onlyMatching = true)).said()
        assertEquals(listOf("a.txt:2:2 h", "a.txt:5:5 h", "a.txt:6:6 h"), parts)
    }

    @Test fun grepMatchesAcrossLines() {
        file("a.kt", "fun a(\r\n    b: Int,\r\n) {\r\n}\r\n")
        val across = DesktopLocalFileTools.grep(root, root, grepArgs("fun a\\(.*?\\) \\{", multiline = true, after = 1)).said()
        assertEquals(listOf("a.kt:1:fun a(", "a.kt:2:    b: Int,", "a.kt:3:) {", "a.kt-4-}"), across)
        assertTrue(DesktopLocalFileTools.grep(root, root, grepArgs("fun a\\(.*?\\) \\{")).lines.isEmpty())
        assertEquals(listOf("a.kt:2:b: Int"), DesktopLocalFileTools.grep(root, root, grepArgs("b: \\w+", multiline = true, onlyMatching = true)).said())
    }

    @Test fun grepSaysWhenThereIsMoreAndGoesOnFromThere() {
        file("many.txt", List(300) { "needle $it" }.joinToString("\n"))
        val first = DesktopLocalFileTools.grep(root, root, grepArgs("needle"))
        assertEquals(listOf(250, true), listOf(first.lines.size, first.more))
        val rest = DesktopLocalFileTools.grep(root, root, grepArgs("needle", skip = 250))
        assertEquals(listOf(50, false), listOf(rest.lines.size, rest.more))
        assertEquals("needle 250", rest.lines.first().text)
        val exact = DesktopLocalFileTools.grep(root, root, grepArgs("needle", limit = 300))
        assertFalse("exactly all of them is not more", exact.more)
        assertEquals(300, DesktopLocalFileTools.grep(root, root, grepArgs("needle", limit = 0)).lines.size)
        assertTrue(DesktopLocalFileTools.grep(root, root, grepArgs("needle", limit = 0, maxBytes = 500)).more)
    }

    @Test fun aPatternThatTakesForeverCanBeCancelled() {
        file("a.txt", "a".repeat(400))
        val deadline = System.nanoTime() + 200_000_000
        val stopped = runCatching {
            DesktopLocalFileTools.grep(root, root, grepArgs("(.*)(.*)(.*)(.*)(.*)(.*)Z")) { if (System.nanoTime() > deadline) error("cancelled") }
        }
        assertEquals("cancelled", stopped.exceptionOrNull()?.message)
    }

    /** Links stand in for Windows junctions, which look like plain folders there: only where a folder really is gives them away. */
    @Test fun foldersThatLeadElsewhereAreNotSearched() {
        file("src/a.txt", "needle")
        val outside = Files.createTempDirectory("leash-file-tools-outside-").toRealPath()
        try {
            outside.resolve("secret.txt").toFile().writeText("needle")
            try {
                Files.createSymbolicLink(root.resolve("out"), outside)
                Files.createSymbolicLink(root.resolve("src/up"), root)
                Files.createSymbolicLink(root.resolve("secret.txt"), outside.resolve("secret.txt"))
            } catch (_: Exception) {
                assumeTrue("Windows makes links only with a special right", false)
            }
            assertEquals(listOf("src/a.txt"), glob("*.txt").files)
            assertEquals(listOf("src/a.txt:1:needle"), DesktopLocalFileTools.grep(root, root, grepArgs("needle")).said())
            assertEquals(listOf("src/a.txt"), glob("*.txt", root.resolve("src")).files)
        } finally {
            Files.deleteIfExists(root.resolve("out"))
            Files.deleteIfExists(root.resolve("src/up"))
            outside.toFile().deleteRecursively()
        }
    }

    @Test fun globTakesTheNewestAndSaysThatThereAreMore() {
        repeat(102) { file("f/$it.txt", "").setLastModified(1_000_000L + it * 10_000) }
        val found = glob("*.txt")
        assertEquals(listOf(100, true), listOf(found.files.size, found.more))
        assertEquals("f/101.txt", found.files.first())
        assertTrue(glob("*.md").files.isEmpty())
    }

    @Test fun globFindsHiddenFilesAndNamedFolders() {
        listOf(".github/workflows/ci.yml", ".git/config.yml", "node_modules/x/a.yml", "src/a.yml").forEach { file(it, "x") }
        assertEquals(setOf(".github/workflows/ci.yml", "src/a.yml"), glob("**/*.yml").files.toSet())
        assertEquals(listOf("node_modules/x/a.yml"), glob("node_modules/**/*.yml").files)
        assertEquals(listOf("node_modules/x/a.yml"), glob("*.yml", root.resolve("node_modules"), "node_modules").files)
    }

    @Test fun patternsMeanWhatRipgrepMakesOfThem() {
        fun fits(pattern: String, path: String) = DesktopLocalGlob(listOf(pattern)).takes(path)
        assertTrue(fits("**/*.ts", "a.ts") && fits("**/*.ts", "x/y/a.ts") && !fits("**/*.ts", "a.tsx"))
        assertTrue(fits("src/**/*.ts", "src/a.ts") && fits("src/**/*.ts", "src/x/a.ts") && !fits("src/**/*.ts", "lib/a.ts"))
        assertTrue(fits("*.{ts,tsx}", "x/a.tsx") && !fits("*.{ts,tsx}", "x/a.js"))
        assertTrue(fits("src/*", "src/a") && !fits("src/*", "src/x/a"))
        assertTrue(fits("src/**", "src/x/a") && fits("[!a]?.c", "bc.c") && !fits("[!a]?.c", "ab.c") && fits("a+b(1).txt", "a+b(1).txt"))
        assertTrue(fits("src\\**\\*.ts", "src/x/a.ts"))
        assertTrue(runCatching { fits("{a,b", "a") }.isFailure && runCatching { fits("[a", "a") }.isFailure)
        assertTrue(DesktopLocalGlob(emptyList()).takes("anything"))
        assertNull(DesktopLocalFileTools.read(file("plain.txt", "x"), readArgs("plain.txt")).image)
    }
}
