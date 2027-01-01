package dev.leash.personal.core

import dev.leash.personal.core.platform.Base64Codec
import dev.leash.personal.core.platform.ByteSink
import dev.leash.personal.core.platform.PlatformUuid
import dev.leash.personal.core.platform.formatFixed
import dev.leash.personal.core.platform.randomUuid
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.protocol.CallProblem
import dev.leash.personal.core.protocol.FileChunk
import dev.leash.personal.core.protocol.FileData
import dev.leash.personal.core.protocol.FileText
import dev.leash.personal.core.protocol.ReadFileChunkParams
import dev.leash.personal.core.protocol.ReadFileMode
import dev.leash.personal.core.protocol.ReadFileParams
import dev.leash.personal.core.protocol.UploadParams
import dev.leash.personal.core.protocol.UploadResult
import dev.leash.personal.core.protocol.decodeBase64
import dev.leash.personal.core.protocol.decodeResult
import dev.leash.personal.core.protocol.toProtocolJson
import dev.leash.personal.ui.markdown.ImageDimensions
import dev.leash.personal.ui.markdown.ImageHeaderSize
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonElement

/** Size limits of files moving between this client and the agent's host (ios AppModel.maxUpload / maxDownload). */
object FileLimits {
    /**
     * Client to host. The bridge takes 25 MB in one `bridge/upload` call (base64, no chunking), but OkHttp refuses to queue
     * more than 16 MiB of outgoing frames and closes the socket when one frame would pass it. Base64 adds a third plus the
     * JSON around it, so the whole file goes out only up to 11 MiB (14.7 MiB on the wire). Larger files need a chunked
     * upload in the bridge.
     */
    const val MAX_UPLOAD_BYTES = 11 * 1024 * 1024
    const val MAX_UPLOAD_TEXT = "11 MB"

    /** Host to client: the bridge's own cap (its error is [FILE_TOO_LARGE]). */
    const val MAX_DOWNLOAD_BYTES = 32 * 1024 * 1024

    /** Inline images are fetched up to this size. */
    const val MAX_INLINE_IMAGE_BYTES = 16 * 1024 * 1024

    /** Maximum bytes per chunk when streaming an inline image over the bridge socket. */
    const val MAX_INLINE_IMAGE_CHUNK_BYTES = 256 * 1024

    /** A text file is shown with line numbers up to this size; anything bigger goes to an external viewer. */
    const val MAX_TEXT_VIEW_BYTES = 2 * 1024 * 1024

    /** bridge/readFile and bridge/upload: the file is over the bridge's limit. */
    const val FILE_TOO_LARGE = -32007

    /** 1_500_000 -> "1.5 MB" (decimal units, like the iOS file size style). */
    fun sizeText(bytes: Long): String {
        if (bytes < 1000) return "$bytes B"
        val units = listOf("KB", "MB", "GB")
        var v = bytes / 1000.0
        var u = 0
        while (v >= 1000 && u < units.lastIndex) { v /= 1000; u++ }
        val s = if (v >= 100 || u == 0 && v >= 10) formatFixed(v, 0) else formatFixed(v, 1)
        return (if (s.endsWith(".0")) s.dropLast(2) else s) + " " + units[u]
    }
}

/** A whole file fetched from the agent's host. */
class FetchedFile(val path: String, val data: ByteArray, val mimeType: String?, val binary: Boolean) {
    val name: String get() = hostFileName(path)
}

/** Progress of a streamed file download from the agent's host. */
data class FileDownloadProgress(val receivedBytes: Long, val totalBytes: Long) {
    val fraction: Float get() = if (totalBytes > 0L) (receivedBytes.toDouble() / totalBytes.toDouble()).toFloat().coerceIn(0f, 1f) else 0f
}

/** Metadata of a file streamed into a [ByteSink] via `bridge/readFileChunk`. */
class StreamedFileResult<T>(val path: String, val target: T, val size: Long, val mimeType: String?, val binary: Boolean) {
    val name: String get() = hostFileName(path)
}

/** The start of a text file, for files too large to download whole. */
data class TextPreview(val text: String?, val truncated: Boolean, val binary: Boolean)

/** A file picked in the composer, not sent yet. */
class PendingFile(val name: String, val data: ByteArray, val id: PlatformUuid = randomUuid()) {
    val size: Int get() = data.size
}

/** The name of a file on some host, whose path may be a Windows one: never more than the last part. */
fun hostFileName(path: String): String = lastPathComponent(if (isWindowsPath(path)) path.replace('\\', '/') else path)

