package dev.leash.personal.desktop.translation

import dev.leash.personal.core.ThoughtTranslationBackend
import dev.leash.personal.core.TranslationAvailability
import java.nio.file.Path
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Thought translation on Windows: Mozilla's Firefox Translations models (MPL 2.0), run by [MarianTranslator] on this PC, which the
 * text never leaves; in Chinese, [DeveloperTerms] stay English. One thread of the lowest priority does all the work, so the window stays smooth. The model (about 130 MB in
 * memory) is loaded for the first text and dropped after [idle] without one.
 */
internal class MozillaTranslationBackend(
    private val store: TranslationPackStore,
    private val packs: Map<String, TranslationPack> = TranslationPackTable.packs,
    private val idle: Duration = 3.minutes,
    private val load: (String, TranslationPack) -> LineTranslator = { language, pack -> TextTranslator.load(language, pack, store)::translate },
) : ThoughtTranslationBackend {
    constructor(folder: Path) : this(TranslationPackStore(folder))

    private val worker = ThreadPoolExecutor(1, 1, 10, TimeUnit.SECONDS, LinkedBlockingQueue()) { task ->
        Thread(task, "leash-translation").apply { isDaemon = true; priority = Thread.MIN_PRIORITY }
    }.apply { allowCoreThreadTimeOut(true) }.asCoroutineDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + worker)

    // both only on [worker]
    private var loaded: Pair<String, LineTranslator>? = null
    private var unload: Job? = null

    private fun pack(language: String) = requireNotNull(packs[language]) { "no translation model for $language" }

    override suspend fun isModelDownloaded(targetLanguage: String): TranslationAvailability = withContext(Dispatchers.IO) {
        val pack = packs[targetLanguage]
        when {
            pack == null -> TranslationAvailability.Unsupported
            store.installed(pack) -> TranslationAvailability.Installed
            else -> TranslationAvailability.DownloadRequired
        }
    }

    override fun modelSize(targetLanguage: String): Long? = packs[targetLanguage]?.size

    override suspend fun downloadModel(targetLanguage: String) = downloadModel(targetLanguage) {}

    override suspend fun downloadModel(targetLanguage: String, onProgress: (Float) -> Unit) = store.download(pack(targetLanguage), onProgress)

    override suspend fun storedBytes(): Long = withContext(Dispatchers.IO) { store.storedBytes() }

    override suspend fun deleteModels() = withContext(worker) {
        loaded = null
        store.deleteAll()
    }

    override suspend fun translate(text: String, targetLanguage: String): String = withContext(worker) {
        unload?.cancel()
        try {
            val translator = loaded?.takeIf { it.first == targetLanguage }?.second ?: run {
                loaded = null // before the next one is read, not both at once
                load(targetLanguage, pack(targetLanguage)).also { loaded = targetLanguage to it }
            }
            translator(text) { ensureActive() }
        } finally {
            unload = scope.launch {
                delay(idle)
                loaded = null
                System.gc() // about 10 ms; without it the heap keeps the model until something else fills it
            }
        }
    }

    suspend fun isLoaded(): Boolean = withContext(worker) { loaded != null }

    override fun close() {
        scope.cancel()
        worker.close()
    }
}
