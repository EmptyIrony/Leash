package dev.leash.personal.core

import dev.leash.personal.core.platform.PlatformUuid
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.job
import kotlinx.coroutines.launch

enum class TranslationAvailability { Checking, Installed, DownloadRequired, Unsupported }

data class ThoughtTranslationState(
    val enabled: Boolean = false,
    val targetLanguage: String = ThoughtTranslatorText.resolveTargetLanguage(null),
    val availability: TranslationAvailability = TranslationAvailability.Checking,
    val isDownloading: Boolean = false,
    /** 0 to 1 while downloading; null where the platform does not say. */
    val downloadFraction: Float? = null,
    /** What downloaded models take on disk; 0 where the platform does not say. */
    val storedBytes: Long = 0,
    val downloadError: String? = null,
    val readinessVersion: Int = 0,
)

/** Abstraction over the platform's engine (Google ML Kit on Android, Mozilla's models on Windows) so JVM unit tests can exercise queueing and caching deterministically. */
interface ThoughtTranslationBackend {
    suspend fun isModelDownloaded(targetLanguage: String): TranslationAvailability
    suspend fun downloadModel(targetLanguage: String)
    suspend fun translate(text: String, targetLanguage: String): String
    fun close() {}

    // For platforms where Leash keeps the models itself (Windows) instead of the system:

    /** [downloadModel], telling how far it is (0 to 1). */
    suspend fun downloadModel(targetLanguage: String, onProgress: (Float) -> Unit) = downloadModel(targetLanguage)

    /** The download's size in bytes; null where the platform does not say. */
    fun modelSize(targetLanguage: String): Long? = null
    suspend fun storedBytes(): Long = 0
    suspend fun deleteModels() {}
}

/** Explicit no-op backend for platforms without an on-device translation engine. */
object UnsupportedThoughtTranslationBackend : ThoughtTranslationBackend {
    override suspend fun isModelDownloaded(targetLanguage: String): TranslationAvailability =
        TranslationAvailability.Unsupported

    override suspend fun downloadModel(targetLanguage: String) {
        throw UnsupportedOperationException("On-device thought translation is not available on this platform")
    }

    override suspend fun translate(text: String, targetLanguage: String): String {
        throw UnsupportedOperationException("On-device thought translation is not available on this platform")
    }
}

/**
 * App-wide on-device Gemini thought translator (mirrors iOS `ThoughtTranslator`).
 * Uses bounded LIFO workers, incremental paragraph caching, and automatic first-enable language pack download.
 * Owned explicitly by [AppModel] with an explicit [scope] and [backend] (no global singleton or hidden platform default).
 */
