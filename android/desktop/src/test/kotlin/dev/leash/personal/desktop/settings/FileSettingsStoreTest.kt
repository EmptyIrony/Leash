package dev.leash.personal.desktop.settings

import dev.leash.personal.core.SecretBox
import dev.leash.personal.core.Settings
import java.nio.file.Files
import java.nio.file.Path
import kotlin.io.path.readText
import kotlin.io.path.writeText
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FileSettingsStoreTest {
    private val dir: Path = Files.createTempDirectory("leash-settings")
    private val file: Path = dir.resolve("Leash").resolve("settings.json")

    @After fun cleanUp() { dir.toFile().deleteRecursively() }

    private val full = Settings(
        host = "mac.tailnet.ts.net", port = 7777, token = "secret-token-123", bridgeName = "Studio", useDemo = false,
        drafts = mapOf("s1" to "half a thought", "s2" to "多语言"), turboConfirmed = true, bypassConfirmed = true, keepAlive = false,
        notificationsAsked = true, hapticsEnabled = false, ignitionEnabled = false, translateThoughts = true, translateTargetLang = "zh",
        lastNewAgent = "claude", agentFilter = "codex", expandedFolders = "a\nb", teamTabs = true, showThreadSessions = true,
        teamSampleBoard = true, teamCustomRoles = mapOf("claude" to "Reviewer"), voiceApiKey = "voice-key-456", voiceMode = "live",
        voiceLocale = "zh-CN", voiceCustomVocabulary = "Leash, bridge",
    )

    @Test fun roundTripsEveryFieldAndSealsTheSecrets() = runBlocking {
        val box = desktopSecretBox()
        FileSettingsStore(file, box).save(full)
        assertEquals(full, FileSettingsStore(file, box).load())
        val text = file.readText()
        assertTrue(text.contains("mac.tailnet.ts.net"))
        if (box == DpapiSecretBox) {
            assertFalse("the token is stored in the clear", text.contains(full.token))
            assertFalse("the voice key is stored in the clear", text.contains(full.voiceApiKey))
        }
    }

    @Test fun thePlainBoxRoundTripsToo() = runBlocking {
        FileSettingsStore(file, PlainSecretBox).save(full)
        assertEquals(full, FileSettingsStore(file, PlainSecretBox).load())
    }

    @Test fun aMissingFileIsAFreshInstall() = runBlocking {
        assertEquals(Settings(), FileSettingsStore(file, PlainSecretBox).load())
    }

    @Test fun aBrokenFileIsAFreshInstall() = runBlocking {
        Files.createDirectories(file.parent)
        file.writeText("{ not json")
        assertEquals(Settings(), FileSettingsStore(file, PlainSecretBox).load())
    }

    @Test fun unknownKeysAreIgnoredAndMissingOnesTakeTheirDefaults() = runBlocking {
        Files.createDirectories(file.parent)
        file.writeText("""{"host":"h","token":"plain:t","somethingNew":1}""")
        assertEquals(Settings(host = "h", token = "t"), FileSettingsStore(file, PlainSecretBox).load())
    }

    @Test fun aSecretSealedByAnotherBoxOpensEmpty() = runBlocking {
        FileSettingsStore(file, PlainSecretBox).save(full)
        val other = object : SecretBox {
            override fun encrypt(plain: String) = "other:" + plain
            override fun decrypt(sealed: String) = if (sealed.startsWith("other:")) sealed.removePrefix("other:") else null
        }
        val loaded = FileSettingsStore(file, other).load()
        assertEquals("", loaded.token)
        assertEquals("", loaded.voiceApiKey)
        assertEquals(full.host, loaded.host)
    }
}
