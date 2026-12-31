package dev.leash.personal.desktop.inspector

import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.BridgeLink
import dev.leash.personal.core.DemoBridge
import dev.leash.personal.core.DownloadedFile
import dev.leash.personal.core.InMemorySettingsStore
import dev.leash.personal.core.Settings
import dev.leash.personal.core.downloadFile
import dev.leash.personal.core.protocol.FileChunk
import dev.leash.personal.core.protocol.toProtocolJson
import java.io.File
import java.nio.file.Files
import java.util.Base64
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * A conversation that works in a folder of this very PC names files by their real path (`C:\...\plan.md`). The preview's
 * copy goes to the temp folder under the file's name; a name that were the whole path would be the user's own file.
 */
class DesktopFileStoreTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private lateinit var folder: File
    private lateinit var own: File

    @Before fun setUp() {
        folder = Files.createTempDirectory("leash-own-").toFile()
        own = File(folder, "plan.md").apply { writeText("the user's own words") }
    }

    @After fun tearDown() {
        scope.cancel()
        folder.deleteRecursively()
    }

    @Test fun thePreviewsCopyIsNotTheFileItself() {
        val copy = download(breaksOff = false)
        assertNotEquals(own.canonicalFile, copy.file.canonicalFile)
        assertEquals("the user's own words", own.readText())
        assertEquals("a copy", copy.file.readText())
        assertEquals("plan.md", copy.file.name)
        assertEquals("plan.md", copy.name)
        copy.file.parentFile.deleteRecursively()
    }

    @Test fun aDownloadThatBreaksOffTakesNothingOfTheUsersAway() {
        val beside = File(folder, "beside.txt").apply { writeText("still here") }
        assertTrue(runCatching { download(breaksOff = true) }.isFailure)
        assertTrue("its folder is gone", folder.isDirectory)
        assertEquals("the user's own words", own.readText())
        assertEquals("still here", beside.readText())
    }

    @Test fun aNameStaysInItsTempFolder() {
        val temp = File(System.getProperty("java.io.tmpdir"), "leash-files").canonicalFile
        for (name in listOf(own.path, "../../plan.md", "..\\..\\plan.md", "..", ".", "", "a/b.md", "C:plan.md", "plan.md:hidden")) {
            val target = DesktopFileStore.createTarget(name)
            assertEquals(name, temp, target.canonicalFile.parentFile.parentFile)
            target.parentFile.delete()
        }
    }

    private fun download(breaksOff: Boolean): DownloadedFile = runBlocking {
        val link = object : BridgeLink by DemoBridge(scope) {
            override suspend fun call(method: String, params: JsonElement, timeoutMs: Long?): JsonElement {
                if (params.jsonObject.getValue("offset").jsonPrimitive.content != "0") throw BridgeError.notConnected()
                val bytes = "a copy".toByteArray()
                val size = if (breaksOff) 100L else bytes.size.toLong()
                return FileChunk(own.path, size, 0, bytes.size.toLong(), !breaksOff, "text/markdown", false, Base64.getEncoder().encodeToString(bytes)).toProtocolJson()
            }
        }
        AppModel(scope, InMemorySettingsStore(Settings()), link).downloadFile(own.path, "claude", "s1", DesktopFileStore::createTarget)
    }
}
