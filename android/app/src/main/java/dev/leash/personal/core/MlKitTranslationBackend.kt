package dev.leash.personal.core

import com.google.android.gms.tasks.Task
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.TranslateRemoteModel
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.Translator
import com.google.mlkit.nl.translate.TranslatorOptions
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine

/** Android on-device Google ML Kit translation backend (`en` -> targetLanguage). */
class MlKitTranslationBackend : ThoughtTranslationBackend {
    private var cachedTarget: String? = null
    private var cachedTranslator: Translator? = null

    private fun mlKitCode(lang: String): String? = TranslateLanguage.fromLanguageTag(lang)

    @Synchronized
    private fun translatorFor(targetLanguage: String): Translator {
        val code = mlKitCode(targetLanguage) ?: throw IllegalArgumentException("Unsupported ML Kit language: $targetLanguage")
        val existing = cachedTranslator
        if (existing != null && cachedTarget == code) return existing
        existing?.close()
        val opts = TranslatorOptions.Builder()
            .setSourceLanguage(TranslateLanguage.ENGLISH)
            .setTargetLanguage(code)
            .build()
        return Translation.getClient(opts).also {
            cachedTarget = code
            cachedTranslator = it
        }
    }

    override suspend fun isModelDownloaded(targetLanguage: String): TranslationAvailability {
        val code = mlKitCode(targetLanguage) ?: return TranslationAvailability.Unsupported
        return try {
            val mgr = RemoteModelManager.getInstance()
            val targetReady = mgr.isModelDownloaded(TranslateRemoteModel.Builder(code).build()).awaitResult()
            val enReady = mgr.isModelDownloaded(TranslateRemoteModel.Builder(TranslateLanguage.ENGLISH).build()).awaitResult()
            if (targetReady && enReady) TranslationAvailability.Installed else TranslationAvailability.DownloadRequired
        } catch (_: Throwable) {
            TranslationAvailability.DownloadRequired
        }
    }

    override suspend fun downloadModel(targetLanguage: String) {
        val conditions = DownloadConditions.Builder().build()
        translatorFor(targetLanguage).downloadModelIfNeeded(conditions).awaitResult()
    }

    override suspend fun translate(text: String, targetLanguage: String): String =
        translatorFor(targetLanguage).translate(text).awaitResult()

    @Synchronized
    override fun close() {
        cachedTranslator?.close()
        cachedTranslator = null
        cachedTarget = null
    }
}

private suspend fun <T> Task<T>.awaitResult(): T = suspendCancellableCoroutine { cont ->
    addOnSuccessListener { result -> if (cont.isActive) cont.resume(result) }
    addOnFailureListener { err -> if (cont.isActive) cont.resumeWithException(err) }
    addOnCanceledListener { cont.cancel() }
}
