package dev.leash.personal.desktop.workspace

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DesktopLocalWorkspaceConfigTest {
    private val dir = Files.createTempDirectory("leash-ws-config-").toFile()
    private val file = File(dir, "desktop-workspace.json")

    @After fun tearDown() { dir.deleteRecursively() }

    private fun server(id: String, name: String = id, command: String = "npx", args: List<String> = listOf(name), env: Map<String, String> = emptyMap()) =
        DesktopLocalMcpServerConfig(id = id, name = name, command = command, args = args, env = env)

    @Test fun whatIsSavedIsLoadedAgain() {
        val config = DesktopLocalWorkspaceConfig(enabled = true, peerId = "win-1", name = "PC", pickedRoots = listOf("/a b"), mcpServers = listOf(server("pg", env = mapOf("K" to "v"))))
        assertTrue(DesktopLocalWorkspaceConfig.save(config, file))
        assertEquals(config, DesktopLocalWorkspaceConfig.load(file))
        assertEquals(listOf(file.name), dir.list()!!.toList())
    }

    @Test fun onlyTheOwnerCanReadIt() {
        if ("posix" !in file.toPath().fileSystem.supportedFileAttributeViews()) return
        fun mode() = PosixFilePermissions.toString(Files.getPosixFilePermissions(file.toPath()))
        DesktopLocalWorkspaceConfig.save(DesktopLocalWorkspaceConfig(peerId = "win-1"), file)
        assertEquals("rw-------", mode())
        Files.setPosixFilePermissions(file.toPath(), PosixFilePermissions.fromString("rw-r--r--"))
        DesktopLocalWorkspaceConfig.load(file)
        assertEquals("rw-------", mode())
    }

    @Test fun aDamagedFileIsKeptAside() {
        file.writeText("{ \"peerId\": \"win-1\", ")
        val loaded = DesktopLocalWorkspaceConfig.load(file)
        assertFalse(loaded.enabled)
        assertFalse(file.exists())
        val aside = dir.listFiles()!!.single()
        assertTrue(aside.name, aside.name.startsWith("desktop-workspace.bad-"))
        assertEquals("{ \"peerId\": \"win-1\", ", aside.readText())

        // One that breaks while the app runs is not overwritten either.
        file.writeText("oops")
        assertTrue(DesktopLocalWorkspaceConfig.save(loaded, file))
        assertEquals(loaded, DesktopLocalWorkspaceConfig.load(file))
        assertTrue(dir.listFiles()!!.any { it != file && it.readText() == "oops" })
    }

    /** Held by another program for a moment: that is no damage, and the defaults must not replace what is saved. */
    @Test fun aFileThatCannotBeReadIsLeftAlone() {
        val saved = DesktopLocalWorkspaceConfig(enabled = true, peerId = "win-1", name = "PC", pickedRoots = listOf("/a"))
        DesktopLocalWorkspaceConfig.save(saved, file)
        val unread = DesktopLocalWorkspaceConfig.load(file) { throw IOException("used by another process") }
        assertTrue(unread.unread)
        assertFalse(DesktopLocalWorkspaceConfig.save(unread.copy(name = "New"), file))
        assertEquals(listOf(file.name), dir.list()!!.toList())
        // The next change starts from what is saved.
        assertEquals(saved, DesktopLocalWorkspaceConfig.current(unread, file))
        assertEquals("a loaded one is not read again", saved.copy(name = "New"), DesktopLocalWorkspaceConfig.current(saved.copy(name = "New"), file))

        var attempts = 0
        assertEquals(saved, DesktopLocalWorkspaceConfig.load(file) { if (++attempts < 3) throw IOException("busy") else it.readText() })
    }

    @Test fun theHomeFolderAndDrivesAreOnlyPickedWithConsent() {
        val home = DesktopLocalWorkspaceConfig.homeDir()
        val start = DesktopLocalWorkspaceConfig()
        for (broad in listOf(home, "~", File(home).toPath().root.toString(), File(home).parent)) {
            assertTrue(broad, start.needsConsent(broad))
            assertEquals(broad, start, start.withPickedRoot(broad))
            assertEquals(broad, dir.path, start.proposal(listOf(broad, dir.path)))
        }
        assertNull(start.proposal(listOf(home)))
        assertFalse(start.needsConsent(dir.path))

        val agreed = start.withPickedRoot(home, agreed = true)
        assertEquals(listOf(File(home).toPath().toRealPath().toString()), agreed.pickedRoots)
        assertFalse("asked once", agreed.needsConsent(home))
        assertEquals(home, agreed.proposal(listOf(home)))
        // With a list in Settings a pick opens nothing, so there is nothing to ask, and it is not kept for later either.
        val listed = start.copy(allowedRoots = listOf(dir.path))
        assertFalse(listed.needsConsent(home))
        assertEquals(listed, listed.withPickedRoot(home))
    }

    @Test fun serverIdsAreUsableAsToolPrefixesAndUnique() {
        assertEquals("my_server", DesktopLocalWorkspaceConfig.sanitizeServerId("my__server"))
        assertEquals("a_b", DesktopLocalWorkspaceConfig.sanitizeServerId("a / b"))
        assertEquals("mcp", DesktopLocalWorkspaceConfig.sanitizeServerId("数据库"))
        assertEquals("mcp-2", DesktopLocalWorkspaceConfig.uniqueServerId("浏览器", setOf("mcp")))
        assertEquals("mcp-3", DesktopLocalWorkspaceConfig.uniqueServerId("浏览器", setOf("mcp", "mcp-2")))
    }

    @Test fun savedIdsThatCollideAreSetRight() {
        DesktopLocalWorkspaceConfig.save(DesktopLocalWorkspaceConfig(peerId = "win-1", mcpServers = listOf(server("mcp", "数据库"), server("mcp", "浏览器"), server("a__b"))), file)
        assertEquals(listOf("mcp", "mcp-2", "a_b"), DesktopLocalWorkspaceConfig.load(file).mcpServers.map { it.id })
    }

    @Test fun importAddsOnlyWhatIsNewUnderFreeIds() {
        val config = DesktopLocalWorkspaceConfig(mcpServers = listOf(server("mcp", "数据库"), server("renamed", "Renamed", args = listOf("playwright"))))
        val fresh = config.newServersFrom(
            listOf(server("mcp", "数据库", args = listOf("other")), server("playwright", args = listOf("playwright")), server("mcp", "浏览器"), server("git")),
        )
        assertEquals(listOf("浏览器" to "mcp-2", "git" to "git"), fresh.map { it.name to it.id })
    }

    @Test fun argumentsWithSpacesSurviveTheEditor() {
        val args = listOf("--root", "/My Files", "two\nlines", "")
        assertEquals(args, DesktopLocalWorkspaceConfig.argsFromText(DesktopLocalWorkspaceConfig.argsToText(args), args))
        assertEquals(listOf("--root", "/My Files"), DesktopLocalWorkspaceConfig.argsFromText("--root\n/My Files\n"))
        assertEquals(listOf("-y", "pkg"), DesktopLocalWorkspaceConfig.argsFromText("-y\npkg", args))
        assertEquals(emptyList<String>(), DesktopLocalWorkspaceConfig.argsFromText(""))
    }
}
