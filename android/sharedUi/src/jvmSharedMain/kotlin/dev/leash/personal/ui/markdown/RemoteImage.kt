package dev.leash.personal.ui.markdown

import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.Issue
import java.io.ByteArrayOutputStream
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

private val http by lazy { OkHttpClient.Builder().callTimeout(30, TimeUnit.SECONDS).build() }

internal actual suspend fun fetchRemoteImage(url: String): ByteArray = withContext(Dispatchers.IO) {
    http.newCall(Request.Builder().url(url).build()).execute().use { r ->
        if (!r.isSuccessful) throw BridgeError(r.code, r.message.ifEmpty { "HTTP " + r.code })
        val out = ByteArrayOutputStream()
        val buf = ByteArray(32 * 1024)
        val body = r.body?.byteStream() ?: throw BridgeError(-3, "Empty response", issue = Issue.EmptyResponse)
        while (true) {
            val n = body.read(buf)
            if (n < 0) break
            out.write(buf, 0, n)
            if (out.size() > FileLimits.MAX_INLINE_IMAGE_BYTES) throw BridgeError(FileLimits.FILE_TOO_LARGE, "Image is larger than 16 MB", issue = Issue.ImageTooLarge)
        }
        out.toByteArray()
    }
}
