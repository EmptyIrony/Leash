package dev.leash.personal.desktop.workspace

import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

/** An answer that leaves something out has to say so: an agent takes silence for "that was all". */
class DesktopLocalFileToolsTest {
    private val root = Files.createTempDirectory("leash-file-tools-").toRealPath()

    @After fun tearDown() { root.toFile().deleteRecursively() }

    private fun file(path: String, text: String): File = root.resolve(path).toFile().apply { parentFile.mkdirs(); writeText(text) }

    @Test fun aLongFileCanBeReadToItsEnd() {
        val big = file("big.txt", (1..40_000).joinToString("\n") { "line number $it" })
        assertTrue(big.length() > 256 * 1024)
        val end = DesktopLocalFileTools.read(big, "big.txt", offset = 39_999, limit = 2000).lines()
        assertEquals(listOf(" 39999\tline number 39999", " 40000\tline number 40000"), end)
        val start = DesktopLocalFileTools.read(big, "big.txt", offset = 1, limit = 2).lines()
        assertEquals("[truncated: showed lines 1-2; more lines follow]", start.last())
        assertEquals(3, start.size)
        assertEquals("[truncated: offset 50000 is past the last line (40000)]", DesktopLocalFileTools.read(big, "big.txt", offset = 50_000, limit = 10))
    }

    @Test fun aReadThatHitsTheOutputLimitSaysWhereItStopped() {
        val wide = file("wide.txt", List(10) { "x".repeat(100) }.joinToString("\n"))
        val cut = DesktopLocalFileTools.read(wide, "wide.txt", offset = 1, limit = 2000, maxOutputBytes = 350).lines()
        assertEquals("[truncated: showed lines 1-3; more lines follow]", cut.last())
        assertEquals("[truncated: output byte cap reached before line 1]", DesktopLocalFileTools.read(wide, "wide.txt", offset = 1, limit = 1, maxOutputBytes = 50))
    }

    @Test fun aWholeFileComesWithoutANote() {
        assertEquals("     1\ta\n     2\tb", DesktopLocalFileTools.read(file("ab.txt", "a\r\nb\n"), "ab.txt", offset = 1, limit = 2))
        assertEquals("(the file is empty)", DesktopLocalFileTools.read(file("empty.txt", ""), "empty.txt", offset = 1, limit = 2))
        assertTrue(runCatching { DesktopLocalFileTools.read(file("bin", "a\u0000b"), "bin", offset = 1, limit = 2) }.isFailure)
    }

    @Test fun grepSearchesASingleFileAndSaysWhenItStopped() {
        file("src/one.txt", "needle here\nnothing\nneedle again")
        file("src/two.txt", "needle too")
        val regex = Regex("needle")
        assertEquals("src/one.txt:1:needle here\nsrc/one.txt:3:needle again", DesktopLocalFileTools.grep(root.resolve("src/one.txt"), root, regex, glob = null))
        assertEquals(3, DesktopLocalFileTools.grep(root, root, regex, glob = "*.txt").lines().size)
        assertEquals("(no matches)", DesktopLocalFileTools.grep(root, root, Regex("absent"), glob = null))
        file("many.txt", List(300) { "needle $it" }.joinToString("\n"))
        val many = DesktopLocalFileTools.grep(root, root, regex, glob = "many.txt").lines()
        assertEquals("[truncated: showed 200 lines]", many.last())
        assertEquals(201, many.size)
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
            assertEquals("src/a.txt", DesktopLocalFileTools.glob(root, root, "*.txt"))
            assertEquals("src/a.txt:1:needle", DesktopLocalFileTools.grep(root, root, Regex("needle"), glob = null))
            assertEquals("src/a.txt", DesktopLocalFileTools.glob(root.resolve("src"), root, "*.txt"))
        } finally {
            Files.deleteIfExists(root.resolve("out"))
            Files.deleteIfExists(root.resolve("src/up"))
            outside.toFile().deleteRecursively()
        }
    }

    @Test fun globSaysHowManyMoreThereAre() {
        repeat(502) { file("f/$it.txt", "") }
        val found = DesktopLocalFileTools.glob(root, root, "*.txt").lines()
        assertEquals("[truncated: showed 500 of 502 matches]", found.last())
        assertEquals("(no matches)", DesktopLocalFileTools.glob(root, root, "*.md"))
    }
}
