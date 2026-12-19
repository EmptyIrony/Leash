package dev.leash.personal.core

import dev.leash.personal.core.platform.ByteSink
import java.io.File
import java.io.FileOutputStream
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** A file streamed directly to disk via `bridge/readFileChunk` (no 32 MB ceiling). */
class DownloadedFile(val path: String, val file: File, val size: Long, val mimeType: String?, val binary: Boolean) {
    val name: String get() = lastPathComponent(path)
}

/** Streams any file from the agent's host straight to a [File] on disk using `bridge/readFileChunk`. */
suspend fun AppModel.downloadFile(
    path: String,
    agent: String,
    sessionId: String?,
    createTarget: (String) -> File,
    chunkBytes: Int = 1024 * 1024,
    onProgress: (FileDownloadProgress) -> Unit = {},
): DownloadedFile {
    val res = downloadToSink(
        path = path,
        agent = agent,
        sessionId = sessionId,
        openSink = { fileName ->
            withContext(Dispatchers.IO) {
                val dest = createTarget(fileName)
                val out = FileOutputStream(dest)
                dest to object : ByteSink {
                    override fun write(bytes: ByteArray) = out.write(bytes)
                    override fun flush() = out.flush()
                    override fun close() = out.close()
                }
            }
        },
        writeChunk = { sink, bytes -> withContext(Dispatchers.IO) { sink.write(bytes) } },
        flushAndClose = { sink -> withContext(Dispatchers.IO) { sink.flush(); sink.close() } },
        cleanupTarget = { file -> withContext(Dispatchers.IO) { file.parentFile?.deleteRecursively() } },
        chunkBytes = chunkBytes,
        onProgress = onProgress,
    )
    return DownloadedFile(res.path, res.target, res.size, res.mimeType, res.binary)
}
