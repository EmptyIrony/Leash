package dev.leash.personal.desktop.translation

import java.io.IOException
import java.io.InputStream
import java.nio.file.AccessDeniedException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import kotlin.io.path.deleteIfExists
import kotlin.io.path.exists
import kotlin.io.path.fileSize
import kotlin.io.path.isDirectory
import kotlin.io.path.isRegularFile
import kotlin.io.path.listDirectoryEntries
import kotlin.io.path.name
import kotlin.io.path.readBytes
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

/**
 * The translation models on this PC, one folder per model under [root]. A download goes into "<name>.part", is checked file by
 * file against its SHA-256 and only then gets its real name, so a half or damaged download never counts as installed; the next
 * attempt goes on where it stopped. Nothing but these files is requested, and nothing is sent.
 */
internal class TranslationPackStore(
    private val root: Path,
    private val source: String = MOZILLA,
    private val client: OkHttpClient = OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS).readTimeout(30, TimeUnit.SECONDS).build(),
) {
    // a download that was just given up may still be ending when the next one starts, or when everything is deleted
    private val writing = Mutex()

    fun installed(pack: TranslationPack): Boolean =
        pack.files.all { f -> root.resolve(pack.name).resolve(f.name).let { it.isRegularFile() && it.fileSize() == f.size } }

    /** [name]'s bytes, checked once more. A model damaged on disk is removed, so that it is downloaded again. */
    fun read(pack: TranslationPack, name: String): ByteArray {
        val file = pack.files.first { it.name == name }
        val bytes = root.resolve(pack.name).resolve(name).readBytes()
        if (hex(MessageDigest.getInstance("SHA-256").digest(bytes)) != file.sha256) {
            delete(root.resolve(pack.name))
            throw IOException("${pack.name}/$name is damaged")
        }
        return bytes
    }

    /** Everything under [root], half downloads too. */
    fun storedBytes(): Long = if (!root.exists()) 0 else Files.walk(root).use { all -> all.filter { it.isRegularFile() }.mapToLong { it.fileSize() }.sum() }

    suspend fun deleteAll() = writing.withLock { withContext(Dispatchers.IO) { delete(root) } }

    /** Downloads [pack] unless it is there; [onProgress] gets 0 to 1, once per percent. Cancelling keeps what has arrived. */
    suspend fun download(pack: TranslationPack, onProgress: (Float) -> Unit) = writing.withLock { withContext(Dispatchers.IO) { downloadInto(pack, onProgress) } }

    private suspend fun downloadInto(pack: TranslationPack, onProgress: (Float) -> Unit) {
        if (installed(pack)) return
        val part = root.resolve(pack.name + ".part")
        Files.createDirectories(part)
        var finished = 0L
        var told = -1L
        for (file in pack.files) {
            fetch(file, part.resolve(file.name)) { got ->
                val percent = (finished + got) * 100 / pack.size
                if (percent != told) onProgress((finished + got).toFloat() / pack.size)
                told = percent
            }
            finished += file.size
        }
        val folder = root.resolve(pack.name)
        delete(folder)
        rename(part, folder)
        // earlier versions of the same model, and their half downloads
        for (other in root.listDirectoryEntries()) if (other.name.startsWith(pack.family) && other.name != pack.name) delete(other)
    }

    /** A virus scanner may still hold a file that was just written, which Windows answers with "access denied" for a moment. */
    private suspend fun rename(from: Path, to: Path) {
        repeat(RENAME_ATTEMPTS - 1) {
            try {
                Files.move(from, to, StandardCopyOption.ATOMIC_MOVE)
                return
            } catch (_: AccessDeniedException) {
                delay(300)
            }
        }
        Files.move(from, to, StandardCopyOption.ATOMIC_MOVE)
    }

    private suspend fun fetch(file: PackFile, target: Path, onProgress: (Long) -> Unit): Unit = coroutineScope {
        var have = if (target.exists()) target.fileSize() else 0
        if (have > file.size) {
            target.deleteIfExists()
            have = 0
        }
        if (have < file.size) {
            val request = Request.Builder().url(source + file.location).apply { if (have > 0) header("Range", "bytes=$have-") }.build()
            val call = client.newCall(request)
            val abort = launch { try { awaitCancellation() } finally { call.cancel() } } // a blocked read ends with the coroutine
            try {
                call.execute().use { response ->
                    if (!response.isSuccessful) throw IOException("HTTP ${response.code} for ${file.location}")
                    val resumed = response.code == 206 && response.header("Content-Range")?.startsWith("bytes $have-") == true
                    if (!resumed) have = 0
                    val options = if (resumed) arrayOf(StandardOpenOption.APPEND) else arrayOf(StandardOpenOption.CREATE, StandardOpenOption.TRUNCATE_EXISTING, StandardOpenOption.WRITE)
                    Files.newOutputStream(target, *options).use { out ->
                        eachBlock((response.body ?: throw IOException("no content")).byteStream()) { block, count ->
                            ensureActive()
                            have += count
                            if (have > file.size) throw IOException("${file.location} is larger than ${file.size} bytes")
                            out.write(block, 0, count)
                            onProgress(have)
                        }
                    }
                }
            } catch (e: IOException) {
                ensureActive() // given up: not an error of the connection
                throw e
            } finally {
                abort.cancel()
            }
            if (have != file.size) throw IOException("${file.location} ended after $have of ${file.size} bytes")
        }
        if (sha256(target) != file.sha256) {
            target.deleteIfExists()
            throw IOException("${file.location} does not have the expected SHA-256")
        }
    }

    private fun sha256(path: Path): String {
        val digest = MessageDigest.getInstance("SHA-256")
        Files.newInputStream(path).use { input -> eachBlock(input) { block, count -> digest.update(block, 0, count) } }
        return hex(digest.digest())
    }

    private inline fun eachBlock(input: InputStream, onBlock: (ByteArray, Int) -> Unit) {
        val block = ByteArray(1 shl 16)
        while (true) {
            val count = input.read(block)
            if (count < 0) return
            onBlock(block, count)
        }
    }

    private fun delete(path: Path) {
        if (path.isDirectory()) path.listDirectoryEntries().forEach(::delete)
        path.deleteIfExists()
    }

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { b -> (b.toInt() and 0xFF).toString(16).padStart(2, '0') }

    companion object {
        private const val RENAME_ATTEMPTS = 10

        /** Where Firefox itself gets its translation models. */
        const val MOZILLA = "https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-models/"
    }
}