/** "path/to/file.swift:42" -> ("path/to/file.swift", 42) */
fun splitLineSuffix(path: String): Pair<String, Int?> {
    val m = Regex(""":(\d+)$""").find(path) ?: return path to null
    return path.substring(0, m.range.first) to m.groupValues[1].toIntOrNull()
}

/**
 * Stores a picked file on the agent's host and returns the prompt block that points at it (a `resource_link`).
 * Fails at once, before anything is sent, for a file over [FileLimits.MAX_UPLOAD_BYTES].
 */
suspend fun AppModel.upload(f: PendingFile, st: ChatStore): JsonElement = upload(f, st.agent, st.sessionId)

suspend fun AppModel.upload(f: PendingFile, agent: String, sessionId: String?): JsonElement {
    if (f.size > FileLimits.MAX_UPLOAD_BYTES) {
        throw BridgeError(FileLimits.FILE_TOO_LARGE, f.name + " is larger than " + FileLimits.MAX_UPLOAD_TEXT, issue = Issue.FileTooLarge, detail = f.name)
    }
    val data = withContext(Dispatchers.Default) { Base64Codec.encode(f.data) }
    val r = decodeResult<UploadResult>(link.call("bridge/upload", UploadParams(sessionId, f.name, data, agent).toProtocolJson(), 300_000), "bridge/upload result")
    return j(linkedMapOf<String, Any?>("type" to "resource_link", "uri" to r.uri, "name" to r.name, "size" to f.size, "mimeType" to r.mimeType))
}

/** The whole file (bridge/readFile in base64 mode); a relative path is taken from the conversation's folder. */
suspend fun AppModel.fetchFile(path: String, agent: String, sessionId: String?, maxBytes: Int = FileLimits.MAX_DOWNLOAD_BYTES): FetchedFile {
    val p = ReadFileParams(path, sessionId, maxBytes.toLong(), ReadFileMode.Base64, agent)
    val r = decodeResult<FileData>(link.call("bridge/readFile", p.toProtocolJson(), 180_000), "bridge/readFile result")
    val data = withContext(Dispatchers.Default) { decodeBase64(r.data, "bridge/readFile result") }
    return FetchedFile(r.path, data, r.mimeType, r.binary)
}

/**
 * Fetches an inline host image via `bridge/readFileChunk`, reading a small 64 KB first piece so [onDimensions] can
 * size the loading skeleton before larger images finish downloading, and at most 256 KB per subsequent chunk so
 * slow phone links stay responsive. Stops cleanly between chunks when cancelled.
 */
suspend fun AppModel.fetchImageFile(
    path: String,
    agent: String,
    sessionId: String?,
    maxBytes: Int = FileLimits.MAX_INLINE_IMAGE_BYTES,
    firstChunkBytes: Int = 64 * 1024,
    chunkBytes: Int = FileLimits.MAX_INLINE_IMAGE_CHUNK_BYTES,
    onDimensions: (ImageDimensions) -> Unit = {},
): FetchedFile {
    val cappedFirst = firstChunkBytes.coerceIn(1, FileLimits.MAX_INLINE_IMAGE_CHUNK_BYTES)
    val cappedChunk = chunkBytes.coerceIn(1, FileLimits.MAX_INLINE_IMAGE_CHUNK_BYTES)
    var offset = 0L
    var resolvedPath = path
    var totalSize = 0L
    var mimeType: String? = null
    var binary = true
    var reported = false
    val out = ByteArrayOutputStream()

    while (true) {
        currentCoroutineContext().ensureActive()
        val reqLen = if (offset == 0L) minOf(cappedFirst, maxBytes).toLong() else minOf(cappedChunk.toLong(), (maxBytes.toLong() - offset).coerceAtLeast(1L))
        val p = ReadFileChunkParams(path, sessionId, offset, reqLen, agent)
        val r = decodeResult<FileChunk>(link.call("bridge/readFileChunk", p.toProtocolJson(), 120_000), "bridge/readFileChunk result")
        currentCoroutineContext().ensureActive()
        if (offset == 0L) {
            resolvedPath = r.path
            totalSize = r.size
            mimeType = r.mimeType
            binary = r.binary
            if (totalSize > maxBytes.toLong()) {
                val mb = (maxBytes / 1_048_576).coerceAtLeast(1)
                throw BridgeError(
                    FileLimits.FILE_TOO_LARGE,
                    "file too large (limit $mb MB)",
                    issue = Issue.ImageTooLarge,
                    problem = CallProblem(CallFailure.FileTooLarge, size = totalSize, limit = maxBytes.toLong(), path = resolvedPath),
                )
            }
        }
        val chunk = withContext(Dispatchers.Default) { decodeBase64(r.data, "bridge/readFileChunk result") }
        currentCoroutineContext().ensureActive()
        if (chunk.isNotEmpty()) {
            out.write(chunk)
            offset += chunk.size.toLong()
            if (out.size() > maxBytes) {
                val mb = (maxBytes / 1_048_576).coerceAtLeast(1)
                throw BridgeError(
                    FileLimits.FILE_TOO_LARGE,
                    "file too large (limit $mb MB)",
                    issue = Issue.ImageTooLarge,
                    problem = CallProblem(CallFailure.FileTooLarge, size = out.size().toLong(), limit = maxBytes.toLong(), path = resolvedPath),
                )
            }
        }
        if (!reported && !r.eof) {
            ImageHeaderSize.parse(out.toByteArray())?.let { dims ->
                reported = true
                onDimensions(dims)
            }
        }
        if (r.eof || chunk.isEmpty() || (totalSize > 0L && offset >= totalSize)) break
    }
    return FetchedFile(resolvedPath, out.toByteArray(), mimeType, binary)
}