class ThoughtTranslator(
    private val scope: CoroutineScope,
    private val backend: ThoughtTranslationBackend = UnsupportedThoughtTranslationBackend,
) {
    private val _state = MutableStateFlow(ThoughtTranslationState())
    val state: StateFlow<ThoughtTranslationState> = _state
    private val s: ThoughtTranslationState get() = _state.value

    private data class Job(
        val item: MessageItem,
        var targetSource: String?, // null = full trimmed text
        var onUpdated: () -> Unit,
    )

    private sealed interface PendingRetranslate {
        data class Prefix(val source: String) : PendingRetranslate
        data object Full : PendingRetranslate
    }

    private val queue = ArrayDeque<Job>()
    private val queuedIds = mutableMapOf<PlatformUuid, Job>()
    private val inFlightIds = mutableSetOf<PlatformUuid>()
    private val retranslateAfterFlight = mutableMapOf<PlatformUuid, Pair<PendingRetranslate, () -> Unit>>()
    private val blockCache = LinkedHashMap<String, String>(64, 0.75f, false)
    private val lineCache = LinkedHashMap<String, String>(128, 0.75f, false)
    private var activeWorkers = 0
    private var autoPromptedDownload = false
    /** The coroutine the running download is part of. */
    private var download: kotlinx.coroutines.Job? = null

    val enabled: Boolean get() = s.enabled
    val targetLanguage: String get() = s.targetLanguage

    fun configure(enabled: Boolean, savedTargetLang: String) {
        val resolved = ThoughtTranslatorText.resolveTargetLanguage(savedTargetLang)
        val langChanged = resolved != s.targetLanguage
        if (langChanged) {
            cancelDownload()
            clearCaches()
        }
        _state.update {
            it.copy(
                enabled = enabled,
                targetLanguage = resolved,
                availability = if (langChanged) TranslationAvailability.Checking else it.availability,
                downloadError = null,
            )
        }
        if (enabled) {
            scope.launch {
                val avail = refreshAvailability()
                if (avail == TranslationAvailability.DownloadRequired && !autoPromptedDownload) {
                    autoPromptedDownload = true
                    downloadModel(userInitiated = false)
                }
            }
        } else {
            cancelPendingWork()
        }
    }

    fun setEnabled(enabled: Boolean) {
        if (enabled == s.enabled) return
        _state.update { it.copy(enabled = enabled, downloadError = null) }
        if (enabled) {
            scope.launch {
                val avail = refreshAvailability()
                if (avail == TranslationAvailability.DownloadRequired) {
                    autoPromptedDownload = true
                    downloadModel(userInitiated = true)
                }
            }
        } else {
            cancelPendingWork()
        }
    }

    fun setTargetLanguage(lang: String) {
        val resolved = ThoughtTranslatorText.resolveTargetLanguage(lang)
        if (resolved == s.targetLanguage) return
        cancelPendingWork()
        clearCaches()
        autoPromptedDownload = false
        _state.update {
            it.copy(
                targetLanguage = resolved,
                availability = TranslationAvailability.Checking,
                downloadError = null,
            )
        }
        scope.launch {
            val avail = refreshAvailability()
            if (s.enabled && avail == TranslationAvailability.DownloadRequired) {
                autoPromptedDownload = true
                downloadModel(userInitiated = true)
            }
        }
    }

    suspend fun refreshAvailability(): TranslationAvailability {
        val target = s.targetLanguage
        val prev = s.availability
        val next = try {
            backend.isModelDownloaded(target)
        } catch (_: Throwable) {
            TranslationAvailability.DownloadRequired
        }
        val stored = try { backend.storedBytes() } catch (e: CancellationException) { throw e } catch (_: Throwable) { 0L }
        if (target != s.targetLanguage) return s.availability
        val becameInstalled = next == TranslationAvailability.Installed && prev != TranslationAvailability.Installed
        _state.update {
            it.copy(
                availability = next,
                storedBytes = stored,
                readinessVersion = if (becameInstalled) it.readinessVersion + 1 else it.readinessVersion,
            )
        }
        return next
    }

    fun requestDownload(userInitiated: Boolean = true) {
        scope.launch { downloadModel(userInitiated) }
    }

    suspend fun downloadModel(userInitiated: Boolean) {
        if (s.isDownloading) return
        val target = s.targetLanguage
        val own = currentCoroutineContext().job
        download = own
        _state.update { it.copy(isDownloading = true, downloadFraction = null, downloadError = null) }
        try {
            backend.downloadModel(target) { f -> _state.update { if (it.isDownloading) it.copy(downloadFraction = f) else it } }
            val stored = backend.storedBytes()
            endDownload(own) {
                it.copy(availability = TranslationAvailability.Installed, storedBytes = stored, readinessVersion = it.readinessVersion + 1)
            }
        } catch (e: CancellationException) {
            endDownload(own) { it }
            throw e
        } catch (e: Throwable) {
            endDownload(own) {
                it.copy(
                    availability = TranslationAvailability.DownloadRequired,
                    downloadError = if (userInitiated) (e.message ?: "Download failed") else null,
                )
            }
        }
    }

    /** Applies the outcome of the download [own] belongs to, unless it was given up meanwhile (switched off, another language). */
    private fun endDownload(own: kotlinx.coroutines.Job, outcome: (ThoughtTranslationState) -> ThoughtTranslationState) {
        if (download !== own) return
        download = null
        _state.update { outcome(it.copy(isDownloading = false, downloadFraction = null)) }
    }

    private fun cancelDownload() {
        val running = download ?: return
        download = null
        _state.update { it.copy(isDownloading = false, downloadFraction = null) }
        running.cancel()
    }

    /** The size of the target language's model in bytes; null where the platform does not say. */
    fun modelSize(): Long? = backend.modelSize(s.targetLanguage)

    /** Removes every downloaded model. Turn translation off first, or the next thought downloads one again. */
    fun deleteModels() {
        cancelPendingWork()
        scope.launch {
            try { backend.deleteModels() } catch (e: CancellationException) { throw e } catch (_: Throwable) { } // what is left shows in storedBytes
            refreshAvailability()
        }
    }

    fun translateCompletedParagraphsIfNeeded(item: MessageItem, onUpdated: () -> Unit) {
        if (!s.enabled || item.role != MessageItem.Role.Thought) return
        val prefix = ThoughtTranslatorText.completedParagraphPrefix(item.text) ?: return
        enqueue(item, targetSource = prefix, onUpdated = onUpdated)
    }

    fun translateIfNeeded(item: MessageItem, live: Boolean, onUpdated: () -> Unit) {
        if (!s.enabled || item.role != MessageItem.Role.Thought) return
        if (live) {
            translateCompletedParagraphsIfNeeded(item, onUpdated)
            return
        }
        val trimmed = item.text.trim()
        if (trimmed.isEmpty()) return
        enqueue(item, targetSource = null, onUpdated = onUpdated)
    }

    private fun enqueue(item: MessageItem, targetSource: String?, onUpdated: () -> Unit) {
        val target = s.targetLanguage
        val source = targetSource ?: item.text.trim()
        if (source.isEmpty() || !ThoughtTranslatorText.needsTranslationFromEnglish(source, target)) return
        if (item.translatedSource == source && item.translatedText != null) return
        // Already cached whole block -> instant zero-latency apply.
        val cacheKey = "$target\u0000$source"
        blockCache[cacheKey]?.let { cached ->
            commit(item, source, cached, onUpdated)
            return
        }
        if (item.id in inFlightIds) {
            val incoming = if (targetSource == null) PendingRetranslate.Full else PendingRetranslate.Prefix(targetSource)
            val prev = retranslateAfterFlight[item.id]?.first
            val merged = mergePending(prev, incoming)
            retranslateAfterFlight[item.id] = merged to onUpdated
            return
        }
        val existing = queuedIds[item.id]
        if (existing != null) {
            existing.targetSource = mergeQueuedTarget(existing.targetSource, targetSource)
            existing.onUpdated = onUpdated
            return
        }
        val job = Job(item, targetSource, onUpdated)
        item.isTranslating = true
        queuedIds[item.id] = job
        queue.addLast(job)
        onUpdated()
        pump()
    }

    private fun mergeQueuedTarget(a: String?, b: String?): String? = when {
        a == null || b == null -> null
        b.length > a.length -> b
        else -> a
    }

    private fun mergePending(prev: PendingRetranslate?, next: PendingRetranslate): PendingRetranslate = when {
        prev == PendingRetranslate.Full || next == PendingRetranslate.Full -> PendingRetranslate.Full
        prev is PendingRetranslate.Prefix && next is PendingRetranslate.Prefix ->
            if (next.source.length >= prev.source.length) next else prev
        else -> next
    }

    private fun pump() {
        while (activeWorkers < MAX_CONCURRENT && queue.isNotEmpty() && s.enabled) {
            val job = queue.removeLast() // LIFO: newest visible thought first
            queuedIds.remove(job.item.id)
            activeWorkers++
            inFlightIds += job.item.id
            scope.launch {
                try {
                    runJob(job)
                } finally {
                    inFlightIds.remove(job.item.id)
                    activeWorkers--
                    val follow = retranslateAfterFlight.remove(job.item.id)
                    if (follow != null && s.enabled) {
                        val (pending, cb) = follow
                        enqueue(job.item, (pending as? PendingRetranslate.Prefix)?.source, cb)
                    } else if (job.item.id !in queuedIds && job.item.isTranslating) {
                        job.item.isTranslating = false
                        job.onUpdated()
                    }
                    pump()
                }
            }
        }
    }

    private suspend fun runJob(job: Job) {
        val target = s.targetLanguage
        if (!s.enabled) return
        val avail = if (s.availability == TranslationAvailability.Installed) {
            TranslationAvailability.Installed
        } else {
            refreshAvailability()
        }
        if (avail == TranslationAvailability.Unsupported) return
        if (avail == TranslationAvailability.DownloadRequired) {
            if (!autoPromptedDownload) {
                autoPromptedDownload = true
                downloadModel(userInitiated = false)
            }
            if (s.availability != TranslationAvailability.Installed) return
        }
        val source = job.targetSource ?: job.item.text.trim()
        if (source.isEmpty() || !ThoughtTranslatorText.needsTranslationFromEnglish(source, target)) return
        val cacheKey = "$target\u0000$source"
        val translated = blockCache[cacheKey] ?: try {
            val res = ThoughtTranslatorText.translatePreservingStructure(
                source = source,
                targetLang = target,
                lookupLine = { core -> lineCache["$target\u0000$core"] },
                storeLine = { core, value -> putBounded(lineCache, "$target\u0000$core", value, LINE_CACHE_LIMIT) },
                translateSegment = { segment -> backend.translate(segment, target) },
            )
            putBounded(blockCache, cacheKey, res, BLOCK_CACHE_LIMIT)
            res
        } catch (e: CancellationException) {
            throw e
        } catch (_: Throwable) {
            return // Silent fallback: keep original English text
        }
        if (target == s.targetLanguage && s.enabled) {
            commit(job.item, source, translated, job.onUpdated)
        }
    }

    private fun commit(item: MessageItem, source: String, translated: String, onUpdated: () -> Unit) {
        if (!s.enabled) return
        val currentTrimmed = item.text.trim()
        val prevSource = item.translatedSource
        if (prevSource != null && prevSource.length > source.length && currentTrimmed.startsWith(prevSource)) {
            return // Never downgrade a longer valid prefix with a shorter stale pass
        }
        if (currentTrimmed != source && !currentTrimmed.startsWith(source)) return
        item.translatedSource = source
        item.translatedText = translated
        item.isTranslating = false
        onUpdated()
    }

    private fun cancelPendingWork() {
        cancelDownload()
        while (queue.isNotEmpty()) {
            val j = queue.removeFirst()
            j.item.isTranslating = false
            j.onUpdated()
        }
        queuedIds.clear()
        retranslateAfterFlight.clear()
    }

    private fun clearCaches() {
        blockCache.clear()
        lineCache.clear()
    }

    private fun putBounded(map: LinkedHashMap<String, String>, key: String, value: String, limit: Int) {
        if (map.size >= limit && key !in map) {
            val oldest = map.keys.firstOrNull()
            if (oldest != null) map.remove(oldest)
        }
        map[key] = value
    }

    companion object {
        private const val MAX_CONCURRENT = 3
        private const val BLOCK_CACHE_LIMIT = 256
        private const val LINE_CACHE_LIMIT = 512
    }
}
