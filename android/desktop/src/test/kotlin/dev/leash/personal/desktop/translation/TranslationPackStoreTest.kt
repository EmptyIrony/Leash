package dev.leash.personal.desktop.translation

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.io.path.exists
import kotlin.io.path.fileSize
import kotlin.io.path.listDirectoryEntries
import kotlin.io.path.name
import kotlin.io.path.readBytes
import kotlin.io.path.writeBytes
import kotlin.random.Random
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Downloads against a server on this machine that can break off, lie or ignore ranges. */
class TranslationPackStoreTest {
    private val model = Random(1).nextBytes(300_000)
    private val vocabulary = Random(2).nextBytes(5_000)
    private val pack = pack("en-zh-2.2")
    private val root = Files.createTempDirectory("leash-packs")
    private val ranges = CopyOnWriteArrayList<String?>()
    @Volatile private var answer: (HttpExchange, ByteArray) -> Unit = ::whole
    private val threads = Executors.newCachedThreadPool()
    private val server = HttpServer.create(InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0).apply {
        executor = threads
        createContext("/") { exchange ->
            ranges += exchange.requestHeaders.getFirst("Range")
            exchange.use { answer(it, if (it.requestURI.path.endsWith("model")) model else vocabulary) }
        }
        start()
    }
    private val store = TranslationPackStore(root.resolve("translation"), "http://127.0.0.1:${server.address.port}/")

    @After fun stop() {
        server.stop(0)
        threads.shutdownNow()
        root.toFile().deleteRecursively()
    }

    private fun pack(name: String) = TranslationPack(name, listOf(file(PackFile.MODEL, "model", model), file(PackFile.VOCABULARY, "vocab", vocabulary)))

    private fun file(name: String, location: String, bytes: ByteArray) =
        PackFile(name, location, bytes.size.toLong(), MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) })

    private fun whole(exchange: HttpExchange, bytes: ByteArray) {
        val from = exchange.requestHeaders.getFirst("Range")?.removePrefix("bytes=")?.removeSuffix("-")?.toInt()
        if (from == null) {
            exchange.sendResponseHeaders(200, bytes.size.toLong())
            exchange.responseBody.write(bytes)
        } else {
            exchange.responseHeaders.add("Content-Range", "bytes $from-${bytes.size - 1}/${bytes.size}")
            exchange.sendResponseHeaders(206, (bytes.size - from).toLong())
            exchange.responseBody.write(bytes, from, bytes.size - from)
        }
    }

    /** Announces everything, sends half, hangs up. */
    private fun half(exchange: HttpExchange, bytes: ByteArray) {
        exchange.sendResponseHeaders(200, bytes.size.toLong())
        exchange.responseBody.write(bytes, 0, bytes.size / 2)
        exchange.responseBody.flush()
    }

    private fun download(onProgress: (Float) -> Unit = {}) = runBlocking { store.download(pack, onProgress) }

    @Test fun aWholeDownloadIsInstalledAndTellsHowFarItIs() {
        val seen = ArrayList<Float>()
        assertFalse(store.installed(pack))
        download { seen += it }
        assertTrue(store.installed(pack))
        assertEquals(1f, seen.last(), 0f)
        assertEquals(seen.sorted(), seen)
        assertArrayEquals(model, store.read(pack, PackFile.MODEL))
        assertEquals(listOf("en-zh-2.2"), root.resolve("translation").listDirectoryEntries().map { it.name })
        assertEquals(pack.size, store.storedBytes())
        ranges.clear()
        download()
        assertTrue("an installed model is not requested again", ranges.isEmpty())
    }

    @Test fun aWrongChecksumIsNotInstalledAndTheNextAttemptStartsClean() {
        answer = { exchange, bytes -> whole(exchange, bytes.clone().also { it[10] = (it[10] + 1).toByte() }) }
        val error = assertThrows(IOException::class.java) { download() }
        assertTrue(error.message, "SHA-256" in error.message.orEmpty())
        assertFalse(store.installed(pack))
        answer = ::whole
        ranges.clear()
        download()
        assertTrue(store.installed(pack))
        assertEquals("nothing of the bad file is kept", listOf(null, null), ranges.toList())
    }

    @Test fun aBrokenDownloadIsNotInstalledAndGoesOnWhereItStopped() {
        answer = ::half
        assertThrows(IOException::class.java) { download() }
        assertFalse(store.installed(pack))
        val got = root.resolve("translation").resolve("en-zh-2.2.part").resolve(PackFile.MODEL).fileSize()
        assertTrue("$got", got in 1 until model.size)
        answer = ::whole
        ranges.clear()
        download()
        assertEquals(listOf("bytes=$got-", null), ranges.toList())
        assertArrayEquals(model, store.read(pack, PackFile.MODEL))
    }

    @Test fun aServerWithoutRangesSendsTheFileAnew() {
        answer = ::half
        assertThrows(IOException::class.java) { download() }
        answer = { exchange, bytes ->
            exchange.sendResponseHeaders(200, bytes.size.toLong())
            exchange.responseBody.write(bytes)
        }
        download()
        assertArrayEquals(model, store.read(pack, PackFile.MODEL))
    }

    @Test fun anErrorPageIsNotAModel() {
        answer = { exchange, _ -> exchange.sendResponseHeaders(404, -1) }
        assertThrows(IOException::class.java) { download() }
        assertFalse(store.installed(pack))
    }

    @Test fun aDownloadGivenUpEndsAtOnceAndCanBeStartedAgain() {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        answer = { exchange, bytes ->
            half(exchange, bytes)
            started.countDown()
            release.await(20, TimeUnit.SECONDS)
        }
        runBlocking {
            val job = launch(Dispatchers.Default) { store.download(pack) {} }
            assertTrue(started.await(10, TimeUnit.SECONDS))
            val before = System.nanoTime()
            job.cancelAndJoin()
            assertTrue("waited for the server", System.nanoTime() - before < 5_000_000_000)
        }
        release.countDown()
        assertFalse(store.installed(pack))
        answer = ::whole
        download()
        assertTrue(store.installed(pack))
    }

    @Test fun aModelDamagedOnDiskIsRemoved() {
        download()
        val file = root.resolve("translation").resolve(pack.name).resolve(PackFile.MODEL)
        file.writeBytes(file.readBytes().also { it[0] = (it[0] + 1).toByte() })
        assertThrows(IOException::class.java) { store.read(pack, PackFile.MODEL) }
        assertFalse(store.installed(pack))
    }

    @Test fun aNewVersionReplacesTheOldOneAndDeletingLeavesNothing() {
        download()
        val newer = pack("en-zh-3.0")
        val other = pack("en-ja-1.0")
        runBlocking {
            store.download(other) {}
            store.download(newer) {}
        }
        assertFalse(store.installed(pack))
        assertTrue(store.installed(newer))
        assertTrue(store.installed(other))
        runBlocking { store.deleteAll() }
        assertEquals(0, store.storedBytes())
        assertFalse(root.resolve("translation").exists())
    }
}