/**
 * Streams any file from the agent's host into a platform-supplied [ByteSink] using `bridge/readFileChunk` (no 32 MB ceiling).
 * [openSink] receives the resolved file name and returns `(target, sink)`; [cleanupTarget] deletes partial output on failure.
 */
suspend fun <T> AppModel.downloadToSink(
    path: String,
    agent: String,
    sessionId: String?,
    openSink: suspend (fileName: String) -> Pair<T, ByteSink>,
    writeChunk: suspend (ByteSink, ByteArray) -> Unit = { sink, bytes -> sink.write(bytes) },
    flushAndClose: suspend (ByteSink) -> Unit = { sink -> sink.flush(); sink.close() },
    cleanupTarget: suspend (T) -> Unit = {},
    chunkBytes: Int = 1024 * 1024,
    onProgress: (FileDownloadProgress) -> Unit = {},
): StreamedFileResult<T> {
    var target: T? = null
    var sink: ByteSink? = null
    var resolvedPath = path
    var totalSize = 0L
    var mimeType: String? = null
    var binary = true
    var offset = 0L
    try {
        while (true) {
            currentCoroutineContext().ensureActive()
            val p = ReadFileChunkParams(path, sessionId, offset, chunkBytes.toLong(), agent)
            val r = decodeResult<FileChunk>(link.call("bridge/readFileChunk", p.toProtocolJson(), 120_000), "bridge/readFileChunk result")
            val chunk = withContext(Dispatchers.Default) { decodeBase64(r.data, "bridge/readFileChunk result") }
            if (offset == 0L) {
                resolvedPath = r.path
                totalSize = r.size
                mimeType = r.mimeType
                binary = r.binary
                val fileName = hostFileName(resolvedPath).ifEmpty { "file" }
                val opened = openSink(fileName)
                target = opened.first
                sink = opened.second
            }
            if (chunk.isNotEmpty()) {
                writeChunk(sink!!, chunk)
                offset += chunk.size.toLong()
            }
            val reportedTotal = maxOf(totalSize, offset)
            onProgress(FileDownloadProgress(offset, reportedTotal))
            if (r.eof || chunk.isEmpty() || offset >= totalSize) break
        }
        sink?.let { flushAndClose(it) }
        sink = null
        val doneTarget = target ?: throw BridgeError(-3, "The bridge sent no file data", issue = Issue.NoFileData)
        return StreamedFileResult(resolvedPath, doneTarget, maxOf(totalSize, offset), mimeType, binary)
    } catch (e: Throwable) {
        runCatching { sink?.close() }
        target?.let { runCatching { cleanupTarget(it) } }
        if (e is CancellationException) throw e
        throw e
    }
}

/** The start of a text file (the bridge's first 512 KB). */
suspend fun AppModel.readTextPreview(path: String, agent: String, sessionId: String?): TextPreview {
    val r = decodeResult<FileText>(link.call("bridge/readFile", ReadFileParams(path = path, sessionId = sessionId, agent = agent).toProtocolJson(), 60_000), "bridge/readFile result")
    return TextPreview(r.text, r.truncated, r.binary)
}
