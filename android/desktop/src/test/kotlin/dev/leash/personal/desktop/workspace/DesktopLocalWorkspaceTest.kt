package dev.leash.personal.desktop.workspace

import dev.leash.personal.core.protocol.WorkspaceRequestKind
import dev.leash.personal.core.protocol.WorkspaceRequestPush
import java.io.File
import java.nio.file.Files
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DesktopLocalWorkspaceTest {
    private val json = Json { ignoreUnknownKeys = true }

    @Test
    fun executorEnforcesPathConfinementAndRunsWorkspaceTools() {
        val root = Files.createTempDirectory("leash-desk-ws-").toFile()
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
                    payload = """{"tool":"Write","arguments":{"path":"src/hello.txt","content":"line1\nline2\n"}}""",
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
                    payload = """{"tool":"Edit","arguments":{"path":"src/hello.txt","old_string":"line2","new_string":"updated"}}""",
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
                    payload = """{"tool":"Read","arguments":{"path":"src/hello.txt"}}""",
                    timeoutMs = 10_000L,
                ),
                cfg,
                mcp,
            )
            assertTrue(readResp.ok)
            val text = json.parseToJsonElement(readResp.payload!!).jsonObject["content"]!!.jsonArray[0].jsonObject["text"]!!.jsonPrimitive.content
            assertTrue("expected updated text, got $text", "updated" in text)

            // Path escape is rejected.
            val escapeResp = executor.execute(
                WorkspaceRequestPush(
                    id = "r4",
                    kind = WorkspaceRequestKind.WorkspaceTool,
                    root = root.absolutePath,
                    payload = """{"tool":"Read","arguments":{"path":"../../etc/passwd"}}""",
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
            root.deleteRecursively()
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
}
