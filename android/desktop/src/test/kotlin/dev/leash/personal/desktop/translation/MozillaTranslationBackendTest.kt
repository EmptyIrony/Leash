package dev.leash.personal.desktop.translation

import dev.leash.personal.core.ThoughtTranslatorText
import dev.leash.personal.core.TranslationAvailability
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class MozillaTranslationBackendTest {
    private val nowhere: Path = Files.createTempDirectory("leash-no-packs").also { it.toFile().deleteOnExit() }

    @Test fun everyLanguageTheAppOffersHasItsModel() {
        assertEquals(ThoughtTranslatorText.supportedTargets.map { it.code }.toSet(), TranslationPackTable.packs.keys)
        for ((language, pack) in TranslationPackTable.packs) {
            assertTrue(pack.name, pack.name.startsWith("en-$language-"))
            assertTrue(pack.name, pack.files.all { it.sha256.matches(Regex("[0-9a-f]{64}")) && it.size > 0 })
            assertTrue(pack.name, pack.size < 100_000_000)
        }
        assertTrue(TranslationPackStore.MOZILLA.startsWith("https://"))
    }

    @Test fun aMissingModelAsksForItsDownloadAndAnUnknownLanguageIsUnsupported() = runBlocking {
        val backend = MozillaTranslationBackend(nowhere)
        assertEquals(TranslationAvailability.DownloadRequired, backend.isModelDownloaded("zh"))
        assertEquals(TranslationAvailability.Unsupported, backend.isModelDownloaded("xx"))
        assertEquals(TranslationPackTable.packs.getValue("zh").size, backend.modelSize("zh"))
        backend.close()
    }

    @Test fun theModelIsLoadedForTheFirstTextAndDroppedWhenIdle() = runBlocking {
        val loads = CopyOnWriteArrayList<String>()
        val threads = CopyOnWriteArrayList<Thread>()
        val backend = MozillaTranslationBackend(TranslationPackStore(nowhere), idle = 300.milliseconds, load = { language, _ ->
            loads += language
            { text, _ -> threads += Thread.currentThread(); "[$language] $text" }
        })
        assertFalse(backend.isLoaded())
        assertEquals("[zh] one", backend.translate("one", "zh"))
        assertEquals("[zh] two", backend.translate("two", "zh"))
        assertTrue(backend.isLoaded())
        assertEquals(listOf("zh"), loads.toList())
        assertTrue(threads.all { it.priority == Thread.MIN_PRIORITY && it.isDaemon })
        withTimeout(5_000) { while (backend.isLoaded()) delay(20) }
        assertEquals("[zh] three", backend.translate("three", "zh"))
        assertEquals("[ja] four", backend.translate("four", "ja"))
        assertEquals(listOf("zh", "zh", "ja"), loads.toList())
        backend.deleteModels()
        assertFalse(backend.isLoaded())
        backend.close()
    }

    @Test fun aTranslationGivenUpStops() = runBlocking {
        val ended = CopyOnWriteArrayList<Throwable>()
        val started = CompletableDeferred<Unit>()
        val endless: LineTranslator = { _, checkpoint ->
            started.complete(Unit)
            try {
                while (true) {
                    checkpoint()
                    Thread.sleep(5)
                }
                @Suppress("UNREACHABLE_CODE") ""
            } catch (e: CancellationException) {
                ended += e
                throw e
            }
        }
        val backend = MozillaTranslationBackend(TranslationPackStore(nowhere), idle = 1.minutes, load = { _, _ -> endless })
        val job = launch(Dispatchers.Default) { backend.translate("endless", "zh") }
        withTimeout(60_000) { started.await() } // its thread has the lowest priority: on a busy computer it comes late
        withTimeout(60_000) { job.cancelAndJoin() }
        backend.isLoaded() // waits for the worker
        assertEquals(1, ended.size)
        backend.close()
    }

    /** The real model: only where LEASH_TRANSLATION_MODELS names a folder that has it (as the app's Models/translation). */
    @Test fun translatesWithTheRealModel() = runBlocking {
        val folder = System.getenv("LEASH_TRANSLATION_MODELS")
        assumeTrue("no translation models on this machine", folder != null)
        val store = TranslationPackStore(Path.of(folder))
        assumeTrue("no en-zh model in $folder", store.installed(TranslationPackTable.packs.getValue("zh")))
        val backend = MozillaTranslationBackend(store)
        assertEquals("完善滚动行为", backend.translate("Refining the Scrolling Behavior", "zh"))
        val kept = backend.translate("Since LEASHCODE0TOKEN returns early, I'll read src/theme/colors.ts first. It defines the colors.", "zh")
        assertTrue(kept, "LEASHCODE0TOKEN" in kept && "src/theme/colors.ts" in kept && "颜色" in kept)
        assertFalse("ASCII comma beside Chinese: $kept", Regex("""\p{IsHan}[,;:]""").containsMatchIn(kept))
        for ((english, chinese) in listOf(
            "The race condition is gone, but the callback still fires twice." to "race condition 已经消失，但 callback 仍然会发射两次。",
            "I suspect the socket pool is exhausted because connections are never returned." to "我怀疑 socket pool 已经筋疲力尽，因为连接永远不会恢复。",
            "The payload sent to the endpoint is missing the token, which is why the middleware rejects it." to
                "发送给 endpoint 的 payload 缺少 token，这就是为什么中间件会拒绝它。",
            "Holding the mutex while waiting for the network could cause a deadlock." to "在等待网络时握持 mutex 可能会导致 deadlock。",
            "I'll commit to this approach for now." to "我现在会承诺采用这种方法。",
        )) assertEquals(chinese, backend.translate(english, "zh"))
        val both = backend.translate("LEASHCODE0TOKEN holds the hook.", "zh")
        assertTrue(both, "LEASHCODE0TOKEN" in both && " hook" in both)
        val paragraph = "Now I'm examining the request handler. It validates the payload, writes a row to the database, and then publishes " +
            "an event to the message queue. If the publish step fails, the row stays behind and the retry creates a duplicate. I think " +
            "the cleanest solution is to wrap both steps in a transaction and publish from an outbox table afterwards."
        val start = System.nanoTime()
        println("60 words: " + backend.translate(paragraph, "zh") + " (" + (System.nanoTime() - start) / 1_000_000 + " ms)")
        backend.close()
    }
}
