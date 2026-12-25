package dev.leash.personal.core

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json

/**
 * The outbox in a folder of the app's private storage: outbox.json, and one file per picture or attachment. Every file is
 * written beside its place and moved into it, blobs before the index that names them, so a kill at any moment leaves a
 * readable outbox. A full disk costs the restart, not the message: it stays in memory and is sent.
 */
class FileOutboxStore(private val folder: File) : OutboxStore {
    private val index = File(folder, INDEX)
    private val json = Json { ignoreUnknownKeys = true }
    private val items = ListSerializer(OutboxItem.serializer())

    override suspend fun load(): List<OutboxItem> = withContext(Dispatchers.IO) {
        val saved = try {
            json.decodeFromString(items, index.readText())
        } catch (_: IOException) {
            emptyList()
        } catch (_: SerializationException) {
            emptyList()
        }
        // written, but the app was killed before the index named them (or after it stopped to)
        val known = saved.flatMapTo(HashSet()) { it.blobs } + INDEX
        folder.listFiles()?.forEach { if (it.name !in known) it.delete() }
        saved
    }

    override suspend fun save(items: List<OutboxItem>, adding: Map<String, ByteArray>, removing: List<String>): Boolean = withContext(Dispatchers.IO) {
        try {
            folder.mkdirs()
            for ((name, data) in adding) replace(File(folder, name), data)
            replace(index, json.encodeToString(this@FileOutboxStore.items, items).toByteArray())
            for (name in removing) File(folder, name).delete()
            true
        } catch (_: IOException) {
            false
        }
    }

    override suspend fun blob(name: String): ByteArray? = withContext(Dispatchers.IO) {
        try { File(folder, name).readBytes() } catch (_: IOException) { null }
    }

    private fun replace(target: File, data: ByteArray) {
        val temp = File(folder, target.name + ".tmp")
        temp.writeBytes(data)
        Files.move(temp.toPath(), target.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    }

    private companion object {
        const val INDEX = "outbox.json"
    }
}
