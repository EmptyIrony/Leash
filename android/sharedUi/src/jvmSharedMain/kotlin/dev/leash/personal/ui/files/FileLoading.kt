package dev.leash.personal.ui.files

import androidx.compose.ui.graphics.ImageBitmap
import dev.leash.personal.core.AppModel
import dev.leash.personal.core.BridgeError
import dev.leash.personal.core.FileDownloadProgress
import dev.leash.personal.core.FileLimits
import dev.leash.personal.core.Problem
import dev.leash.personal.core.downloadFile
import dev.leash.personal.core.protocol.CallFailure
import dev.leash.personal.core.readTextPreview
import dev.leash.personal.core.splitLineSuffix
import dev.leash.personal.core.toProblem
import dev.leash.personal.ui.markdown.decodeImageBitmap
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Where the viewer keeps the files it fetched or was handed, for Share, Open with and Save (the app's cache directory). */
interface FileStore {
    /** A fresh path named [name] for a streaming download. */
    fun createTarget(name: String): File

    /** A copy of [data] named [name] (the same name, so Save and Share keep it). */
    fun write(name: String, data: ByteArray): File
}

/** What the viewer shows for a file. */
sealed interface Loaded {
    class Text(val lines: List<String>, val raw: String, val file: File?, val previewOnly: Boolean, val startLine: Int?) : Loaded
    class Image(val bitmap: ImageBitmap, val file: File?, val name: String, val data: ByteArray?) : Loaded
    class Pdf(val file: File) : Loaded
    class Other(val file: File, val size: Long, val mime: String) : Loaded
    class TooLarge(val problem: Problem) : Loaded
    class Directory(val path: String) : Loaded
}

/** Whether [PdfPages] can draw a PDF here; where it cannot, a PDF loads as [Loaded.Other] (open it with another app). */
internal expect val pdfPagesSupported: Boolean

/** Decodes an image file without buffering its bytes where the platform can, scaled so no side is beyond [maxPx]. */
internal expect fun decodeImageFileBitmap(file: File, maxPx: Int): ImageBitmap?

/** Streams and classifies the file ([ViewTarget.Path]); falls back to text preview only on older bridges that reject >32 MB. */
suspend fun loadTarget(
    store: FileStore,
    model: AppModel,
    target: ViewTarget,
    agent: String,
    sessionId: String?,
    onProgress: (FileDownloadProgress) -> Unit = {},
): Loaded = when (target) {
    is ViewTarget.Bytes -> withContext(Dispatchers.Default) {
        val bmp = decodeImageBitmap(target.data, 4096)
        if (bmp != null) Loaded.Image(bmp, null, target.name, target.data)
        else Loaded.Other(store.write(target.name, target.data), target.data.size.toLong(), FileKinds.mimeFor(target.name, null))
    }
    is ViewTarget.Path -> {
        val (path, line) = splitLineSuffix(target.path)
        try {
            val f = model.downloadFile(
                path = path,
                agent = agent,
                sessionId = sessionId,
                createTarget = { name -> store.createTarget(name) },
                onProgress = onProgress,
            )
            withContext(Dispatchers.Default) {
                val mime = FileKinds.mimeFor(f.name, f.mimeType)
                when (FileKinds.viewerKind(f.name, f.mimeType, f.binary, f.size)) {
                    ViewerKind.Image -> decodeImageFileBitmap(f.file, 4096)?.let { Loaded.Image(it, f.file, f.name, null) } ?: Loaded.Other(f.file, f.size, mime)
                    ViewerKind.Pdf -> if (pdfPagesSupported) Loaded.Pdf(f.file) else Loaded.Other(f.file, f.size, mime)
                    ViewerKind.Text -> FileKinds.decodeUtf8(f.file.readBytes())?.let { Loaded.Text(textLines(it), it, f.file, false, line) } ?: Loaded.Other(f.file, f.size, mime)
                    ViewerKind.Other -> Loaded.Other(f.file, f.size, mime)
                }
            }
        } catch (e: BridgeError) {
            if (e.problem?.kind == CallFailure.NotAFile) return Loaded.Directory(path)
            if (e.code != FileLimits.FILE_TOO_LARGE) throw e
            // fallback when connected to an older bridge without chunked downloads
            val r = runCatching { model.readTextPreview(path, agent, sessionId) }.getOrNull()
            val previewText = r?.text
            if (previewText != null && !r.binary) Loaded.Text(textLines(previewText), previewText, null, true, line) else Loaded.TooLarge(e.toProblem())
        }
    }
}
