package dev.leash.personal.desktop.settings

import dev.leash.personal.core.SecretBox
import dev.leash.personal.core.Settings
import dev.leash.personal.core.SettingsStore
import java.io.IOException
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json

/**
 * [Settings] as one JSON file (%APPDATA%\Leash\settings.json on Windows, see [settingsFile]). The token and the voice API key
 * are sealed by [secrets]; everything else is plain. A missing or unreadable file is a fresh install. Writes go to a temp file
 * moved over the old one, so a crash never leaves half a file.
 */
class FileSettingsStore(private val file: Path, private val secrets: SecretBox) : SettingsStore {
    override suspend fun load(): Settings = withContext(Dispatchers.IO) {
        val text = try {
            Files.readString(file)
        } catch (e: NoSuchFileException) {
            return@withContext Settings()
        } catch (e: IOException) {
            System.err.println("Leash: cannot read $file: ${e.message}")
            return@withContext Settings()
        }
        val stored = try {
            json.decodeFromString<Settings>(text)
        } catch (e: IllegalArgumentException) {
            System.err.println("Leash: $file is not valid settings, starting fresh: ${e.message}")
            return@withContext Settings()
        }
        stored.copy(token = open(stored.token), voiceApiKey = open(stored.voiceApiKey))
    }

    override suspend fun save(settings: Settings) = withContext(Dispatchers.IO) {
        val sealed = settings.copy(token = seal(settings.token), voiceApiKey = seal(settings.voiceApiKey))
        file.parent?.let { Files.createDirectories(it) }
        val tmp = file.resolveSibling(file.fileName.toString() + ".tmp")
        Files.writeString(tmp, json.encodeToString(Settings.serializer(), sealed))
        Files.move(tmp, file, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
        Unit
    }

    private fun seal(plain: String) = if (plain.isEmpty()) "" else secrets.encrypt(plain)

    /** A secret that does not open is gone: the user pairs (or enters the key) again. */
    private fun open(sealed: String) = if (sealed.isEmpty()) "" else secrets.decrypt(sealed) ?: ""

    companion object {
        private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true; prettyPrint = true }

        /** %APPDATA%\Leash\settings.json; ~/.leash/settings.json where APPDATA is not set (not Windows). */
        fun settingsFile(): Path =
            System.getenv("APPDATA")?.takeIf { it.isNotBlank() }?.let { Path.of(it, "Leash", "settings.json") }
                ?: Path.of(System.getProperty("user.home"), ".leash", "settings.json")
    }
}
